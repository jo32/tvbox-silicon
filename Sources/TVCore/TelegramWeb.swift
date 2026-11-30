import Foundation

/// Reads public Telegram channels through the web preview (`https://t.me/s/<name>`): no account,
/// no API keys. Ported from iDuanJu (GPL-3.0, https://github.com/my-name-is-alan/iDuanJu).
/// Channels whose preview Telegram disabled can't be read here; the landing page still says why.

enum TGHTML {
    static func re(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }
    /// Every capture group of the first match, nil when there is none.
    static func groups(_ p: String, _ s: String) -> [String]? {
        let m = re(p).firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
        guard let m else { return nil }
        return (0..<m.numberOfRanges).map { range in
            let r = m.range(at: range)
            return r.location == NSNotFound ? "" : (s as NSString).substring(with: r)
        }
    }
    /// The capture groups of every match.
    static func all(_ p: String, _ s: String) -> [[String]] {
        let ns = s as NSString
        return re(p).matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { i in
                let r = m.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
        }
    }
    static func replace(_ p: String, _ s: String, _ with: String) -> String {
        re(p).stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: with)
    }
    /// `&amp;` and friends → their characters, plus `&#123;` numeric entities.
    static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var t = s
        for (e, c) in [("&#39;", "'"), ("&apos;", "'"), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: e, with: c)
        }
        if t.contains("&#") {
            let re = try! NSRegularExpression(pattern: "&#(\\d+);")
            let ns = t as NSString
            var out = ""
            var start = t.startIndex
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                let r = Range(m.range, in: t)!
                out += t[start..<r.lowerBound]
                if let v = Int(ns.substring(with: m.range(at: 1))), let sc = Unicode.Scalar(v) { out.append(Character(sc)) }
                start = r.upperBound
            }
            out += t[start...]
            t = out
        }
        return t
    }
    /// Text with every tag stripped and whitespace squeezed (inline buttons, previews).
    static func cleanText(_ s: String) -> String {
        replace("\\s+", replace("<[^>]+>", s, " "), " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// The value of an attribute out of one tag.
    static func attr(_ block: String, _ names: String...) -> String {
        for name in names {
            if let m = groups(" \(name)=\"([^\"]*)\"", block), m.count > 1 { return m[1] }
        }
        return ""
    }
    /// The text of the element with this class, tags stripped.
    static func classText(_ raw: String, _ cls: String) -> String {
        guard let m = groups("<[^>]*class=\"[^\"]*\\b\(cls)[^\"]*\"[^>]*>(.*?)</", raw), m.count > 1 else { return "" }
        return cleanText(m[1])
    }
}

/// A subscribed Telegram channel. Public channels are read through the web preview (`t.me/s/<name>`).
public struct TGChannel: Codable, Hashable, Identifiable, Sendable {
    public var username: String
    public var title: String = ""
    public var avatar: String = ""
    public var subscribers: String = ""
    public var about: String = ""
    /// Built-in ad heuristics on for this channel's feed.
    public var adBlock: Bool = true
    public var addedAt: Date = Date()
    /// Set when `t.me/s/<name>` redirects away (preview disabled by Telegram or the owner).
    public var previewUnavailable: String? = nil
    public init(username: String) { self.username = username }
    public var id: String { username.lowercased() }
    public var displayName: String { title.isEmpty ? "@" + username : title }

    /// Accepts `name`, `@name`, `t.me/name`, `https://t.me/s/name`, `https://t.me/name/123`.
    public static func normalize(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["https://", "http://"] where s.lowercased().hasPrefix(p) { s = String(s.dropFirst(p.count)) }
        for p in ["www.t.me/", "t.me/s/", "t.me/", "telegram.me/s/", "telegram.me/", "@"] where s.lowercased().hasPrefix(p) {
            s = String(s.dropFirst(p.count))
        }
        if s.lowercased().hasPrefix("s/") { s = String(s.dropFirst(2)) }
        s = String(s.split(whereSeparator: { "/?#".contains($0) }).first ?? "")
        guard s.count >= 4, s.count <= 64, s.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }),
              s.unicodeScalars.allSatisfy({ $0.isASCII }) else { return nil }
        return s
    }
}

