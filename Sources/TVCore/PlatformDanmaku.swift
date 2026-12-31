import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// An official episode page's comments, read from the platform's own public feed. The comment servers asked before it
/// thin an episode out to about 475 comments or no longer answer (#8383, #8572, #8762), where the platform's feed has
/// that many in two minutes. A feed comes in stretches of the video (30 s to 5 min each), a few asked for at once.
///
/// nil: a page this can't read (another platform, or an address without its video's number), which is left to the servers.
enum PlatformDanmaku {
    /// How many stretches are asked for at once.
    static let wave = 8

    static func comments(page: URL, http: DanmakuHTTP) async throws -> [CatalogDanmakuComment]? {
        let path = page.path
        switch page.host()?.lowercased() {
        case "www.iqiyi.com":
            guard let code = capture(#"^/v_([a-zA-Z0-9]+)\.html$"#, in: path)?.first, let id = iqiyiID(code) else { return nil }
            return try await iqiyi(id, http: http)
        case "v.qq.com":
            guard let vid = capture(#"/([a-zA-Z0-9]+)\.html$"#, in: path)?.first else { return nil }
            return try await tencent(vid, http: http)
        case "www.mgtv.com":
            guard let ids = capture(#"^/b/([0-9]+)/([0-9]+)\.html$"#, in: path) else { return nil }
            return try await mango(collection: ids[0], video: ids[1], http: http)
        case "www.bilibili.com":
            return try await bilibili(path, http: http)
        default: return nil
        }
    }

    // MARK: iQIYI

    /// The video's number behind a page address (`v_<code>.html`): the code is the number in base 36, scrambled with a
    /// fixed key; a small result is an old address, numbered from 900000 in hundreds.
    static func iqiyiID(_ code: String) -> String? {
        guard let value = UInt64(code, radix: 36) else { return nil }
        let id = value ^ 0x7570_6971_676c
        return String(id < 900_000 ? 100 * (id + 900_000) : id)
    }

    private static func iqiyi(_ id: String, http: DanmakuHTTP) async throws -> [CatalogDanmakuComment] {
        let digits = Array("0000" + id)
        let folder = String(digits[(digits.count - 4)..<(digits.count - 2)]) + "/" + String(digits.suffix(2))
        // Five minutes each; none past the end. Ten hours is longer than anything it lists.
        return try await stretches(upTo: 120, of: 4) { index in
            let data = try await http.send(try request("https://cmts.iqiyi.com/bullet/\(folder)/\(id)_300_\(index + 1).z"))
            // zlib: a two-byte header, then deflate, which Foundation's .zlib inflates.
            guard data.count > 2, let xml = try? (data.dropFirst(2) as NSData).decompressed(using: .zlib) as Data else { return [] }
            return IQiyiDanmakuReader().read(xml)
        }
    }

    // MARK: Tencent Video

    private static func tencent(_ vid: String, http: DanmakuHTTP) async throws -> [CatalogDanmakuComment] {
        let base = try json(await http.send(try request("https://dm.video.qq.com/barrage/base/" + vid)))
        let names = (base["segment_index"] as? [String: Any] ?? [:]).compactMap { key, value -> (Int, String)? in
            guard let start = Int(key), let name = (value as? [String: Any])?["segment_name"] as? String,
                  name.range(of: #"^[a-zA-Z0-9/_-]+$"#, options: .regularExpression) != nil else { return nil }
            return (start, name)
        }.sorted { $0.0 < $1.0 }.prefix(1200).map(\.1)
        return try await stretches(upTo: names.count, endsWithout: false) { index in
            tencentComments(try json(await http.send(try request("https://dm.video.qq.com/barrage/segment/\(vid)/\(names[index])"))))
        }
    }
    static func tencentComments(_ root: [String: Any]) -> [CatalogDanmakuComment] {
        (root["barrage_list"] as? [[String: Any]] ?? []).compactMap { row in
            guard let time = number(row["time_offset"]), let text = row["content"] as? String else { return nil }
            // The look is JSON in a string, or "" for a plain comment: position 1 scrolls, 2 is the top, 3 the bottom.
            let style = (row["content_style"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
            let position = number(style["position"]).map { Int($0) } ?? 1
            let color = (style["gradient_colors"] as? [String])?.first ?? style["color"] as? String
            return CatalogDanmakuComment(time: time / 1000, mode: position == 2 ? 5 : position == 3 ? 4 : 1, color: hex(color), text: text)
        }
    }

    // MARK: Mango TV

    private static func mango(collection: String, video: String, http: DanmakuHTTP) async throws -> [CatalogDanmakuComment] {
        let control = try json(await http.send(try request("https://galaxy.bz.mgtv.com/getctlbarrage?version=8.1.39&abroad=0&os=10.15.7&platform=0&vid=\(video)&cid=\(collection)")))
        // Where the minutes' files are: "host,host" and a path that changes as comments come in.
        // The host and version are the server's words, spliced into an address below: only a plain
        // host name and a plain path may pass, or a stray space crashed on the force-unwrapped URL
        // and a crafted host could send the request (and its headers) somewhere else entirely.
        guard let data = control["data"] as? [String: Any], let version = data["cdn_version"] as? String,
              version.range(of: #"^[a-zA-Z0-9._~/-]+$"#, options: .regularExpression) != nil,
              !version.split(separator: "/").contains(".."),
              let host = (data["cdn_list"] as? String)?.split(separator: ",").first.map(String.init),
              host.range(of: #"^[a-zA-Z0-9.-]+(:[0-9]+)?$"#, options: .regularExpression) != nil else { return [] }
        return try await stretches(upTo: 600) { index in
            mangoComments(try json(await http.send(try request("https://\(host)/\(version)/\(index).json"))))
        }
    }
    static func mangoComments(_ root: [String: Any]) -> [CatalogDanmakuComment] {
        ((root["data"] as? [String: Any])?["items"] as? [[String: Any]] ?? []).compactMap { row in
            guard let time = number(row["time"]), let text = row["content"] as? String else { return nil }
            let position = number(row["v2_position"]).map { Int($0) } ?? 0
            var color: UInt32 = 0xffffff
            if let left = (row["v2_color"] as? [String: Any])?["color_left"] as? [String: Any],
               let red = number(left["r"]), let green = number(left["g"]), let blue = number(left["b"]) {
                func byte(_ value: Double) -> UInt32 { UInt32(min(255, max(0, value))) }
                color = byte(red) << 16 | byte(green) << 8 | byte(blue)
            }
            return CatalogDanmakuComment(time: time / 1000, mode: position == 1 ? 5 : position == 2 ? 4 : 1, color: color, text: text)
        }
    }

    // MARK: Bilibili

    private static func bilibili(_ path: String, http: DanmakuHTTP) async throws -> [CatalogDanmakuComment]? {
        let part: [String: Any]?, seconds: Double?
        if let episode = capture(#"^/bangumi/play/ep([0-9]+)"#, in: path)?.first {
            let root = try json(await http.send(try request("https://api.bilibili.com/pgc/view/web/season?ep_id=" + episode, headers: Bilibili.mediaHeaders)))
            part = ((root["result"] as? [String: Any])?["episodes"] as? [[String: Any]])?.first { number($0["id"]) == Double(episode) }
            seconds = number(part?["duration"]).map { $0 / 1000 }
        } else if let video = capture(#"^/video/(BV[0-9A-Za-z]+)"#, in: path)?.first {
            let root = try json(await http.send(try request("https://api.bilibili.com/x/player/pagelist?bvid=" + video, headers: Bilibili.mediaHeaders)))
            part = (root["data"] as? [[String: Any]])?.first
            seconds = number(part?["duration"])
        } else { return nil }
        guard let cid = number(part?["cid"]).map({ String(Int64($0)) }) else { return nil }
        return await BilibiliDanmaku.load(cid: cid, duration: seconds) { index in
            let address = "https://api.bilibili.com/x/v2/dm/web/seg.so?type=1&oid=\(cid)&segment_index=\(index)"
            let data: Data
            // 304 is Bilibili's answer for a part past the video's end: nothing there, not a failure.
            do { data = try await http.send(try request(address, headers: Bilibili.mediaHeaders)) } catch TVError.http(304) { return .comments([]) } catch { return .failed }
            return BilibiliDanmaku.isRefusal(data) ? .refused : .comments(BilibiliDanmaku.parse(data))
        }.compactMap { CatalogDanmakuComment(time: $0.time, mode: $0.position == .top ? 5 : $0.position == .bottom ? 4 : 1, color: $0.color, text: $0.text) }
    }

    // MARK: Helpers

    /// The stretches' comments, `wave` at a time. A feed that doesn't say how long it is ends at the first stretch that
    /// isn't there (404). One that fails is left out rather than losing the rest; none answering is the feed's failure.
    static func stretches(upTo count: Int, of wave: Int = wave, endsWithout: Bool = true,
                          _ load: @escaping @Sendable (Int) async throws -> [CatalogDanmakuComment]) async throws -> [CatalogDanmakuComment] {
        enum Stretch: Sendable { case comments([CatalogDanmakuComment]), missing, failed(any Error) }
        var all: [CatalogDanmakuComment] = [], next = 0, ended = false, answered = false, failure: (any Error)?
        while next < count, !ended {
            let indexes = next..<min(count, next + wave)
            next = indexes.upperBound
            var failures = 0
            try await withThrowingTaskGroup(of: Stretch.self) { group in
                for index in indexes {
                    group.addTask {
                        do { return .comments(try await load(index)) } catch TVError.http(404) { return .missing } catch {
                            try Task.checkCancellation()
                            return .failed(error)
                        }
                    }
                }
                for try await stretch in group {
                    switch stretch {
                    case .comments(let comments): all += comments; answered = true
                    case .missing: answered = true; if endsWithout { ended = true }
                    case .failed(let error): failure = error; failures += 1
                    }
                }
            }
            try Task.checkCancellation()
            // A whole wave failing is the feed being out of reach, not a hole in it.
            if failures == indexes.count { break }
        }
        if !answered, let failure { throw failure }
        var seen = Set<CatalogDanmakuComment>()
        return CatalogDanmakuParser.spread(all.filter { seen.insert($0).inserted })
    }

    private static func request(_ address: String, headers: [String: String] = ["User-Agent": "Mozilla/5.0"]) throws -> URLRequest {
        guard let url = URL(string: address) else { throw TVError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 10)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        return request
    }
    private static func json(_ data: Data) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw TVError.invalidConfiguration }
        return root
    }
    private static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init) }
    static func hex(_ text: String?) -> UInt32 {
        guard let text else { return 0xffffff }
        return UInt32(text.replacingOccurrences(of: "#", with: ""), radix: 16) ?? 0xffffff
    }
    private static func capture(_ pattern: String, in text: String) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }
}

/// One stretch of iQIYI's feed: `<bulletInfo>` with `content`, `showTime` in whole seconds, `color` and `position`.
final class IQiyiDanmakuReader: NSObject, XMLParserDelegate {
    private var rows: [(time: Double, mode: Int, color: UInt32, text: String)] = []
    private var field = "", value = ""
    private var row: [String: String] = [:]

    func read(_ data: Data) -> [CatalogDanmakuComment] {
        let parser = XMLParser(data: data)
        parser.delegate = self; parser.shouldResolveExternalEntities = false
        parser.parse()
        // The feed gives whole seconds, so a second's comments would all come on in one frame: they share it out.
        let counts = Dictionary(grouping: rows, by: \.time).mapValues(\.count)
        var placed: [Double: Int] = [:]
        return rows.compactMap { row in
            let index = placed[row.time, default: 0]
            placed[row.time] = index + 1
            let time = row.time + Double(index) / Double(counts[row.time] ?? 1)
            return CatalogDanmakuComment(time: time, mode: row.mode, color: row.color, text: row.text)
        }
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "bulletInfo" { row = [:] }
        field = name; value = ""
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if value.count < 512 { value += string }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "bulletInfo" {
            guard let time = row["showTime"].flatMap(Double.init), let text = row["content"] else { return }
            rows.append((time, row["position"] == "100" ? 5 : row["position"] == "200" ? 4 : 1, PlatformDanmaku.hex(row["color"]), text))
        } else if name == field, ["content", "showTime", "color", "position"].contains(name) {
            // A reply's quoted comment comes after the comment's own fields.
            if row[name] == nil { row[name] = value }
        }
        field = ""
    }
}
