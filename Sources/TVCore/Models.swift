import Foundation

public enum TVError: LocalizedError, Sendable {
    case invalidURL, invalidConfiguration, emptyPlaylist, http(Int), unsupported(String)
    public var errorDescription: String? {
        switch self {
        case .invalidURL: L10n.text("Enter a valid HTTP or HTTPS URL.")
        case .invalidConfiguration: L10n.text("No valid TVBox sources or live playlists were found.")
        case .emptyPlaylist: L10n.text("No HTTP/HTTPS channels were found in this playlist.")
        case .http(let code): L10n.text("The server returned HTTP %lld.", code)
        case .unsupported(let reason): reason
        }
    }
}

/// A plugin host's error envelope: a user-facing reason, plus a diagnostics line that keeps the
/// error code and stack trace so a failing source can be fixed later without reproducing it.
public enum PluginFailure {
    public static func message(_ envelope: [String: JSONValue], language: String? = nil) -> String? {
        guard let detail = envelope["error"]?.string else { return nil }
        if let login = CloudDriveLoginRequired(envelope: envelope) { return login.message(language: language) }
        let missing = envelope["missingClass"]?.string
        switch envelope["errorCode"]?.string {
        case "source_http":
            if let host = envelope["host"]?.string, let status = envelope["status"]?.int {
                return L10n.text("The source %@ returned HTTP %lld.", host, status, language: language)
            }
        case "source_network":
            if let host = envelope["host"]?.string { return L10n.text("The source %@ could not be reached. Retry later.", host, language: language) }
        case "source_empty": return L10n.text("The plugin returned no content. Try another source.", language: language)
        case "embedded_request": return L10n.text("The plugin runtime could not complete this request. Try again or use another source.", language: language)
        case "source_timeout": return L10n.text("The source took too long to respond, so Yingxia stopped waiting. Try another line, or try again later.", language: language)
        case "unsupported_native_library": return L10n.text("This plugin is not supported: ftyguard_v8.so is missing.", language: language)
        case "unsupported_android":
            if let missing { return L10n.text("This source needs an Android feature that isn't supported yet: %@.", missing, language: language) }
            return L10n.text("This source requires Android features that the plugin runtime does not support yet.", language: language)
        case "android_screen":
            return L10n.text("This entry opens the source's own settings or sign-in screen (such as a QR code), which Yingxia can't show. Sign in under Settings → Cloud Drive Accounts instead.", language: language)
        case "class_conversion":
            if let broken = envelope["brokenClass"]?.string {
                return L10n.text("This plugin couldn't be prepared on this device (%@ could not be converted).", broken, language: language)
            }
            return L10n.text("This plugin couldn't be prepared on this device (missing %@).", missing ?? detail, language: language)
        case "plugin_message":
            // The plugin's own words, such as a drive it has no sign-in for (#408).
            if let text = envelope["message"]?.string { return L10n.text("The source says: %@", text, language: language) }
        case "plugin_crash":
            return L10n.text("The source's plugin crashed. The site may have changed; try another source.", language: language)
        default: break
        }
        // The spider class is not in the JAR the subscription points at: a subscription error, not a site error.
        if let name = PluginClassMissing.className(in: detail) {
            return L10n.text("This subscription's plugin package doesn't include %@. Ask the subscription's maintainer or use another source.", name, language: language)
        }
        return L10n.text("Plugin error: %@", detail, language: language)
    }

    /// The plugin itself failed (crash, conversion, Android gap), as opposed to the site or network.
    static func inPlugin(_ envelope: [String: JSONValue]) -> Bool {
        switch envelope["errorCode"]?.string {
        case "plugin_crash", "unsupported_android", "android_screen", "class_conversion", nil: return envelope["error"] != nil
        default: return false
        }
    }