public struct TGMedia: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case photo, video, gif }
    public var kind: Kind
    /// photo: full image URL; video: thumbnail.
    public var thumb: String
    /// Direct MP4 (signed CDN URL, expires); nil when the preview says the media is too big.
    public var video: String? = nil
    public var duration: Int = 0
    /// `t.me/<channel>/<id>` of the album item (each album item is its own message).
    public var link: String = ""
    public var spoiler = false
    public var id: String { link.isEmpty ? (video ?? thumb) : link }
}

public struct TGButton: Codable, Hashable, Sendable { public var text: String; public var url: String }

public struct TGLinkPreview: Codable, Hashable, Sendable {
    public var site: String = ""
    public var title: String = ""
    public var desc: String = ""
    public var image: String = ""
    public var url: String = ""
}

public struct TGPost: Codable, Hashable, Identifiable, Sendable {
    public var channel: String
    public var msgId: Int
    public var date: Date?
    public var author: String = ""
    public var text: String = ""
    public var media: [TGMedia] = []
    public var links: [String] = []
    public var buttons: [TGButton] = []
    public var preview: TGLinkPreview? = nil
    public var views: String = ""
    public var forwardedFrom: String = ""
    public var isService = false
    public var id: String { channel.lowercased() + "/\(msgId)" }
    public var permalink: String { "https://t.me/\(channel)/\(msgId)" }
    /// Domains of every outgoing link (text links, buttons, preview).
    public var linkDomains: [String] {
        (links + buttons.map(\.url) + [preview?.url ?? ""]).compactMap { URL(string: $0)?.host?.lowercased() }
    }
    public init(channel: String, msgId: Int) { self.channel = channel; self.msgId = msgId }
}

public struct TGChannelPage: Sendable {
    public var info: TGChannel?
    public var posts: [TGPost]
    /// `?before=` cursor for the next (older) page; nil at the start of the channel.
    public var before: Int?
}

public enum TGError: LocalizedError, Sendable {
    /// `t.me/s/<name>` redirected to the landing page: the preview is off.
    case previewDisabled(String, String)
    public var errorDescription: String? {
        switch self {
        case .previewDisabled(let c, let why):
            L10n.text("The web preview of channel %@ is unavailable (%@). Only public channels with the preview on can be read here.", "@" + c, why)
        }
    }
}

/// Parses Telegram's public web preview (`https://t.me/s/<channel>`, `?before=`, `?q=`).
public enum TGParser {
    static func page(_ html: String, channel: String) -> TGChannelPage {
        let chunks = html.components(separatedBy: "<div class=\"tgme_widget_message_wrap")
        let posts = chunks.dropFirst().compactMap { post($0, channel: channel) }
        return TGChannelPage(info: info(html, channel: channel), posts: posts.sorted { $0.msgId > $1.msgId }, before: before(html, posts: posts))
    }

    static func info(_ html: String, channel: String) -> TGChannel? {
        let title = TGHTML.classText(html, "tgme_channel_info_header_title")
        guard !title.isEmpty else { return nil }
        var c = TGChannel(username: TGHTML.groups("class=\"tgme_channel_info_header_username\"[^>]*>\\s*<a[^>]*>@([A-Za-z0-9_]+)", html)?[1] ?? channel)
        c.title = title
        c.avatar = TGHTML.groups("<i class=\"tgme_page_photo_image[^\"]*\"[^>]*>\\s*<img src=\"([^\"]+)\"", html).map { TGHTML.unescape($0[1]) } ?? ""
        for m in TGHTML.all("<span class=\"counter_value\">([^<]*)</span>\\s*<span class=\"counter_type\">([^<]*)</span>", html)
            where m[2].hasPrefix("subscriber") { c.subscribers = m[1] }
        c.about = text(TGHTML.groups("<div class=\"tgme_channel_info_description\">(.*?)</div>", html)?[1] ?? "")
        return c
    }

    /// Cursor for the next older page.
    static func before(_ html: String, posts: [TGPost]) -> Int? {
        if let m = TGHTML.groups("data-before=\"(\\d+)\"", html), let n = Int(m[1]) { return n }
        if let m = TGHTML.groups("<link rel=\"prev\" href=\"[^\"]*before=(\\d+)", html), let n = Int(m[1]) { return n }
        return posts.last.map { $0.msgId - 1 }
    }

