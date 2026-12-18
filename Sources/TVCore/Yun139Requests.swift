import CryptoKit
import Foundation

extension Yun139Files {
    /// The sign-in: base64 of "pc:<account>:<token>", the token's fourth "|" part being when it expires (ms). The web page's
    /// cookie holds it as "Basic …", maybe percent-encoded.
    struct Authorization: Equatable {
        let text: String, account: String, token: String, expires: Date
        init?(_ raw: String) {
            var value = (raw.removingPercentEncoding ?? raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if value.lowercased().hasPrefix("basic ") { value = String(value.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
            guard let data = Data(base64Encoded: value) else { return nil }
            let parts = String(decoding: data, as: UTF8.self).split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, !parts[1].isEmpty else { return nil }
            let fields = parts[2].split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count >= 4, let milliseconds = Double(fields[3]) else { return nil }
            text = value; account = parts[1]; token = parts[2]; expires = Date(timeIntervalSince1970: milliseconds / 1000)
        }
        /// The same sign-in with the token a refresh gave.
        func renewed(_ token: String) -> Authorization? { Authorization(Data("pc:\(account):\(token)".utf8).base64EncodedString()) }
    }

    /// The saved sign-in, refreshed first when it has under 15 days left, as the web page does.
    func authorization() async throws -> Authorization {
        guard let current = Authorization(account()) else { throw CloudFilesError.signInRequired(name) }
        let left = current.expires.timeIntervalSinceNow
        if left <= 0 { throw CloudFilesError.signInRequired(name) }
        guard left < 15 * 86400 else { return current }
        if let refreshing {
            if refreshing.text == current.text { return try await refreshing.task.value }
            _ = try? await refreshing.task.value
            return try await authorization()
        }
        let task = Task { try await renew(current) }
        refreshing = (current.text, task)
        defer { if refreshing?.text == current.text { refreshing = nil } }
        return try await task.value
    }

    private func renew(_ current: Authorization) async throws -> Authorization {
        var request = URLRequest(url: URL(string: Self.refreshURL)!)
        request.httpMethod = "POST"
        request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("<root><token>\(current.token)</token><account>\(current.account)</account><clienttype>656</clienttype></root>".utf8)
        if let (data, _) = try? await session.data(for: request), let token = Self.refreshed(data), let renewed = current.renewed(token) {
            // A sign-out or a new sign-in while the refresh was in flight wins: saving the
            // renewed authorization unconditionally would resurrect the old account.
            if Authorization(account())?.text == current.text {
                save(renewed.text)
                Diagnostics.shared.record(.info, "files", "yun139 sign-in refreshed")
            }
            return renewed
        }
        Diagnostics.shared.record(.warning, "files", "yun139 sign-in refresh failed")
        return current
    }

    /// The new token in a refresh's answer, `<root><return>0</return><token>…</token>…</root>`.
    static func refreshed(_ data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self)
        func tag(_ name: String) -> String? {
            guard let start = text.range(of: "<\(name)>"), let end = text.range(of: "</\(name)>", range: start.upperBound..<text.endIndex) else { return nil }
            return String(text[start.upperBound..<end.lowerBound])
        }
        guard tag("return") == "0", let token = tag("token"), token.split(separator: "|").count >= 4 else { return nil }
        return token
    }

    /// The account's personal-cloud host: `data.routePolicyList[modName == "personal"].httpsUrl`.
    static func personalHost(_ answer: [String: Any]) -> String? {
        let policies = (answer["data"] as? [String: Any])?["routePolicyList"] as? [[String: Any]] ?? []
        guard let url = policies.first(where: { $0["modName"] as? String == "personal" })?["httpsUrl"] as? String, url.hasPrefix("https://") else { return nil }
        return url.hasSuffix("/") ? String(url.dropLast()) : url
    }

    func call(_ path: String, body: [String: Any]) async throws -> [String: Any] {
        let auth = try await authorization()
        if host?.account != auth.account {
            let route: [String: Any] = ["userInfo": ["userType": 1, "accountType": 1, "accountName": auth.account], "modAddrType": 1]
            guard let url = Self.personalHost(try await post(Self.routeURL, body: route, auth: auth, route: true)) else {
                throw TVError.unsupported(L10n.text("%@ didn't answer. Try again later.", name))
            }
            host = (auth.account, url)
        }
        return try await post(host!.url + path, body: body, auth: auth, route: false)
    }

    private func post(_ address: String, body: [String: Any], auth: Authorization, route: Bool) async throws -> [String: Any] {
        let payload = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let time = formatter.string(from: Date())
        let random = String((0..<16).map { _ in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".randomElement()! })
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = "POST"
        request.httpBody = payload
        for (field, value) in Self.headers(auth.text, sign: "\(time),\(random),\(Self.sign(String(decoding: payload, as: UTF8.self), time: time, random: random))", route: route) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if (answer["success"] as? Bool) == true, (200..<300).contains(status) { return answer }
        let code = answer["code"].map { "\($0)" } ?? ""
        let message = answer["message"] as? String ?? ""
        Diagnostics.shared.record(.warning, "files", "yun139 \(URL(string: address)?.path ?? "") status=\(status) code=\(code) \(message.prefix(80))")
        if status == 401 || status == 403 { throw CloudFilesError.signInRequired(name) }
        if !message.isEmpty { throw TVError.unsupported(L10n.text("%@ says: %@", name, message)) }
        throw TVError.http(status)
    }

    static func headers(_ authorization: String, sign: String, route: Bool) -> [String: String] {
        var headers = [
            "Accept": "application/json, text/plain, */*", "Content-Type": "application/json;charset=UTF-8",
            "Authorization": "Basic " + authorization, "Mcloud-Channel": "1000101", "Mcloud-Client": "10701", "Mcloud-Sign": sign,
            "Mcloud-Version": "7.14.0", "x-DeviceInfo": "||9|7.14.0|chrome|120.0.0.0|||windows 10||zh-CN|||",
            "x-huawei-channelSrc": "10000034", "x-inner-ntwk": "2", "x-m4c-caller": "PC", "x-m4c-src": "10002", "x-SvcType": "1",
            "User-Agent": userAgent,
        ]
        if route {
            headers.merge(["CMS-DEVICE": "default", "Origin": "https://yun.139.com", "Referer": "https://yun.139.com/w/", "Inner-Hcy-Router-Https": "1"]) { $1 }
        } else {
            headers.merge(["Caller": "web", "Cms-Device": "default", "Mcloud-Route": "001", "X-Yun-Api-Version": "v1",
                           "X-Yun-App-Channel": "10000034", "X-Yun-Channel-Source": "10000034",
                           "X-Yun-Client-Info": "||9|7.14.0|chrome|120.0.0.0|||windows 10||zh-CN|||dW5kZWZpbmVk||",
                           "X-Yun-Module-Type": "100", "X-Yun-Svc-Type": "1"]) { $1 }
        }
        return headers
    }

    /// The web app's sign of a request: the body percent-encoded as JavaScript's encodeURIComponent does, its characters
    /// sorted, in base64, MD5'd; with the MD5 of "time:random"; MD5'd again, in capitals.
    static func sign(_ body: String, time: String, random: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~!'()*")
        let encoded = body.addingPercentEncoding(withAllowedCharacters: unreserved) ?? body
        let sorted = Data(encoded.utf8.sorted()).base64EncodedString()
        func md5(_ text: String) -> String { Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
        return md5(md5(sorted) + md5(time + ":" + random)).uppercased()
    }
}