    /// The first line names the failure, so reports group by it; `archive` is the plugin's SHA-256.
    public static func diagnostic(source: String, _ envelope: [String: JSONValue], archive: String? = nil) -> String {
        let error = envelope["error"]?.string ?? ""
        let summary = error.prefix { $0 != "\n" }
        var line = "source=\(source) code=\(envelope["errorCode"]?.string ?? "unclassified") \(summary)"
        if let missing = envelope["missingClass"]?.string { line += " missingClass=\(missing)" }
        if let broken = envelope["brokenClass"]?.string { line += " brokenClass=\(broken)" }
        let trace = envelope["trace"]?.string ?? ""
        // The trace repeats the rest of a multi-line error (a VerifyError's bytecode details).
        if trace.isEmpty, summary.endIndex < error.endIndex { line += error[summary.endIndex...] }
        // Which runtime and which archive: a stale host or a changed plugin explains many failures.
        let build = [envelope["host"]?.string.map { "host=\($0)" }, archive.map { "archive=\($0.prefix(12))" }].compactMap { $0 }
        if !build.isEmpty { line += "\n" + build.joined(separator: " ") }
        if !trace.isEmpty { line += "\n" + trace }
        return line
    }
}

public enum JSONValue: Codable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) {
            // A whole number past 2^53 loses digits as a Double, and an ID that long (a source's 18-digit `vod_id`) then
            // named another video, or none: those keep their digits as text.
            if abs(v) >= 0x1p53, let exact = (try? c.decode(Int64.self)).map(String.init) ?? (try? c.decode(UInt64.self)).map(String.init),
               exact != String(format: "%.0f", v) { self = .string(exact) } else { self = .number(v) }
        }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else { self = .array(try c.decode([JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    public var string: String? {
        switch self {
        case .string(let v): v
        case .number(let v): v.rounded() == v ? String(format: "%.0f", v) : String(v)
        default: nil
        }
    }
    public var int: Int? { string.flatMap(Int.init) }
    public var object: [String: JSONValue]? { if case .object(let v) = self { v } else { nil } }
    public var array: [JSONValue]? { if case .array(let v) = self { v } else { nil } }
}

public enum WebAddress {
    /// An address a person typed or pasted: full-width `：／` become ASCII, and a bare host such as
    /// `example.com/config.json` or `192.168.1.5:8080/a` gets `http://` (as browsers do). Text with a
    /// space, another scheme, or no dot in the host is left for `resolve` to reject.
    public static func resolve(typed text: String) throws -> URL {
        try resolve(schemed(typed: text))
    }
    /// A typed address as text, with `http://` in front of a bare `host.name/…` as `resolve(typed:)` reads it.
    public static func schemed(typed text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":").replacingOccurrences(of: "／", with: "/")
        if value.range(of: "^[^\\s/?#:]+\\.[^\\s/?#:]+(:[0-9]+)?([/?#]\\S*)?$", options: .regularExpression) != nil {
            value = "http://" + value
        }
        return value
    }
    /// The address of a server a person typed in Cloud Files' Add Server form (#3618). A bare `host:port` gets a
    /// scheme even without a dot (`nas:8096`): `https://` for port 443, else `http://`. Port 443 always speaks TLS, so
    /// `http://host:443` becomes `https://host`, and a scheme's own port (443, 80) is left out: some reverse proxies
    /// turn away the `Host: host:443` an explicit port sends.
    public static func server(typed text: String) throws -> URL {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{FF1A}", with: ":").replacingOccurrences(of: "\u{FF0F}", with: "/")
        if value.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) == nil,
           value.range(of: "^[^\\s/?#:@]+(:[0-9]+)?([/?#]\\S*)?$", options: .regularExpression) != nil {
            let tls = value.range(of: "^[^/?#]*:443([/?#]|$)", options: .regularExpression) != nil
            value = (tls ? "https://" : "http://") + value
        }
        let url = try resolve(value)
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let port = parts.port else { return url }
        let scheme = parts.scheme?.lowercased()
        if port == 443 { parts.scheme = "https"; parts.port = nil } else if port == 80, scheme == "http" { parts.port = nil }
        return parts.url ?? url
    }

    public static func resolve(_ text: String, relativeTo base: URL? = nil) throws -> URL {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // As browsers do (WHATWG URL), an absolute http(s) address ignores missing or extra slashes:
        // "https:/host/path" is "https://host/path". Only standalone addresses: a base keeps Foundation's rules.
        if base == nil { value = value.replacingOccurrences(of: "^(?i)(https?):/+", with: "$1://", options: .regularExpression) }
        // Encode Unicode without re-encoding existing %HH sequences. Foundation's
        // automatic repair can otherwise turn %26 into %2526 in mixed Unicode URLs.
        var allowed = CharacterSet.urlFragmentAllowed
        allowed.insert(charactersIn: "#")
        guard !value.isEmpty, let escaped = value.addingPercentEncoding(withAllowedCharacters: allowed) else { throw TVError.invalidURL }
        var encoded = escaped.replacingOccurrences(of: "%25([0-9A-Fa-f]{2})", with: "%$1", options: .regularExpression)
        // Brackets are legal in an IPv6 authority, but must be escaped in filenames.
        // Leaving a filename's brackets raw makes Foundation repair the whole URL,
        // encoding existing percent escapes a second time.
        if let authority = encoded.range(of: "^(?:[A-Za-z][A-Za-z0-9+.-]*:)?//[^/?#]*", options: .regularExpression) {
            let host = encoded[authority].replacingOccurrences(of: "%5B", with: "[", options: .caseInsensitive)
                .replacingOccurrences(of: "%5D", with: "]", options: .caseInsensitive)
            encoded.replaceSubrange(authority, with: host)
        }
        guard var components = URLComponents(string: encoded) else { throw TVError.invalidURL }
        // Setting the decoded host asks Foundation to apply IDNA (Punycode).
        if let host = components.host { components.host = host }
        guard let url = components.url(relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty else { throw TVError.invalidURL }
        return url
    }
}

/// How a source runs, in preference order. `SourceStrategy` lists, searches, and defaults to lower
/// ranks first: a standard JSON API is one HTTP request, Python and Node start in well under a
/// second, and a JAR needs the JVM plus DEX conversion on first use.
public enum SourceRuntime: Int, Comparable, Codable, Sendable {
    case api, python, javascript, jar, unsupported
    public static func < (lhs: SourceRuntime, rhs: SourceRuntime) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct Site: Identifiable, Codable, Hashable, Sendable {
    public let key: String
    /// Its name: the subscription's, or the one the viewer gave it (`SourceAliases`, #7202).
    public internal(set) var name: String
    public let type: Int
    public let api: String
    public let raw: [String: JSONValue]
    /// The subscription this source came from, once several are merged; see `Subscription.merge`.
    public var provenance: SourceProvenance? = nil
    /// What a type 3 api that names no kind of file turned out to hold; see `Subscription.sniffingScripts`.
    public var detectedRuntime: SourceRuntime? = nil
    /// The subscription's name for it, when the viewer gave it another (`Site.aliased`); nil otherwise.
    public internal(set) var ownName: String? = nil
    /// The viewer's note on it (`SourceAliases`).
    public internal(set) var note: String? = nil
    public var id: String { key }
    public var native: Bool { (type == 1 || type == 4) && !missingAPI }
    /// Merged subscriptions sometimes carry entries with an empty api; they cannot run anywhere.
    private var missingAPI: Bool { api.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public func pluginURL(origin: URL, fallback: URL?) throws -> URL? {
        guard let address = raw["jar"]?.string, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fallback }
        let fields = address.components(separatedBy: ";md5;")
        let url = try WebAddress.resolve(fields[0], relativeTo: origin)
        if fields.count > 1 { DeclaredChecksums.shared.declare(fields[1], for: url) }
        return url
    }
    func pluginExtension(origin: URL?) throws -> JSONValue? {
        if isBuiltIn { return builtInExtension }
        guard let origin else { return raw["ext"] }
        func resolve(_ value: JSONValue) throws -> JSONValue {
            switch value {
            case .string(let text) where text.hasPrefix("./") || text.hasPrefix("../") || text.hasPrefix("//"):
                return .string(try WebAddress.resolve(text, relativeTo: origin).absoluteString)
            case .object(let fields): return .object(try fields.mapValues(resolve))
            case .array(let items): return .array(try items.map(resolve))
            default: return value
            }
        }
        return try raw["ext"].map(resolve)
    }
    /// A CatPawOpen bundle (see CatPawOpen), whose config center signs in to drives with its own codes (`CatPawSignIn`).
    public var isCatPawOpen: Bool { raw["catPawOpen"] != nil }
    /// Whether its drive sign-in is its own — a CatPawOpen bundle's config center, a JAR plugin's own
    /// sign-in — rather than Yingxia's Cloud Drive Accounts read through `ENV` (`DriveAccess`). A
    /// CatPawOpen bundle runs as JavaScript, so `runtime` alone would put it with the `ENV` sources and
    /// send viewers to the wrong sign-in (#9204).
    public var usesOwnDriveSignIn: Bool { isCatPawOpen || runtime == .jar }
    /// Classified like TVBox: a `.js` api runs in the JavaScript host, a `.py` api (or a legacy
    /// `py_` key whose ext is the script) in the Python host, and any other type 3 api is a JAR class,
    /// unless its download showed otherwise.
    public var runtime: SourceRuntime {
        if native { return .api }
        guard type == 3, !missingAPI else { return .unsupported }
        // A CatPawOpen bundle is a Node server (see CatPawOpen): the Mac's Node, or nodejs-mobile in the app.
        if raw["catPawOpen"] != nil {
            #if os(macOS)
            return .javascript
            #elseif os(iOS) || os(tvOS)
            return EmbeddedNodeHost.available ? .javascript : .unsupported
            #else
            return .unsupported
            #endif
        }
        let path = api.lowercased()
        if path.hasSuffix(".js") || path.contains(".js?") || path.hasSuffix(".mjs") || path.contains(".mjs?") { return .javascript }
        // Yingxia private scripts (PrivateScript).
        if path.hasSuffix(".yxjs") || path.contains(".yxjs?") { return .javascript }
        if path.hasSuffix(".yxpy") || path.contains(".yxpy?") { return .python }
        if path.contains(".py") || (api.hasPrefix("py_") && raw["ext"]?.string?.lowercased().contains(".py") == true) { return .python }
        return detectedRuntime ?? .jar
    }
    /// The script a JavaScript or Python source runs, relative to the subscription.
    public func scriptURL(origin: URL) throws -> URL {
        if runtime == .python, api.hasPrefix("py_"), let script = raw["ext"]?.string { return try WebAddress.resolve(script, relativeTo: origin) }
        return try WebAddress.resolve(api, relativeTo: origin)
    }
    public var compatibility: String {
        switch runtime {
        case .api: return L10n.text("Standard API")
        case .unsupported: return L10n.text("Unsupported API")
        case .javascript, .python:
            #if os(macOS)
            if runtime == .javascript { return L10n.text("Local JavaScript · Experimental") }
            if LocalJarHost.pythonAvailable { return L10n.text("Local Python · Experimental") }
            #else
            if runtime == .javascript, ScriptRuntime.available { return L10n.text("Local JavaScript · Experimental") }
            #if os(iOS) || os(tvOS)
            if runtime == .python, EmbeddedPythonHost.available { return L10n.text("Local Python · Experimental") }
            #endif
            #endif
            return L10n.text("Requires script engine")
        case .jar:
            if isBuiltIn { return L10n.text("Recommended") }
            if runsLitePort { return L10n.text("Lite JavaScript · JAR fallback") }
            #if os(macOS) || os(iOS) || os(tvOS)
            if EmbeddedJarHost.available { return L10n.text("Local JAR · Experimental") }
            #endif
            return L10n.text("Requires Android plugin")
        }
    }
    /// The name and note count too: a source the viewer renamed must draw again.
    public static func == (lhs: Site, rhs: Site) -> Bool {
        lhs.key == rhs.key && lhs.name == rhs.name && lhs.note == rhs.note && lhs.raw == rhs.raw
    }
    public func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

public struct LiveSource: Identifiable, Codable, Hashable, Sendable {
    public let name: String
    public let url: URL
    public let headers: [String: String]
    /// The program guide its subscription entry names (`epg`): an XMLTV file, or an address with `{name}` (#802).
    public let guide: String?
    /// The subscription's JAR spider, for a playlist on Android TVBox's local server that only it can answer
    /// (`LoopbackPlaylist`).
    public var spider: LiveSpider?
    public var id: String { name + "|" + url.absoluteString }
    public init(name: String, url: URL, headers: [String: String] = [:], guide: String? = nil, spider: LiveSpider? = nil) {
        self.name = name; self.url = url; self.headers = headers; self.guide = guide; self.spider = spider
    }
}

public struct Subscription: Codable, Sendable {
    public let origin: URL
    public let importedAt: Date
    public let sites: [Site]
    public let lives: [LiveSource]
    public let raw: [String: JSONValue]
    public var spiderURL: URL? {
        guard let fields = raw["spider"]?.string?.components(separatedBy: ";md5;"),
              let url = try? WebAddress.resolve(fields[0], relativeTo: origin) else { return nil }
        if fields.count > 1 { DeclaredChecksums.shared.declare(fields[1], for: url) }
        return url
    }
    /// `headers` are the ones written after the added address (`url|User-Agent=…`); a bare playlist's channels take them.
    public static func parse(_ data: Data, origin: URL, headers: [String: String] = [:]) throws -> Subscription {
        let raw: [String: JSONValue]
        do { raw = try SubscriptionDocument.decode(data) } catch {
            // A lone Python or JavaScript spider imports as a subscription that holds just that source.
            if let single = singleSpider(data, origin: origin) { return single }
            // A bare M3U / TXT live playlist imports as a subscription that holds just that playlist.
            guard isLivePlaylist(data, origin: origin) else { throw error }
            return Subscription(origin: origin, importedAt: Date(), sites: [],
                                lives: [LiveSource(name: L10n.text("Live TV"), url: origin, headers: headers)], raw: [:])
        }
        if raw["sites"] == nil, raw["lives"] == nil,
           raw["urls"] != nil || raw["storeHouse"] != nil {
            throw TVError.unsupported(L10n.text("This URL is a subscription directory. Import an individual subscription URL from it."))
        }
        var seen = Set<String>()
        let sites = (raw["sites"]?.array ?? []).compactMap { entry -> Site? in
            guard let v = entry.object, let key = v["key"]?.string, !key.isEmpty,
                  let api = v["api"]?.string, let type = v["type"]?.int, seen.insert(key).inserted else { return nil }
            return Site(key: key, name: Site.localizedName(v) ?? v["name"]?.string ?? key, type: type, api: api, raw: v)
        }
        // A playlist on Android TVBox's local server may need the subscription's spider to answer it.
        func spider() -> LiveSpider? {
            LiveSpider.pick(sites, origin: origin, spider: raw["spider"]?.string?.components(separatedBy: ";md5;").first
                .flatMap { try? WebAddress.resolve($0, relativeTo: origin) })
        }
        func live(_ v: [String: JSONValue], address: String, name: String?) -> LiveSource? {
            let address = LoopbackPlaylist.normalize(address)
            guard let url = (try? WebAddress.resolve(address, relativeTo: origin)) ?? LiveCatalog.platformAddress(address) else { return nil }
            var headers = v["header"]?.object?.compactMapValues(\.string) ?? [:]
            if let ua = v["ua"]?.string { headers["User-Agent"] = ua }
            let guide = v["epg"]?.string.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            return LiveSource(name: name ?? L10n.text("Live TV"), url: url, headers: headers, guide: guide,
                              spider: LoopbackPlaylist.isLoopback(url) ? spider() : nil)
        }
        let lives = (raw["lives"]?.array ?? []).flatMap { entry -> [LiveSource] in
            guard let v = entry.object else { return [] }
            if let address = v["url"]?.string {
                return live(v, address: address, name: Site.localizedName(v) ?? v["name"]?.string).map { [$0] } ?? []
            }
            // TVBox's first format: `{"group":"redirect","channels":[{"name":…,"urls":["proxy://do=live&…"]}]}`, where
            // each channel is a playlist.
            return (v["channels"]?.array ?? []).compactMap { channel -> LiveSource? in
                guard let item = channel.object, let address = item["urls"]?.array?.first?.string,
                      v["group"]?.string == "redirect" || address.lowercased().hasPrefix("proxy://") else { return nil }
                return live(v, address: address, name: item["name"]?.string)
            }
        }
        guard !sites.isEmpty || !lives.isEmpty else {
            // A bare MacCMS API address (…/api.php/provide/vod) answers with its catalogue, not a
            // configuration: no sites, no lives, just `class` and `list`. The runtime already speaks
            // to such an endpoint as a type 1 source, so the address imports as one (#3441), as a
            // bare playlist imports as its own subscription.
            guard Self.isCMSResponse(raw) else { throw TVError.invalidConfiguration }
            let name = origin.host() ?? origin.absoluteString
            let site = Site(key: name, name: name, type: 1, api: origin.absoluteString,
                            raw: ["key": .string(name), "name": .string(name), "type": .number(1),
                                  "api": .string(origin.absoluteString)])
            return Subscription(origin: origin, importedAt: Date(), sites: [site], lives: [], raw: [:])
        }
        return Subscription(origin: origin, importedAt: Date(), sites: sites, lives: lives, raw: raw)
    }

    /// A MacCMS catalogue answer: a `class` list naming its categories (`type_id`/`type_name`) or a
    /// `list` of titles (`vod_id`/`vod_name`). Both keys alone prove nothing — other JSON has them —
    /// so an entry must carry the CMS fields.
    static func isCMSResponse(_ raw: [String: JSONValue]) -> Bool {
        func entries(_ key: String) -> [[String: JSONValue]] {
            (raw[key]?.array ?? []).compactMap(\.object)
        }
        return entries("class").contains { $0["type_id"] != nil && $0["type_name"]?.string != nil }
            || entries("list").contains { $0["vod_id"] != nil && $0["vod_name"]?.string != nil }
    }
    /// An M3U playlist, or a TXT one whose first channel line is a `group,#genre#` header or a `name,url`
    /// channel, with at least one channel. A malformed JSON configuration never qualifies. Decoded and
    /// scanned as the loader reads it (#5505): a GBK list, or one opening with comment or update lines the
    /// parser skips, imports bare just as it plays inside a configuration's `lives[]`.
    public static func isLivePlaylist(_ data: Data, origin: URL) -> Bool {
        let text = Playlist.text(data)
        let lines = text.replacingOccurrences(of: "\u{FEFF}", with: "").split(whereSeparator: \.isNewline)
            .lazy.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(50)
        var channels = 0, others = 0
        for line in lines {
            if line.hasPrefix("#EXTM3U") || line.hasPrefix("#EXTINF:") {
                return (try? Playlist.parse(text, origin: origin)) != nil
            }
            // Lines the parser skips — comments, and lines with no comma to split a name from an address.
            if line.hasPrefix("#") || !line.contains(",") { continue }
            let parts = line.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let playlist = parts.count == 2 && (parts[1] == "#genre#" || parts[1].contains("://"))
            if playlist, channels + others == 0 { return (try? Playlist.parse(text, origin: origin)) != nil }
            // A notice with a comma in it before the channels (#8735): the lines after it decide, by an address right
            // after the comma, which neither JSON nor a script has.
            let entry = parts.count == 2 && !"{[\"'".contains(line.first!)
                && (parts[1] == "#genre#" || parts[1].firstMatch(of: /^[A-Za-z][A-Za-z0-9+.-]*:\/\//) != nil)
            if entry { channels += 1 } else { others += 1 }
        }
        return channels > 1 && channels > others && (try? Playlist.parse(text, origin: origin)) != nil
    }
}

extension Subscription {
    /// The configuration's `hosts` redirects (`["original=alias", …]`), read as TVBox players read
    /// them: split on the first `=`, a later entry for a name replacing an earlier one. Entries
    /// without an alias, the legacy `=ip` form (which names no alias), and an alias that is not a
    /// bare host are dropped.
    public var hostRedirects: [HostRedirect] {
        var order: [String] = [], byPattern: [String: String] = [:]
        for entry in Self.hostEntries(raw["hosts"]) {
            guard let equal = entry.firstIndex(of: "=") else { continue }
            let pattern = String(entry[..<equal]).trimmingCharacters(in: .whitespaces).lowercased()
            let target = String(entry[entry.index(after: equal)...]).trimmingCharacters(in: .whitespaces).lowercased()
            guard !pattern.isEmpty, !target.isEmpty, target != "ip",
                  !target.contains("/"), !target.contains("="), !target.contains(" ") else { continue }
            if byPattern[pattern] == nil { order.append(pattern) }
            byPattern[pattern] = target
        }
        return order.map { HostRedirect(pattern: $0, target: byPattern[$0]!) }
    }

    /// The configuration's `doh` providers, in order: what the viewer may choose from (`EncryptedDNS`).
    public var dohProviders: [DohProvider] {
        (raw["doh"]?.array ?? []).compactMap { item in
            guard let fields = item.object, let url = fields["url"]?.string,
                  let parsed = URL(string: url), parsed.scheme == "https" || parsed.scheme == "http" else { return nil }
            return DohProvider(name: fields["name"]?.string ?? url, url: url,
                               ips: fields["ips"]?.array?.compactMap(\.string) ?? [])
        }
    }

    private static func hostEntries(_ value: JSONValue?) -> [String] {
        if let text = value?.string { return text.isEmpty ? [] : [text] }
        return value?.array?.compactMap(\.string) ?? []
    }
}

/// Another address of a live channel, with the request headers it needs (#679).
public struct ChannelLine: Codable, Hashable, Sendable {
    public let url: URL
    public let headers: [String: String]
    public var catchup: ChannelCatchup?
    public init(url: URL, headers: [String: String] = [:], catchup: ChannelCatchup? = nil) {
        self.url = url; self.headers = headers; self.catchup = catchup
    }
}

public struct Channel: Identifiable, Codable, Hashable, Sendable {
    public let name: String
    public let group: String
    public let url: URL
    public let logo: URL?
    public let headers: [String: String]
    /// Present for catalog videos; live channels never share episode-skip preferences.
    public let skipScope: String?
    public let historyContext: PlaybackHistoryContext?
    public let resumePosition: Double?
    /// Subtitle files the source offers beside the video. Not saved: a plugin's addresses last one session.
    public var subtitles: [ExternalSubtitle] = []
    /// Stretches the source marks as opening or ending credits. Not saved either.
    public var skips: [PlaybackSkip] = []
    /// The Bilibili part playing, for its chapters, subtitles and the account's watch progress. Not saved.
    public var bilibiliPart: BilibiliAPI.Part? = nil
    /// The qualities the source offers this episode in (原画, 代理…), when it offers more than one, and `quality` the one
    /// playing: the player's Quality menu (#2371). Not saved.
    public var qualities: [String] = []
    public var quality: String? = nil
    /// A live channel's other addresses, after `url`: a playlist that lists the channel more than once in a group, or
    /// TVBox's `url1#url2`. The player tries the next when one doesn't play (#679). Saved with a favorite.
    public var alternates: [ChannelLine] = []
    /// The playlist's `tvg-id` (or `tvg-name`) for the channel, to find it in a program guide (#802). Saved.
    public var guideID: String? = nil
    /// The live source this channel was loaded from, so favorites can be cleaned when that source is removed (#5655).
    /// Saved with a favorite; older favorites have none and are matched by their address instead.
    public var sourceID: String? = nil
    /// Provider-declared history support for this address, saved with favorites.
    public var catchup: ChannelCatchup? = nil
    /// A finite programme generated from a catchup declaration; never a live-room or automatic next-channel item.
    public var replay: ProgrammeReplay? = nil
    /// The original line used to request another interval of this replay, including after it is restored.
    var replaySource: ChannelLine? = nil
    /// Every address of the channel as a channel of its own, `url` first; just the channel when it has one.
    public var lines: [Channel] {
        [self] + alternates.map {
            var line = Channel(name: name, group: group, url: $0.url, logo: logo, headers: $0.headers)
            line.guideID = guideID
            line.sourceID = sourceID
            line.catchup = $0.catchup
            return line
        }
    }
    /// The channel's name and group as shown, in the app's script (`ContentText`); playlists mostly
    /// name their channels in Simplified. The stored name is what favorites and the guide match on.
    public var displayName: String { ContentText.display(name) }
    public var displayGroup: String { group.isEmpty ? L10n.text("Ungrouped") : ContentText.display(group) }
    public var id: String { group + "|" + name + "|" + url.absoluteString }
    public init(name: String, group: String = "", url: URL, logo: URL? = nil, headers: [String: String] = [:], skipScope: String? = nil,
                historyContext: PlaybackHistoryContext? = nil, resumePosition: Double? = nil, subtitles: [ExternalSubtitle] = [],
                skips: [PlaybackSkip] = [], bilibiliPart: BilibiliAPI.Part? = nil) {
        self.name = name; self.group = group; self.url = url; self.logo = logo; self.headers = headers; self.skipScope = skipScope
        self.historyContext = historyContext; self.resumePosition = resumePosition; self.subtitles = subtitles
        self.skips = skips; self.bilibiliPart = bilibiliPart
    }
    private enum CodingKeys: String, CodingKey { case name, group, url, logo, headers, skipScope, historyContext, resumePosition, alternates, guideID, sourceID, catchup, replay, replaySource }
    /// Favorites saved before channels had lines have none.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        group = try values.decode(String.self, forKey: .group)
        url = try values.decode(URL.self, forKey: .url)
        logo = try values.decodeIfPresent(URL.self, forKey: .logo)
        headers = try values.decode([String: String].self, forKey: .headers)
        skipScope = try values.decodeIfPresent(String.self, forKey: .skipScope)
        historyContext = try values.decodeIfPresent(PlaybackHistoryContext.self, forKey: .historyContext)
        resumePosition = try values.decodeIfPresent(Double.self, forKey: .resumePosition)
        alternates = try values.decodeIfPresent([ChannelLine].self, forKey: .alternates) ?? []
        guideID = try values.decodeIfPresent(String.self, forKey: .guideID)
        sourceID = try values.decodeIfPresent(String.self, forKey: .sourceID)
        catchup = try values.decodeIfPresent(ChannelCatchup.self, forKey: .catchup)
        replay = try values.decodeIfPresent(ProgrammeReplay.self, forKey: .replay)
        replaySource = try values.decodeIfPresent(ChannelLine.self, forKey: .replaySource)
    }
}