    static func post(_ raw: String, channel: String) -> TGPost? {
        guard let dp = TGHTML.groups("data-post=\"([^\"/]+)/(\\d+)\"", raw), let id = Int(dp[2]) else { return nil }
        var p = TGPost(channel: dp[1], msgId: id)
        p.isService = raw.contains("service_message")
        p.author = TGHTML.classText(raw, "tgme_widget_message_from_author")
        p.forwardedFrom = TGHTML.classText(raw, "tgme_widget_message_forwarded_from_name")
        if let t = TGHTML.groups("<time datetime=\"([^\"]+)\"", raw) { p.date = ISO8601DateFormatter().date(from: t[1]) }
        p.views = TGHTML.groups("class=\"tgme_widget_message_views\">([^<]*)<", raw)?[1] ?? ""
        // The post's own text is the last js-message_text (a reply quote comes first).
        if let body = TGHTML.all("<div class=\"tgme_widget_message_text[^\"]*js-message_text[^\"]*\"[^>]*>(.*?)</div>", raw).last?[1] {
            p.text = text(body)
            p.links = TGHTML.all("<a [^>]*href=\"([^\"]+)\"", body).map { TGHTML.unescape($0[1]) }
                .filter { $0.hasPrefix("http") || $0.hasPrefix("tg:") }
        }
        p.media = media(raw)
        p.buttons = TGHTML.all("<a class=\"tgme_widget_message_inline_button[^\"]*\"[^>]*href=\"([^\"]+)\"[^>]*>(.*?)</a>", raw)
            .map { TGButton(text: TGHTML.cleanText($0[2]), url: TGHTML.unescape($0[1])) }
        if let lp = TGHTML.groups("<a class=\"tgme_widget_message_link_preview\" href=\"([^\"]+)\"(.*?)</a>", raw) {
            p.preview = TGLinkPreview(site: TGHTML.classText(lp[2], "link_preview_site_name"),
                                      title: TGHTML.classText(lp[2], "link_preview_title"),
                                      desc: TGHTML.classText(lp[2], "link_preview_description"),
                                      image: bg(lp[2]), url: TGHTML.unescape(lp[1]))
        }
        if p.text.isEmpty, p.media.isEmpty, p.preview == nil, !p.isService {
            // Unsupported media (polls, stickers …): keep the post so paging ids stay contiguous.
            p.text = TGHTML.classText(raw, "message_media_not_supported_label")
        }
        return p
    }

    /// Photos / videos in document order (albums list each item).
    static func media(_ raw: String) -> [TGMedia] {
        let anchor = TGHTML.re("<a class=\"tgme_widget_message_(photo_wrap|video_player)([^\"]*)\"[^>]*>")
        let ns = raw as NSString
        let ms = anchor.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        return ms.enumerated().compactMap { i, m in
            let end = i + 1 < ms.count ? ms[i + 1].range.location : ns.length
            let tag = ns.substring(with: m.range)
            let seg = ns.substring(with: NSRange(location: m.range.location, length: end - m.range.location))
            let kind = ns.substring(with: m.range(at: 1)), cls = ns.substring(with: m.range(at: 2))
            let link = TGHTML.unescape(TGHTML.attr(tag, "href")).replacingOccurrences(of: "?single", with: "")
            if kind == "photo_wrap" {
                let u = bg(tag); guard !u.isEmpty else { return nil }
                return TGMedia(kind: .photo, thumb: u, link: link, spoiler: cls.contains("blured"))
            }
            let thumb = bg(TGHTML.groups("<i class=\"tgme_widget_message_video_thumb\"[^>]*>", seg)?[0] ?? "")
            let src = TGHTML.groups("<video [^>]*src=\"([^\"]+)\"", seg).map { TGHTML.unescape($0[1]) }
            let dur = TGHTML.groups("message_video_duration[^\"]*\">([0-9:]+)<", seg).map { clock($0[1]) } ?? 0
            let gif = seg.contains("tgme_widget_message_gif") || (src != nil && dur == 0 && seg.contains(" loop"))
            return TGMedia(kind: gif ? .gif : .video, thumb: thumb, video: src, duration: dur, link: link, spoiler: cls.contains("blured"))
        }
    }

