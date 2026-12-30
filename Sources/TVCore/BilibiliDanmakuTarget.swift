import Foundation

/// The Bilibili video a comment written in the player also goes to, when the danmaku on screen are Bilibili's: they are
/// posted with the signed-in Bilibili account, under its name, as its web player posts them.
///
/// The other services have no such way: iQIYI, Tencent Video and Mango TV are read without an account, and Dandanplay
/// keeps what an app sends in a store only that app reads.
public enum BilibiliDanmakuTarget: Sendable, Equatable {
    /// The part the Bilibili source plays.
    case part(aid: Int, cid: Int)
    /// The page the comments of another source's video were read from, and how far the viewer moved them (seconds).
    case page(URL, offset: Double)

    /// Nil for another platform's page, or an address that names no video.
    public init?(page: URL, offset: Double) {
        guard Self.lookup(page) != nil else { return nil }
        self = .page(page, offset: offset)
    }

    /// Send to Bilibili too; the writing bar shows it with the account's name. A choice the viewer makes there is
    /// remembered under this key.
    public static let enabledKey = "danmakuSendBilibili"
    /// Off until the viewer turns it on: a comment sent to Bilibili is posted under their Bilibili name, so the first
    /// comment they write must not go to both places unless they asked for that.
    public static let enabledByDefault = false
    /// Who the comments are posted as; nil when signed out, "" when the name isn't known.
    public static var sender: String? {
        #if DEBUG
        // `-qaBilibiliSender <name>`: the writing bar as signed in, with no account to post with.
        if let name = UserDefaults.standard.string(forKey: "qaBilibiliSender") { return name }
        #endif
        let account = BilibiliAccount.load()
        return account.signedIn && BilibiliAPI.csrf(account.cookie) != nil ? account.name : nil
    }

    /// `seconds` is where the player is; the feed's own time differs when the viewer moved its comments.
    public func send(_ text: String, at seconds: Double, color: UInt32) async throws {
        guard let ids = try await video() else { throw TVError.unsupported(L10n.text("Bilibili refused the request. Try again later.")) }
        try await BilibiliAPI.post("https://api.bilibili.com/x/v2/dm/post", fields(text, at: seconds, color: color, aid: ids.aid, cid: ids.cid),
                                   signed: ["web_location": "1315873"])
    }

    func fields(_ text: String, at seconds: Double, color: UInt32, aid: Int, cid: Int, now: Date = Date()) -> [String: String] {
        var time = seconds.isFinite ? seconds : 0
        if case .page(_, let offset) = self { time -= offset }
        // The video is `aid` here: to `avid` Bilibili answered -400, "请求错误".
        return ["type": "1", "oid": String(cid), "aid": String(aid), "msg": text, "progress": String(Int(max(0, time) * 1000)),
                "color": String(color), "fontsize": "25", "pool": "0", "mode": "1", "plat": "1",
                "rnd": String(Int(now.timeIntervalSince1970 * 1_000_000))]
    }

    /// The same part its comments are read from (`PlatformDanmaku`): the episode, or a video's first part.
    func video(http: DanmakuHTTP = .init()) async throws -> (aid: Int, cid: Int)? {
        switch self {
        case .part(let aid, let cid): return (aid, cid)
        case .page(let page, _):
            guard let (address, episode) = Self.lookup(page) else { return nil }
            var request = URLRequest(url: address, timeoutInterval: 15)
            Bilibili.mediaHeaders.forEach { request.setValue($1, forHTTPHeaderField: $0) }
            let reply = try JSONDecoder().decode([String: JSONValue].self, from: await http.send(request))
            let found = episode.map { id in reply["result"]?.object?["episodes"]?.array?.compactMap(\.object).first { $0["id"]?.int == id } } ?? reply["data"]?.object
            guard let aid = found?["aid"]?.int, let cid = found?["cid"]?.int, aid > 0, cid > 0 else { return nil }
            return (aid, cid)
        }
    }

    private static func lookup(_ page: URL) -> (address: URL, episode: Int?)? {
        guard page.host()?.lowercased() == "www.bilibili.com" else { return nil }
        if let match = page.path.prefixMatch(of: /\/bangumi\/play\/ep([0-9]+)/), let episode = Int(match.1) {
            return (URL(string: "https://api.bilibili.com/pgc/view/web/season?ep_id=\(episode)")!, episode)
        }
        if let match = page.path.prefixMatch(of: /\/video\/(BV[0-9A-Za-z]+)/) {
            return (URL(string: "https://api.bilibili.com/x/web-interface/view?bvid=\(match.1)")!, nil)
        }
        return nil
    }
}
