import Foundation

/// The app's own deep links (#6550, #3142), for other apps, Shortcuts and the web:
///
/// - `yingxia://search?q=<text>`: Global Search for the text.
/// - `yingxia://source/<key>`: a source's page, by its key in the subscription (or its name).
/// - `yingxia://play?url=<http(s) address>`: plays the address, as Settings › Play a URL does.
/// - `yingxia://continue`: carries on with the latest title in Playback History.
/// - `yingxia://continue-reading`: carries on with the book or comic read most recently (#8377).
/// - `yingxia://layout/<id>`: a layout's page in the Layout Store, which its web page `/l/<id>` opens.
///
/// Every part is checked here, so a link from anywhere can't reach more than these: text is trimmed and capped, a
/// play link must be http or https with a host (never a file or another scheme). Anything else is nil and is left
/// to the scheme's other links (widgets, imports).
public enum AppLink: Equatable, Sendable {
    case search(String)
    case source(String)
    case play(URL)
    case continueWatching
    case continueReading
    /// A Watch Together room, by its code (`yingxia://watch/K7PQ2M9X`).
    case watch(String)
    /// A layout of the Layout Store, by its id.
    case layout(String)

    public static let scheme = "yingxia"
    /// Longer than any title or key a person types; past it the link is refused rather than cut.
    static let maxText = 200
    static let maxAddress = 4096

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = components.queryItems ?? []
        func value(_ names: String...) -> String? {
            items.first { names.contains($0.name.lowercased()) }?.value
        }
        let path = components.path.split(separator: "/").map(String.init)
        switch components.host?.lowercased() ?? "" {
        case "search":
            guard path.isEmpty, let text = Self.text(value("q", "query", "keyword")) else { return nil }
            self = .search(text)
        case "source":
            // `source/<key>`, or `source?key=<key>` for keys with a slash.
            let key = path.count == 1 ? path[0] : (path.isEmpty ? value("key") : nil)
            guard let key = Self.text(key) else { return nil }
            self = .source(key)
        case "play":
            guard path.isEmpty, let address = value("url"), let url = Self.playable(address) else { return nil }
            self = .play(url)
        case "continue", "continue-watching":
            guard path.isEmpty else { return nil }
            self = .continueWatching
        case "continue-reading":
            guard path.isEmpty else { return nil }
            self = .continueReading
        case "watch":
            guard path.count == 1, let code = WatchRoom.code(in: path[0]) else { return nil }
            self = .watch(code)
        case "layout":
            guard path.count == 1, let id = Self.layoutID(path[0]) else { return nil }
            self = .layout(id)
        default:
            return nil
        }
    }

    /// The layout someone pasted the link of, the web page's or the app's own; nil for any other text.
    public static func layout(in text: String) -> String? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        if case .layout(let id)? = AppLink(url: url) { return id }
        let path = url.path(percentEncoded: false).split(separator: "/").map(String.init)
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host()?.lowercased() == Audience.website.host(), path.count == 2, path[0] == "l" else { return nil }
        return layoutID(path[1])
    }
    /// `l-` and 16 hexadecimal digits; a web address leaves the `l-` out.
    private static func layoutID(_ text: String) -> String? {
        let digits = text.hasPrefix("l-") ? String(text.dropFirst(2)) : text
        return digits.count == 16 && digits.allSatisfy { "0123456789abcdef".contains($0) } ? "l-" + digits : nil
    }

    /// A web page of Yingxia's own: a Watch Together invitation, a shared recommendation, profile or playlist, or the
    /// website's other pages and feeds, or a download of the app. Never a source.
    public static func isOwnPage(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        return host == WatchRoomService.home.host() || host == Audience.website.host() || host == "download.getmegaportal.com"
    }

    /// The link for this action, `yingxia://…` with its parts escaped.
    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case let .search(text):
            components.host = "search"
            components.queryItems = [URLQueryItem(name: "q", value: text)]
        case let .source(key):
            components.host = "source"
            components.queryItems = [URLQueryItem(name: "key", value: key)]
        case let .play(address):
            components.host = "play"
            components.queryItems = [URLQueryItem(name: "url", value: address.absoluteString)]
        case .continueWatching:
            components.host = "continue"
        case .continueReading:
            components.host = "continue-reading"
        case let .watch(code):
            components.host = "watch"
            components.path = "/" + code
        case let .layout(id):
            components.host = "layout"
            components.path = "/" + id
        }
        return components.url!
    }

    /// Text from a link: control characters and runs of spaces become one space; empty or over-long is nil.
    public static func text(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let words = raw.components(separatedBy: CharacterSet.controlCharacters.union(.whitespacesAndNewlines))
            .filter { !$0.isEmpty }
        let text = words.joined(separator: " ")
        guard !text.isEmpty, text.count <= maxText else { return nil }
        return text
    }

    /// An address to play: http or https with a host, read as Play a URL reads a typed one; nil for anything else.
    public static func playable(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxAddress,
              let url = try? WebAddress.resolve(typed: trimmed),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else { return nil }
        return url
    }
}