    static func bg(_ s: String) -> String {
        TGHTML.groups("background-image:url\\('([^']+)'\\)", s).map { TGHTML.unescape($0[1]) } ?? ""
    }

    static func clock(_ s: String) -> Int { s.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) } }

    /// Message HTML → plain text keeping line breaks.
    static func text(_ html: String) -> String {
        var t = TGHTML.replace("<br\\s*/?>", html, "\n")
        t = TGHTML.replace("<[^>]+>", t, "")
        t = TGHTML.unescape(t)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `t.me/s/<name>` answered with a redirect to `t.me/<name>`: read the landing page's info.
    static func landing(_ html: String, channel: String) -> TGChannel {
        var c = TGChannel(username: channel)
        c.title = TGHTML.classText(html, "tgme_page_title")
        c.subscribers = TGHTML.classText(html, "tgme_page_extra")
        c.about = TGHTML.classText(html, "tgme_page_description")
        c.avatar = TGHTML.groups("<img class=\"tgme_page_photo_image\" src=\"([^\"]+)\"", html).map { TGHTML.unescape($0[1]) } ?? ""
        return c
    }

    /// Single-message embed (`t.me/<c>/<id>?embed=1`) error banner, e.g. channels Telegram restricted.
    static func embedError(_ html: String) -> String? {
        let t = TGHTML.classText(html, "tgme_widget_message_error")
        return t.isEmpty ? nil : t
    }
}

/// Settings of the Telegram web preview (plain values, readable from anywhere).
public enum TGWeb {
    public static let baseKey = "telegram.webBase"
    public static let defaultBase = "https://t.me"
    /// A user-configured reverse proxy of t.me (same paths) for networks where t.me is unreachable.
    public static var base: String {
        let b = (UserDefaults.standard.string(forKey: baseKey) ?? "").trimmingCharacters(in: .whitespaces)
        return b.isEmpty ? defaultBase : (b.hasSuffix("/") ? String(b.dropLast()) : b)
    }
    public static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
    /// Headers the CDN links (videos and thumbnails) expect.
    public static let mediaHeaders = ["User-Agent": userAgent]
}

/// Fetches preview pages.
public actor TGClient {
    public static let shared = TGClient()

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.httpCookieAcceptPolicy = .never
        return URLSession(configuration: c)
    }()

    public init() {}

    private func get(_ url: URL) async throws -> (String, URL) {
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue(TGWeb.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: r)
        guard let http = response as? HTTPURLResponse else { throw TVError.invalidURL }
        guard (200..<300).contains(http.statusCode) else { throw TVError.http(http.statusCode) }
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        return (text, http.url ?? url)
    }

    /// Newest page (before == nil) or older posts before a message id; `query` uses the preview's search.
    public func page(_ channel: String, before: Int? = nil, query: String? = nil) async throws -> TGChannelPage {
        var c = URLComponents(string: TGWeb.base + "/s/" + channel)!
        var q: [URLQueryItem] = []
        if let query, !query.isEmpty { q.append(URLQueryItem(name: "q", value: query)) }
        if let before { q.append(URLQueryItem(name: "before", value: String(before))) }
        c.queryItems = q.isEmpty ? nil : q
        let (html, final) = try await get(c.url!)
        if !final.path.hasPrefix("/s/") {
            // t.me/s redirected to the landing page: preview disabled for this channel.
            let why = await restrictionReason(channel) ?? L10n.text("The channel turned off its web preview, or it is not public.")
            throw TGError.previewDisabled(channel, why)
        }
        return TGParser.page(html, channel: channel)
    }

    /// Landing page info (title / subscribers) — works even when the preview is disabled.
    public func landing(_ channel: String) async throws -> TGChannel {
        let (html, _) = try await get(URL(string: TGWeb.base + "/" + channel)!)
        return TGParser.landing(html, channel: channel)
    }

    /// Telegram shows the restriction reason on single-message embeds.
    public func restrictionReason(_ channel: String) async -> String? {
        guard let u = URL(string: TGWeb.base + "/\(channel)/1?embed=1&mode=tme"), let (html, _) = try? await get(u) else { return nil }
        guard let e = TGParser.embedError(html) else { return nil }
        if e.contains("pornographic") { return L10n.text("Telegram restricts this channel's web preview for adult content.") }
        if e.lowercased().contains("not found") || e.contains("isn’t accessible") || e.contains("isn't accessible") { return nil }
        return e
    }

    /// Fresh copy of one post (video URLs carry an expiring token).
    public func post(_ channel: String, _ id: Int) async throws -> TGPost? {
        let p = try await page(channel, before: id + 1)
        return p.posts.first { $0.msgId == id }
    }
}

