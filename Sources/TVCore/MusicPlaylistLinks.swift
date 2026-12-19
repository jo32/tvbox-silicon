import Foundation

/// Where a playlist to import comes from (#3121, #4792): a music app's playlist link, or a list of songs typed or pasted.
public enum MusicPlaylistService: String, Codable, Sendable, CaseIterable, Hashable {
    case netease, qq, kugou, kuwo, migu, qishui, appleMusic, spotify, youtube
    /// A playlist someone shared from Yingxia (MusicCommunity.swift): its web page's link.
    case yingxia
    /// A plain list of songs, one per line.
    case text

    public var name: String {
        switch self {
        case .netease: L10n.text("NetEase Cloud Music")
        case .qq: L10n.text("QQ Music")
        case .kugou: L10n.text("Kugou Music")
        case .kuwo: L10n.text("Kuwo Music")
        case .migu: L10n.text("Migu Music")
        case .qishui: L10n.text("Qishui Music")
        case .appleMusic: "Apple Music"
        case .spotify: "Spotify"
        case .youtube: "YouTube Music"
        case .yingxia: L10n.text("Yingxia")
        case .text: L10n.text("Song List")
        }
    }

    /// The catalog the playlist's songs already belong to: those play as they are, with no search.
    public var catalog: MusicPlatform? {
        switch self {
        case .netease: .netease
        case .qq: .qq
        case .kuwo: .kuwo
        case .migu: .migu
        default: nil
        }
    }
}

/// A playlist link a music app's Share button copies, alone or inside its share text.
public struct MusicPlaylistLink: Hashable, Sendable {
    public var service: MusicPlaylistService
    /// The playlist's ID; empty for a short link, which names it only once opened.
    public var id: String
    public var url: URL
    /// Apple Music's storefront from the link ("cn", "us").
    public var storefront: String?

    public init(service: MusicPlaylistService, id: String, url: URL, storefront: String? = nil) {
        self.service = service; self.id = id; self.url = url; self.storefront = storefront
    }

    /// A short link (`163cn.tv/…`, `c6.y.qq.com/…`, `qishui.douyin.com/s/…`): it has to be opened to find the playlist.
    public var isShort: Bool { id.isEmpty }
}

/// Finding playlist links in what was pasted, and reading each music app's link formats.
public enum MusicPlaylistLinks {
    /// The first playlist link in `text`: a link alone, or share text such as "分享歌单《…》 https://163cn.tv/xxxx (@网易云音乐)".
    public static func find(in text: String) -> MusicPlaylistLink? {
        for url in urls(in: text) { if let link = parse(url) { return link } }
        return nil
    }

    /// Whether `text` holds a web address at all, playlist or not.
    public static func hasLink(_ text: String) -> Bool { !urls(in: text).isEmpty }

