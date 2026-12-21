import Foundation

/// Xiaoyuzhou FM (小宇宙) show and episode pages (#8283). The site is a Next.js app: each page carries the show or
/// episode as JSON in `<script id="__NEXT_DATA__">…</script>`, under `props.pageProps.podcast` or
/// `props.pageProps.episode`. Reading that page gives the show and its latest episodes without the show's RSS host,
/// which may refuse the request (the "this podcast's host didn't send its episode list" error).
public enum Xiaoyuzhou {
    public enum Link: Equatable, Sendable {
        case podcast(pid: String)
        case episode(eid: String)
    }

    public static let host = "xiaoyuzhoufm.com"

    /// Whether an address is on Xiaoyuzhou FM or one of its subdomains.
    public static func isXiaoyuzhou(_ url: URL) -> Bool {
        guard let name = url.host()?.lowercased() else { return false }
        return name == host || name.hasSuffix("." + host)
    }

    /// The show or episode a Xiaoyuzhou link names (`/podcast/<pid>`, `/episode/<eid>`); nil for anything else.
    public static func link(_ url: URL) -> Link? {
        guard isXiaoyuzhou(url) else { return nil }
        let parts = url.pathComponents.filter { !$0.isEmpty && $0 != "/" }
        guard parts.count >= 2 else { return nil }
        let id = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        switch parts[0].lowercased() {
        case "podcast": return .podcast(pid: id)
        case "episode": return .episode(eid: id)
        default: return nil
        }
    }

    /// The first Xiaoyuzhou link in text, alone or inside share text, with trailing punctuation dropped.
    public static func link(inText text: String) -> URL? {
        let pattern = #"(?i)https?://(?:[a-z0-9-]+\.)?xiaoyuzhoufm\.com/[^\s<>"'`，。；！？、（）【】《》「」\u3000\u200b]+"#
        guard let match = text.range(of: pattern, options: .regularExpression) else { return nil }
        var address = String(text[match])
        while let last = address.last, ".,;:!?)]}，。；：！？）」』】".contains(last) { address.removeLast() }
        guard let url = URL(string: address), link(url) != nil else { return nil }
        return url
    }

    public static func podcastPageURL(pid: String) -> URL? {
        URL(string: "https://www.xiaoyuzhoufm.com/podcast/\(pid)")
    }

    public static func episodePageURL(eid: String) -> URL? {
        URL(string: "https://www.xiaoyuzhoufm.com/episode/\(eid)")
    }

    /// The show page a Xiaoyuzhou link stands for: a show link as itself, an episode link resolved through its page.
    /// Nil for any other address, and when an episode page can't be read.
    public static func podcastFeedURL(for url: URL, http: HTTPClient = HTTPClient()) async -> URL? {
        switch link(url) {
        case .podcast: return url
        case .episode:
            guard let (data, _) = try? await http.get(url, fresh: true, limit: PodcastFeed.fetchLimit) else { return nil }
            return episodePid(html: data).flatMap { podcastPageURL(pid: $0) }
        case nil: return nil
        }
    }