/// Built-in ad heuristics for channel feeds (score ≥ 3 = ad).
public enum TGFilter {
    static let adTags = ["#广告", "#推广", "#赞助", "#ad", "#ads", "#promo", "#sponsored", "【广告】", "[广告]", "（广告）", "(广告)",
                         "广告合作", "商务合作", "投放广告", "广告投放", "sponsored", "advertisement"]
    /// Gambling / casino / payment-scam words that almost never appear in normal channel posts.
    static let spamWords = ["博彩", "娱乐城", "百家乐", "真人荷官", "体育投注", "首充", "彩金", "返水", "棋牌", "赌场", "老虎机", "电子游艺",
                            "usdt", "担保交易", "日赚", "躺赚", "跑分", "代收代付", "网赚", "引流", "接单", "实体店招商", "开户", "存款", "提款秒到",
                            "注册送", "注册即送", "充值", "返利", "佣金"]
    static let callToAction = ["点击", "立即", "下载", "注册", "入口", "官网", "进群", "加群", "联系", "咨询", "福利", "优惠", "领取", "免费领", "扫码",
                               "join", "click", "download", "register", "sign up", "bonus"]

    public struct Verdict: Hashable, Sendable {
        public var blocked: Bool
        public var reason: String
        public static let pass = Verdict(blocked: false, reason: "")
    }

    /// Score-based check; ≥ 3 points = ad.
    public static func heuristic(_ p: TGPost) -> Verdict {
        if p.isService { return .pass }
        let lower = p.text.lowercased()
        var score = 0, why: [String] = []
        if let t = adTags.first(where: { lower.contains($0.lowercased()) }) { score += 3; why.append(t) }
        let spam = spamWords.filter { lower.contains($0) }
        if spam.count >= 2 { score += 3; why.append(spam.prefix(3).joined(separator: "/")) }
        else if spam.count == 1 { score += 1 }
        let cta = callToAction.contains { lower.contains($0) }
        let own = p.channel.lowercased()
        let external = p.buttons.filter { !isOwn($0.url, channel: own) }
        if !external.isEmpty { score += cta || !spam.isEmpty ? 3 : 1; why.append(L10n.text("%lld outbound button(s)", external.count)) }
        // Pure promo: short text that is mostly links elsewhere / invite links, no media.
        let invites = (p.links + p.buttons.map(\.url)).filter { $0.contains("t.me/+") || $0.contains("joinchat") || $0.contains("t.me/addlist") }
        let foreign = p.links.filter { !isOwn($0, channel: own) }
        let stripped = TGHTML.replace("https?://\\S+|t\\.me/\\S+|@[A-Za-z0-9_]{4,}", p.text, "").trimmingCharacters(in: .whitespacesAndNewlines)
        if p.media.isEmpty, !foreign.isEmpty || !invites.isEmpty, stripped.count < 60 {
            score += cta || !invites.isEmpty ? 3 : 2; why.append("t.me/+")
        }
        if !invites.isEmpty, cta { score += 1 }
        if lower.contains("置顶") || lower.contains("pinned"), !foreign.isEmpty || !external.isEmpty { score += 2 }
        return score >= 3 ? Verdict(blocked: true, reason: why.joined(separator: " · ")) : .pass
    }

    public static func isOwn(_ url: String, channel: String) -> Bool {
        guard let c = URLComponents(string: url), let h = c.host?.lowercased() else { return true }
        if h == "t.me" || h == "telegram.me" {
            let first = c.path.split(separator: "/").first.map { $0.lowercased() } ?? ""
            return first == channel || first == "s" || first.isEmpty
        }
        return false
    }

    public static func verdict(_ p: TGPost, adBlock: Bool) -> Verdict {
        adBlock ? heuristic(p) : .pass
    }
}