    private static let schemed = try! NSRegularExpression(pattern: #"(?:https?://|spotify:)[^\s<>"'`，。；！、（）【】《》「」\u3000\u200b]+"#, options: [.caseInsensitive])
    /// Links pasted without their scheme: "y.qq.com/n/ryqq/playlist/123".
    private static let bare = try! NSRegularExpression(
        pattern: #"(?<![\w./:@-])((?:[a-z0-9-]+\.)+(?:com|cn|tv|link|be|fm)/[^\s<>"'`，。；！、（）【】《》「」\u3000\u200b]+)"#, options: [.caseInsensitive])

    /// Every web address in `text`, in order, with trailing punctuation dropped.
    static func urls(in text: String) -> [URL] {
        let range = NSRange(text.startIndex..., in: text)
        var found: [(Int, String)] = []
        for match in schemed.matches(in: text, range: range) {
            if let r = Range(match.range, in: text) { found.append((match.range.location, String(text[r]))) }
        }
        for match in bare.matches(in: text, range: range) {
            guard let r = Range(match.range(at: 1), in: text) else { continue }
            // A bare match inside a schemed link is the same link.
            if found.contains(where: { $0.0 <= match.range.location && match.range.location < $0.0 + $0.1.utf16.count }) { continue }
            found.append((match.range.location, "https://" + text[r]))
        }
        return found.sorted { $0.0 < $1.0 }.compactMap { _, raw in
            var value = raw
            while let last = value.last, ".,;:!?)]}>…".contains(last) { value.removeLast() }
            if value.lowercased().hasPrefix("spotify:") {
                // spotify:playlist:ID → its web address.
                let parts = value.split(separator: ":")
                guard parts.count == 3, parts[1] == "playlist" else { return nil }
                return URL(string: "https://open.spotify.com/playlist/" + parts[2])
            }
            return URL(string: value) ?? URL(string: value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed + "#%") ?? "")
        }
    }

    /// The playlist `url` names, or nil when it is no playlist link this app reads.
    public static func parse(_ url: URL) -> MusicPlaylistLink? {
        guard let host = url.host?.lowercased() else { return nil }
        if let id = MusicCommunity.playlistID(in: url) { return MusicPlaylistLink(service: .yingxia, id: id, url: url) }
        let path = url.path
        // NetEase and Migu keep the route after "#" ("music.163.com/#/playlist?id=1").
        let fragment = url.fragment ?? ""
        let route = path + "#" + fragment
        func query(_ name: String) -> String? {
            let fromURL = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
            let fromFragment = URLComponents(string: "x://x" + (fragment.hasPrefix("/") ? fragment : "/" + fragment))?
                .queryItems?.first { $0.name == name }?.value
            return (fromURL ?? fromFragment).flatMap { $0.isEmpty ? nil : $0 }
        }
        func first(_ pattern: String, in text: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let r = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
        func digits(_ value: String?) -> String? { value.flatMap { $0.allSatisfy(\.isNumber) && !$0.isEmpty ? $0 : nil } }
        func link(_ service: MusicPlaylistService, _ id: String, storefront: String? = nil) -> MusicPlaylistLink {
            MusicPlaylistLink(service: service, id: id, url: url, storefront: storefront)
        }
        func ends(_ suffix: String) -> Bool { host == suffix || host.hasSuffix("." + suffix) }

        // NetEase Cloud Music
        if ["163cn.tv", "163cn.link", "163cn.com"].contains(where: ends) { return link(.netease, "") }
        if ends("music.163.com") {
            guard route.contains("playlist") || route.contains("toplist") else { return nil }
            if let id = digits(query("id")) ?? first(#"playlist/(\d+)"#, in: route) { return link(.netease, id) }
            return nil
        }
        // QQ Music
        if ends("qq.com"), host.contains("y.qq.com") {
            if path.contains("/fcgi-bin/u") { return link(.qq, "") }
            if let id = first(#"/playlist/(\d+)"#, in: path) { return link(.qq, id) }
            if route.contains("taoge") || route.contains("playlist") || route.contains("songlist") || route.contains("details") {
                if let id = digits(query("id")) ?? digits(query("disstid")) ?? digits(query("dissid")) { return link(.qq, id) }
            }
            return nil
        }
        // Kugou: a playlist's global ID, an encoded one (gcid_…), an old numeric one, or a page that names one.
        if ends("kugou.com") {
            let whole = url.absoluteString.removingPercentEncoding ?? url.absoluteString
            if let id = first(#"(collection_\d+_\d+_\d+_\d+)"#, in: whole) { return link(.kugou, id) }
            if let id = first(#"(gcid_[A-Za-z0-9]+)"#, in: whole) { return link(.kugou, id) }
            if let id = first(#"/special/single/(\d+)"#, in: path) ?? digits(query("specialid")).flatMap({ $0 == "0" ? nil : $0 }) {
                return link(.kugou, "special_" + id)
            }
            // Share links (t1.kugou.com/song.html?id=…, zlist pages) say which playlist only once opened.
            if host.hasPrefix("t1.") || host.hasPrefix("t.") || path.contains("zlist") || path.contains("/share/") || path.contains("songlist") {
                return link(.kugou, "")
            }
            return nil
        }
        // Kuwo
        if ends("kuwo.cn") {
            if host == "t.kuwo.cn" || path.hasPrefix("/s/") { return link(.kuwo, "") }
            if let id = first(#"playlist(?:_detail)?/(\d+)"#, in: route) { return link(.kuwo, id) }
            if route.contains("playlist"), let id = digits(query("pid")) ?? digits(query("id")) { return link(.kuwo, id) }
            return nil
        }
        // Migu
        if ends("migu.cn") {
            if host == "c.migu.cn" { return link(.migu, "") }
            if let id = first(#"/playlist/(\d+)"#, in: path) { return link(.migu, id) }
            if route.lowercased().contains("playlist") || route.contains("songlist"),
               let id = digits(query("playlistId")) ?? digits(query("id")) ?? digits(query("musicListId")) { return link(.migu, id) }
            return nil
        }
        // Qishui (汽水音乐)
        if host == "qishui.douyin.com" || host.hasSuffix("qishui.com") || host == "music.douyin.com" || host.hasSuffix("luna.douyin.com") {
            if path.hasPrefix("/s/") { return link(.qishui, "") }
            if route.contains("playlist"), let id = digits(query("playlist_id")) ?? digits(query("id")) { return link(.qishui, id) }
            return nil
        }
        // Apple Music: music.apple.com/cn/playlist/name/pl.xxx
        if host == "music.apple.com" || host == "itunes.apple.com" || host == "geo.music.apple.com" {
            guard let id = first(#"/playlist/(?:[^/]+/)?(pl\.[A-Za-z0-9-]+)"#, in: path) else { return nil }
            let storefront = url.pathComponents.dropFirst().first.flatMap { $0.count == 2 ? $0.lowercased() : nil }
            return link(.appleMusic, id, storefront: storefront)
        }
        // Spotify
        if host == "spotify.link" || host == "spotify.app.link" { return link(.spotify, "") }
        if host == "open.spotify.com" || host == "play.spotify.com" {
            guard let id = first(#"/playlist/([A-Za-z0-9]{10,40})"#, in: path) else { return nil }
            return link(.spotify, id)
        }
        // YouTube and YouTube Music: any page naming a list, except the private Liked and Watch Later lists.
        if ends("youtube.com") || host == "youtu.be" {
            guard let list = query("list"), list.count >= 10, list.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil,
                  !["LL", "WL", "LM"].contains(list) else { return nil }
            return link(.youtube, list)
        }
        return nil
    }
}

private extension CharacterSet {
    static func + (lhs: CharacterSet, rhs: String) -> CharacterSet { lhs.union(CharacterSet(charactersIn: rhs)) }
}