    /// The show id an episode page names (`episode.pid`, else its nested `podcast.pid`).
    public static func episodePid(html: Data) -> String? {
        guard let root = nextData(html), let props = pageProps(root),
              let episode = props["episode"] as? [String: Any] else { return nil }
        if let pid = text(episode["pid"])?.trimmingCharacters(in: .whitespacesAndNewlines), !pid.isEmpty { return pid }
        if let podcast = episode["podcast"] as? [String: Any], let pid = text(podcast["pid"]),
           !pid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return pid }
        return nil
    }

    /// The show and its latest episodes from a fetched Xiaoyuzhou show page. `feed` is the address the show is known
    /// by (its show page). Throws `PodcastFeedError.noEpisodeList` when the page carries no show.
    public static func read(_ html: Data, page: URL, feed: URL) throws -> (show: PodcastShow, episodes: [PodcastEpisode]) {
        guard let root = nextData(html), let props = pageProps(root),
              let podcast = props["podcast"] as? [String: Any] else {
            Diagnostics.shared.record(.info, "podcasts", "xiaoyuzhou page unreadable host=\(page.host() ?? "-")")
            throw PodcastFeedError.noEpisodeList
        }
        return try parse(podcast: podcast, page: page, feed: feed)
    }

    /// The show and its episodes from a Xiaoyuzhou show page's HTML; the show's own page is the feed.
    public static func parse(html: Data, page: URL) throws -> (show: PodcastShow, episodes: [PodcastEpisode]) {
        try read(html, page: page, feed: page)
    }

    static func parse(podcast: [String: Any], page: URL, feed: URL) throws -> (show: PodcastShow, episodes: [PodcastEpisode]) {
        var pid = text(podcast["pid"]) ?? ""
        if pid.isEmpty, case .podcast(let fromPage)? = link(page) { pid = fromPage }
        guard !pid.isEmpty else { throw PodcastFeedError.noEpisodeList }
        let pageURL = podcastPageURL(pid: pid) ?? page
        let title = (text(podcast["title"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let description = text(podcast["description"]) ?? text(podcast["brief"]) ?? ""
        let summary = HTMLText.plain(description)
        let image = (podcast["image"] as? [String: Any]).flatMap { text($0["picUrl"]) }.flatMap { URL(string: $0) }
        let shownotes = (podcast["episodes"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
        var episodes: [PodcastEpisode] = []
        var seen = Set<String>()
        for raw in shownotes {
            guard let episode = episode(from: raw, feed: feed) else { continue }
            guard seen.insert(episode.guid).inserted else { continue }
            episodes.append(episode)
        }
        episodes = Array(episodes.enumerated().sorted { lhs, rhs in
            switch (lhs.element.published, rhs.element.published) {
            case let (l?, r?) where l != r: return l > r
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.offset < rhs.offset
            }
        }.prefix(PodcastFeed.episodeLimit).map(\.element))
        let latest = parseDate(text(podcast["latestEpisodePubDate"])) ?? episodes.compactMap(\.published).max()
        let author = text(podcast["author"]).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let show = PodcastShow(feed: feed, title: title.isEmpty ? (pageURL.host() ?? pageURL.absoluteString) : title,
                               author: author, summary: summary.isEmpty ? nil : String(summary.prefix(PodcastFeed.summaryLimit * 2)),
                               image: image, link: pageURL, added: Date(), fetched: Date(), latest: latest)
        return (show, episodes)
    }

    /// One episode of a show page, or nil when it can't be played (no enclosure, or private media).
    static func episode(from raw: [String: Any], feed: URL) -> PodcastEpisode? {
        if let isPrivate = raw["isPrivateMedia"] as? Bool, isPrivate { return nil }
        if let status = text(raw["status"])?.uppercased(), status == "DELETED" || status == "PRIVATE" { return nil }
        guard let enclosure = raw["enclosure"] as? [String: Any], let address = text(enclosure["url"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              !address.isEmpty, let audio = URL(string: address) else { return nil }
        let eid = (text(raw["eid"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let guid = eid.isEmpty ? audio.absoluteString : eid
        let title = (text(raw["title"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let description = text(raw["description"]) ?? text(raw["shownotes"]) ?? ""
        let plain = HTMLText.plain(description)
        let media = raw["media"] as? [String: Any]
        let mime = (text(media?["mimeType"]) ?? text(raw["mimeType"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = (raw["duration"] as? NSNumber)?.doubleValue ?? Double(text(raw["duration"]) ?? "")
        let image = (raw["image"] as? [String: Any]).flatMap { text($0["picUrl"]) }.flatMap { URL(string: $0) }
        return PodcastEpisode(feed: feed, guid: guid,
                              title: title.isEmpty ? audio.deletingPathExtension().lastPathComponent : title,
                              published: parseDate(text(raw["pubDate"])),
                              duration: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                              summary: plain.isEmpty ? nil : String(plain.prefix(PodcastFeed.summaryLimit)),
                              audio: audio, type: mime, image: image,
                              link: eid.isEmpty ? nil : episodePageURL(eid: eid))
    }

    // MARK: Page data

    private static let nextDataPattern = try! NSRegularExpression(
        pattern: #"<script[^>]*\bid=["']__NEXT_DATA__["'][^>]*>(.*?)</script>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])

    /// The parsed `__NEXT_DATA__` JSON object of a Next.js page, or nil when the page has none or it isn't valid JSON.
    static func nextData(_ html: Data) -> [String: Any]? {
        let text = String(decoding: html, as: UTF8.self)
        let range = NSRange(text.startIndex..., in: text)
        guard let match = nextDataPattern.firstMatch(in: text, options: [], range: range), match.numberOfRanges > 1,
              let payloadRange = Range(match.range(at: 1), in: text) else { return nil }
        let payload = String(text[payloadRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = payload.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return object
    }

    static func pageProps(_ root: [String: Any]) -> [String: Any]? {
        ((root["props"] as? [String: Any])?["pageProps"]) as? [String: Any]
    }

    static func parseDate(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }

    private static func text(_ value: Any?) -> String? {
        switch value {
        case let text as String: text
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }
}
