import Foundation
import CryptoKit

/// 阿里云盘 (Aliyun Drive) through the API its web page uses, signed in with the refresh token saved under Cloud Drive
/// Accounts (the web page's own, or one from its QR code). The token is spent on each refresh, so the new one is saved
/// in its place. Requests carry a device signature: a secp256k1 key made from the account's id signs it once, and a
/// device session registers the key (as AList's `aliyundrive` driver does).
///
/// An account has a backup drive and a resource library; with both, the top folder lists them. Every file and
/// folder is named `<drive id>:<file id>`, as file ids are only unique within a drive.
actor AliyunFiles {
    static let shared = AliyunFiles()
    static let api = "https://api.alipan.com"
    static let tokenURL = URL(string: "https://auth.alipan.com/v2/account/token")!
    /// The web page. Download links and the transcoded copies serve only requests that come from it.
    static let referer = "https://www.alipan.com/"
    static let origin = "https://www.alipan.com"
    /// The app id the device signature is made for.
    static let signatureApp = "5dde4e1bdf9e4966b387ba58f4b3fdc3"
    /// Files per listing request.
    static let pageSize = 100

    private let session: URLSession
    private let load: @Sendable () -> String
    /// Saves a new refresh token in place of `replacing`.
    private let store: @Sendable (_ replacing: String, _ token: String) -> Void

    /// The access token and the refresh token it came from; another sign-in starts over.
    private var access: (refresh: String, token: String, user: String)?
    private var refreshing: Task<(refresh: String, token: String, user: String), Error>?
    private var device: Device?
    private var drives: [Drive]?
    /// Where page 2 and later of a search start, by query, drive and page; dropped whole when it grows.
    private var searchMarkers: [String: String] = [:]
    /// Originals that came in too slowly to play, and since when: their transcoded copy plays for `slowFor` seconds.
    private var slow: [String: Date] = [:]
    static let slowFor: TimeInterval = 3600
    /// The sizes of the originals handed to the player.
    private var sizes: [String: Int] = [:]

    struct Device {
        let user: String
        let id: String
        let publicKey: String
        let signature: String
        var registered = false
    }

    struct Drive: Equatable {
        let id: String
        let name: String
    }

    init(session: URLSession? = nil, load: (@Sendable () -> String)? = nil,
         store: (@Sendable (_ replacing: String, _ token: String) -> Void)? = nil) {
        self.session = session ?? URLSession.ephemeral(requestTimeout: 20, setsCookies: false)
        self.load = load ?? { ((try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()).token }
        self.store = store ?? { replacing, token in
            do {
                try CloudDriveAccounts.update { accounts in
                    // A sign-out or a new sign-in since the refresh began wins.
                    guard accounts.token == replacing else { return false }
                    accounts.token = token
                    return true
                }
            } catch {
                Diagnostics.shared.record(.error, "cloud.signin", "saved accounts not read; refreshed sign-in not saved: \(error)")
            }
        }
    }

    private var name: String { L10n.text("Aliyun Drive") }

    // MARK: Browsing

    func list(_ folder: String) async throws -> [CloudFile] {
        let drives = try await accountDrives()
        guard let place = try Self.place(folder, drives: drives) else {
            return drives.map { CloudFile(id: $0.id + ":root", name: $0.name, isFolder: true) }
        }
        // Following the marker until it runs out: a fixed page count silently dropped everything past it, as Quark's once did. A marker that repeats would page for
        // ever, so it stops the listing and says so in Diagnostics instead of passing a partial
        // folder off as the whole of it.
        var files: [CloudFile] = [], marker = ""
        var seen = Set<String>()
        while true {
            let answer = try await call("/adrive/v3/file/list", [
                "drive_id": place.drive, "parent_file_id": place.file, "limit": Self.pageSize, "marker": marker, "all": false,
                "fields": "*", "order_by": "name", "order_direction": "ASC", "url_expire_sec": 14400,
            ])
            files += (answer["items"] as? [[String: Any]] ?? []).compactMap { Self.file($0, drive: place.drive) }
            marker = answer["next_marker"] as? String ?? ""
            if marker.isEmpty { break }
            if !seen.insert(marker).inserted {
                Diagnostics.shared.record(.warning, "files", "aliyun listing stopped: marker repeated, folder may be incomplete")
                break
            }
        }
        return files
    }

    /// The drive and file a Cloud Files id names; nil for the top folder of an account with two drives.
    static func place(_ folder: String, drives: [Drive]) throws -> (drive: String, file: String)? {
        if folder == "0" {
            guard drives.count == 1, let only = drives.first else { return nil }
            return (only.id, "root")
        }
        guard let split = folder.firstIndex(of: ":") else { throw TVError.invalidURL }
        return (String(folder[..<split]), String(folder[folder.index(after: split)...]))
    }

    /// A listing row: `file_id`, `name`, `type` ("folder" or "file"), `size`, `updated_at` ("2024-05-01T12:00:00.000Z").
    static func file(_ item: [String: Any], drive: String) -> CloudFile? {
        guard let id = Pan115Files.text(item["file_id"]), let name = item["name"] as? String, !name.isEmpty else { return nil }
        let owner = Pan115Files.text(item["drive_id"]) ?? drive
        let folder = item["type"] as? String == "folder"
        let modified = ((item["updated_at"] ?? item["created_at"]) as? String).flatMap(date)
        return CloudFile(id: owner + ":" + id, name: name, isFolder: folder, size: folder ? 0 : Pan115Files.number(item["size"]) ?? 0, modified: modified)
    }

    static func date(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }

    /// Folders and files whose names hold `query`, on each of the account's drives.
    func search(_ query: String, page: Int, size: Int) async throws -> (files: [CloudFile], total: Int) {
        let words = query.replacingOccurrences(of: "\"", with: " ").trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return ([], 0) }
        if searchMarkers.count > 64 { searchMarkers = [:] }
        var files: [CloudFile] = [], total = 0
        for drive in try await accountDrives() {
            let key = "\(words)|\(drive.id)|\(page)"
            var body: [String: Any] = ["drive_id": drive.id, "limit": size, "query": "name match \"\(words)\"", "order_by": "name ASC"]
            if page > 1 {
                // A page whose start isn't known (the search began elsewhere) finds nothing more on this drive.
                guard let marker = searchMarkers[key] else { continue }
                body["marker"] = marker
            }
            let answer = try await call("/adrive/v3/file/search", body)
            let found = (answer["items"] as? [[String: Any]] ?? []).compactMap { Self.file($0, drive: drive.id) }
            files += found
            let marker = answer["next_marker"] as? String ?? ""
            if !marker.isEmpty { searchMarkers["\(words)|\(drive.id)|\(page + 1)"] = marker }
            let more = marker.isEmpty ? 0 : size
            total += Int(Pan115Files.number(answer["total_count"]) ?? Int64((page - 1) * size + found.count + more))
        }
        return (files, total)
    }

    // MARK: Playing

    /// The original when it plays as stored; otherwise, or when the drive won't hand it over, the drive's own
    /// transcoded HLS copy of a video.
    func stream(_ id: String, name: String) async throws -> URL {
        let video = CloudFile.kind(of: name) == .video
        if let since = slow[id] {
            if Date().timeIntervalSince(since) < Self.slowFor, let url = try? await copy(id, refused: false, tooSlow: true) { return url }
            try Task.checkCancellation()
            slow[id] = nil
        }
        if CloudFile.playsOriginal(name) {
            do {
                let source = try await link(id, name: name)
                if sizes.count > 64 { sizes = [:] }
                sizes[id] = source.length
                return CloudStreams.register(source) { [self] in try? await link(id, name: name) }
            } catch let error as CloudFilesError {
                throw error
            } catch {
                guard video else { throw error }
                Diagnostics.shared.record(.info, "files", "aliyun original refused, using the transcoded copy: \(error.localizedDescription)")
                return try await copy(id, refused: true)
            }
        }
        guard video else { throw CloudFilesError.unsupportedFormat((name as NSString).pathExtension) }
        return try await copy(id, refused: false)
    }

    /// Whether the original is too slow to play, coming in at `speed` bytes a second for a video of `duration` seconds,
    /// and the drive has a transcoded copy: `stream` then gives that copy. The account is what the drive slows down
    /// (#10035), so a new link to the original helps nobody.
    func playsCopy(_ id: String, name: String, speed: Double, duration: Double) async -> Bool {
        guard CloudFile.kind(of: name) == .video, let size = sizes[id] else { return false }
        if duration > 0, speed >= Double(size) / duration { return false }
        guard (try? await transcoded(id)) != nil else { return false }
        slow = slow.filter { Date().timeIntervalSince($0.value) < Self.slowFor }
        slow[id] = Date()
        return true
    }

    /// The transcoded copy, ready to play. Its link can be refused like the original's (#9555): said here, with the
    /// server's reason, as the player only had the system's "no permission" to show.
    private func copy(_ id: String, refused: Bool, tooSlow: Bool = false) async throws -> URL {
        let url = try await transcoded(id)
        var headers = Self.mediaHeaders
        do { headers = try await reach(url).headers }
        catch let refusal as Refusal {
            guard let reason = refusal.reason else { throw TVError.http(refusal.status) }
            throw TVError.unsupported(L10n.text("%@ says: %@", self.name, reason))
        } catch is CancellationError { throw CancellationError() }
        catch { /* Not an answer from the server: the player tries the link itself. */ }
        return CloudStreams.markCopy(CloudStreams.registerPlaylist(url, headers: headers), CloudStreams.DriveCopy(drive: self.name, refused: refused, tooSlow: tooSlow))
    }

    static let mediaHeaders = ["Referer": referer]
    /// The ways a link is asked for, in turn while the server refuses it (HTTP 403): from today's web page, from that
    /// page in a browser, from its page before the move to alipan.com, and from no page.
    static let mediaWays: [[String: String]] = [
        mediaHeaders,
        ["Referer": referer, "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1"],
        ["Referer": "https://www.aliyundrive.com/"],
        [:],
    ]
    private struct Refusal: Error { let status: Int; let reason: String? }

    /// The file's download link.
    func link(_ id: String, name: String) async throws -> CloudStreams.Source {
        guard let place = try Self.place(id, drives: []) else { throw TVError.invalidURL }
        let given = try await call("/v2/file/get_download_url", ["drive_id": place.drive, "file_id": place.file, "expire_sec": 14400])
        guard let address = [given["url"], given["cdn_url"]].compactMap({ $0 as? String }).first(where: { !$0.isEmpty }),
              let url = URL(string: address) else {
            throw TVError.unsupported(L10n.text("%@ didn't return a link for this file. Try again.", self.name))
        }
        let size = Pan115Files.number(given["size"]).map(Int.init) ?? 0
        // Asked for its first byte even when the answer gave the size: the download server can refuse a link the API
        // just handed out (HTTP 403, #7566). Thrown here, `stream` plays the drive's transcoded copy instead of
        // a stream that never starts.
        let answer: (headers: [String: String], length: Int)
        do { answer = try await reach(url) } catch let refusal as Refusal { throw TVError.http(refusal.status) }
        guard size > 0 || answer.length > 0 else { throw TVError.http(200) }
        return CloudStreams.Source(url: url, headers: answer.headers, length: size > 0 ? size : answer.length, name: name)
    }

    /// The best finished transcoded copy (an HLS playlist): 4K, 1080p, 720p, 540p, then 360p.
    func transcoded(_ id: String) async throws -> URL {
        guard let place = try Self.place(id, drives: []) else { throw TVError.invalidURL }
        let answer = try await call("/v2/file/get_video_preview_play_info", [
            "drive_id": place.drive, "file_id": place.file, "category": "live_transcoding", "template_id": "", "url_expire_sec": 14400,
            "get_subtitle_info": false,
        ])
        guard let url = Self.bestCopy(answer) else {
            throw TVError.unsupported(L10n.text("%@ hasn't made a copy of this video that plays here yet. Try again later.", self.name))
        }
        return url
    }

    static func bestCopy(_ answer: [String: Any]) -> URL? {
        let info = answer["video_preview_play_info"] as? [String: Any]
        let tasks = (info?["live_transcoding_task_list"] as? [[String: Any]] ?? []).filter {
            ($0["status"] as? String ?? "finished") == "finished" && ($0["url"] as? String)?.isEmpty == false
        }
        let order = ["QHD", "FHD", "HD", "SD", "LD"]
        let best = tasks.min { (order.firstIndex(of: $0["template_id"] as? String ?? "") ?? order.count)
            < (order.firstIndex(of: $1["template_id"] as? String ?? "") ?? order.count) }
        return (best?["url"] as? String).flatMap(URL.init(string:))
    }

    /// Asks a link for its first byte: the headers the server takes it with, and the file's length (0 when not told).
    private func reach(_ url: URL) async throws -> (headers: [String: String], length: Int) {
        var refusal: Refusal?
        for (index, headers) in Self.mediaWays.enumerated() {
            var request = URLRequest(url: url, timeoutInterval: 20)
            headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
            request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            let (body, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse, status = http?.statusCode ?? 0
            if let http, (200..<300).contains(status) {
                if index > 0 { Diagnostics.shared.record(.info, "files", "aliyun link taken way=\(index)") }
                let whole = status == 200 ? max(0, Int(http.expectedContentLength)) : 0
                return (headers, GuangyaFiles.total(http.value(forHTTPHeaderField: "Content-Range")) ?? whole)
            }
            let reason = Self.refusal(body)
            Diagnostics.shared.record(.warning, "files", "aliyun link refused way=\(index) host=\(url.host() ?? "-") status=\(status) reason=\(reason ?? "-")")
            if refusal == nil { refusal = Refusal(status: status, reason: reason) }
            guard status == 403 else { break }
        }
        throw refusal ?? Refusal(status: 0, reason: nil)
    }

    /// Why the storage server refused a link, for the log: the code and message of its XML answer. Its other fields name
    /// the request and the account's bucket, so they stay out.
    static func refusal(_ body: Data) -> String? {
        let text = String(decoding: body.prefix(4096), as: UTF8.self)
        func field(_ name: String) -> String? {
            guard let open = text.range(of: "<\(name)>"), let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
            return String(text[open.upperBound..<close.lowerBound].prefix(160))
        }
        let parts = [field("Code"), field("Message")].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ": ")
    }

    // MARK: The account

    /// The account's drives: the resource library first, then the backup drive.
    private func accountDrives() async throws -> [Drive] {
        if let drives { return drives }
        let answer = try await call("/v2/user/get", [:])
        let found = Self.drives(answer)
        guard !found.isEmpty else { throw CloudFilesError.signInRequired(name) }
        drives = found
        return found
    }

    static func drives(_ user: [String: Any]) -> [Drive] {
        let backup = Pan115Files.text(user["backup_drive_id"]) ?? Pan115Files.text(user["default_drive_id"])
        let resource = Pan115Files.text(user["resource_drive_id"])
        var drives: [Drive] = []
        if let resource { drives.append(Drive(id: resource, name: L10n.text("Resource Library"))) }
        if let backup, backup != resource { drives.append(Drive(id: backup, name: L10n.text("Backup Drive"))) }
        return drives
    }

    /// One API request with the access token and the device's signature. An expired token is refreshed once, and a
    /// signature the drive doesn't know yet registers the device once; either way the request goes again.
    private func call(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        var refreshed = false, registered = false
        while true {
            let token = try await accessToken()
            let device = try await signedDevice(token)
            let (answer, status) = try await send(path, body, token: token.token, device: device)
            let code = answer["code"] as? String ?? ""
            if (200..<300).contains(status), code.isEmpty { return answer }
            if Self.expired(code, status: status), !refreshed {
                refreshed = true
                access = nil
                continue
            }
            if Self.unsigned(code), !registered {
                registered = true
                self.device?.registered = false
                continue
            }
            let message = answer["message"] as? String ?? ""
            Diagnostics.shared.record(.warning, "files", "aliyun \(path) status=\(status) code=\(code) \(message)")
            if Self.expired(code, status: status) { throw CloudFilesError.signInRequired(name) }
            if !message.isEmpty { throw TVError.unsupported(L10n.text("%@ says: %@", name, message)) }
            throw TVError.http(status)
        }
    }

    static func expired(_ code: String, status: Int) -> Bool {
        status == 401 || ["AccessTokenInvalid", "AccessTokenExpired", "UserNotLogin"].contains(code)
    }

    static func unsigned(_ code: String) -> Bool {
        ["DeviceSessionSignatureInvalid", "UserDeviceOffline", "UserDeviceIllegality"].contains(code)
    }

    private func send(_ path: String, _ body: [String: Any], token: String, device: Device) async throws -> ([String: Any], Int) {
        var request = URLRequest(url: URL(string: Self.api + path)!, timeoutInterval: 20)
        request.httpMethod = "POST"
        Self.headers(token: token, device: device).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:], (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func headers(token: String, device: Device) -> [String: String] {
        ["Authorization": "Bearer " + token, "Content-Type": "application/json", "Origin": origin, "Referer": referer,
         "X-Signature": device.signature, "X-Device-Id": device.id, "X-Request-Id": UUID().uuidString.lowercased(),
         "X-Canary": "client=Android,app=adrive,version=v4.1.0"]
    }

    /// A device for the account, its signature made and its session registered.
    private func signedDevice(_ token: (refresh: String, token: String, user: String)) async throws -> Device {
        var made = device?.user == token.user ? device! : try Self.device(user: token.user)
        if !made.registered {
            var request = URLRequest(url: URL(string: Self.api + "/users/v1/users/device/create_session")!, timeoutInterval: 20)
            request.httpMethod = "POST"
            Self.headers(token: token.token, device: made).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
            request.httpBody = try? JSONSerialization.data(withJSONObject: [
                "deviceName": "samsung", "modelName": "SM-G9810", "nonce": 0, "pubKey": made.publicKey, "refreshToken": token.refresh,
            ] as [String: Any])
            let (data, response) = try await session.data(for: request)
            let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status), answer["success"] as? Bool != false {
                made.registered = true
            } else {
                // Requests are still tried: the listing works without a session; links may not.
                Diagnostics.shared.record(.warning, "files", "aliyun device session status=\(status) code=\(answer["code"] as? String ?? "")")
            }
        }
        device = made
        return made
    }

    /// The account's device: its id is the SHA-256 of the user id, which is also the private key; the signature
    /// covers "<app>:<device>:<user>:0".
    static func device(user: String) throws -> Device {
        let id = hex(Data(SHA256.hash(data: Data(user.utf8))))
        let secret = Data(SHA256.hash(data: Data(user.utf8)))
        let hash = Data(SHA256.hash(data: Data("\(signatureApp):\(id):\(user):0".utf8)))
        guard let publicKey = Secp256k1.publicKey(secret), let signature = Secp256k1.sign(hash, secret: secret) else {
            throw TVError.unsupported(L10n.text("Sign in to %@ to browse its files.", L10n.text("Aliyun Drive")))
        }
        return Device(user: user, id: id, publicKey: hex(publicKey), signature: hex(signature))
    }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    /// The access token for the saved refresh token, refreshed when there is none yet. One refresh runs at a time:
    /// each spends the refresh token it was given.
    private func accessToken() async throws -> (refresh: String, token: String, user: String) {
        let saved = load().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !saved.isEmpty else { throw CloudFilesError.signInRequired(name) }
        if let access, access.refresh == saved { return access }
        if let refreshing { return try await refreshing.value }
        let task = Task { [session, store, name] in
            try await Self.refresh(saved, session: session, store: store, name: name)
        }
        refreshing = task
        defer { refreshing = nil }
        let fresh = try await task.value
        // Another account: its drives and device are its own.
        if fresh.user != device?.user { drives = nil; device = nil }
        access = fresh
        return fresh
    }

    static func refresh(_ token: String, session: URLSession, store: @Sendable (String, String) -> Void,
                        name: String) async throws -> (refresh: String, token: String, user: String) {
        var request = URLRequest(url: tokenURL, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["refresh_token": token, "grant_type": "refresh_token"])
        let (data, response) = try await session.data(for: request)
        let answer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let access = answer["access_token"] as? String, !access.isEmpty, let user = Pan115Files.text(answer["user_id"]) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            Diagnostics.shared.record(.warning, "files", "aliyun refresh failed status=\(status) code=\(answer["code"] as? String ?? "")")
            throw CloudFilesError.signInRequired(name)
        }
        let next = (answer["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? token
        if next != token { store(token, next) }
        return (next, access, user)
    }
}
