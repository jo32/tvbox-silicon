import Foundation

/// Service metadata from a subscription explicitly enabled by the viewer.
/// No subscription address is bundled or fetched automatically.
public enum CloudSources {
    /// Relative service scripts resolve against the subscribed document, never a fixed server.
    public static var address: URL {
        get throws {
            guard let origin = current?.origin else { throw TVError.invalidConfiguration }
            return origin
        }
    }
    /// Newer subscriptions may change shape; an app reads only the versions it knows.
    static let version = 1

    nonisolated(unsafe) private static var document: Subscription?
    nonisolated(unsafe) private static var livePlatforms: [LivePlatform] = []
    nonisolated(unsafe) private static var musicListing: CloudMusic.Listing?
    nonisolated(unsafe) private static var portScripts: [String: URL] = [:]
    /// The built-in sources the active subscription itself lists, by `sourceKey` and `api`, and where it came from.
    /// A site entry in any other subscription can claim `yingxia.builtin`, so the claim alone is never trusted:
    /// only a source this subscription lists, arriving with this subscription as its provenance, is built in.
    nonisolated(unsafe) private static var recommendedOrigin: URL?
    nonisolated(unsafe) private static var recommendedSites: Set<String> = []
    private static let lock = NSLock()

    /// The active service subscription selected from the viewer's enabled subscriptions.
    public static var current: Subscription? {
        get { lock.withLock { document } }
        set {
            let platforms = (newValue?.raw["yingxiaLive"]?.array ?? []).compactMap { $0.object.flatMap(LivePlatform.init(json:)) }
            let listing = CloudMusic.Listing(json: newValue?.raw["yingxiaMusic"])
            let scripts = newValue.map(ports(in:)) ?? [:]
            // Its own sources carry its provenance even when read straight from here, as the merge would stamp them.
            var stamped = newValue
            if var value = stamped {
                let provenance = SourceProvenance(origin: value.origin, spider: value.spiderURL)
                let sites = value.sites.map { site in var site = site; site.provenance = provenance; return site }
                value = Subscription(origin: value.origin, importedAt: value.importedAt, sites: sites, lives: value.lives, raw: value.raw)
                stamped = value
            }
            let recommended = Set((stamped?.sites ?? []).filter(\.claimsBuiltIn).map { $0.sourceKey + "\n" + $0.api })
            lock.withLock {
                document = stamped; livePlatforms = platforms; musicListing = listing; portScripts = scripts
                recommendedOrigin = stamped?.origin; recommendedSites = recommended
            }
        }
    }

    /// Whether `subscription` is the active service subscription, for judging a whole document (whose own
    /// sites carry no provenance) rather than one merged source.
    static func isActive(_ subscription: Subscription) -> Bool {
        lock.withLock { recommendedOrigin == subscription.origin }
    }

    /// Whether `site` is one of the active subscription's own built-in sources: it claims to be, the active
    /// subscription lists a source with its key and api, and it arrived from that subscription (its provenance).
    static func isRecommended(_ site: Site) -> Bool {
        guard site.claimsBuiltIn, let provenance = site.provenance else { return false }
        return lock.withLock {
            provenance.origin == recommendedOrigin && recommendedSites.contains(site.sourceKey + "\n" + site.api)
        }
    }

    /// Its live platforms (`yingxiaLive`).
    static var platforms: [LivePlatform] { lock.withLock { livePlatforms } }
    /// Its music channels (`yingxiaMusic`).
    static var music: CloudMusic.Listing? { lock.withLock { musicListing } }
    /// Its ports of TVBox spiders (`yingxiaPorts`, `LiteSites`).
    static var ports: [String: URL] { lock.withLock { portScripts } }

    /// `yingxiaPorts`: a `csp_` class name without the prefix -> its port's script, resolved against the document.
    static func ports(in document: Subscription) -> [String: URL] {
        (document.raw["yingxiaPorts"]?.object ?? [:]).compactMapValues { value in
            guard let text = value.string, let url = URL(string: text, relativeTo: document.origin)?.absoluteURL,
                  url.scheme == "https" || url.scheme == "http" else { return nil }
            return url
        }
    }

    /// One of Yingxia's own sources from the latest copy.
    public static func site(where matches: (Site) -> Bool) -> Site? { current?.sites.first(where: matches) }

    /// Fetches the subscription; it is only used in a shape this app reads.
    public static func fetch(http: HTTPClient, address: URL) async throws -> Subscription {
        // Explicit diagnostic fetches should see current scripts rather than an HTTP-cached copy.
        let (data, finalURL) = try await http.get(address, headers: ["User-Agent": HTTPClient.subscriptionUserAgent], fresh: true)
        let document = try Subscription.parse(data, origin: finalURL)
        guard accepts(document) else { throw TVError.unsupported(L10n.text("Update the app to use the recommended sources.")) }
        return document
    }

    /// Whether a parsed document is this subscription in a shape this app reads.
    public static func accepts(_ subscription: Subscription) -> Bool {
        (subscription.raw["yingxia"]?.object?["version"]?.int ?? 0) == version
    }
}

extension Subscription {
    /// Adds only drives the viewer configured in Cloud Files. The `builtin.files.` keys are the app's own:
    /// a subscription entry using one is dropped, never kept in place of the drive's real source.
    public func withCloudFiles() -> Subscription {
        let own = sites.filter { !$0.key.hasPrefix(CloudFilesSource.keyPrefix) }
        return Subscription(origin: origin, importedAt: importedAt, sites: own + CloudFilesSource.sites(), lives: lives, raw: raw)
    }
}

/// Accounts a service's sources may act as. The app signs in; the source gets the cookie in its ext.
public enum SourceAccounts {
    public static func cookie(_ account: String?) -> String {
        switch account {
        case "bilibili": BilibiliAccount.load().cookie
        case "douyin": DouyinAccount.load().cookie
        default: account.map { SourceAccount.load($0).cookie } ?? ""
        }
    }
    public static func signedIn(_ account: String?) -> Bool {
        switch account {
        case "bilibili": BilibiliAccount.load().signedIn
        case "douyin": DouyinAccount.load().signedIn
        default: account.map { SourceAccount.load($0).signedIn } ?? false
        }
    }
}

extension Site {
    /// What Yingxia's own subscription says about one of its sources (`yingxia` in the site entry).
    var yingxia: [String: JSONValue] { raw["yingxia"]?.object ?? [:] }
    /// What the entry claims: `yingxia.builtin` in its own subscription. A claim, not a fact — see `isBuiltIn`.
    var claimsBuiltIn: Bool { yingxia["builtin"].map { if case .bool(true) = $0 { true } else { false } } == true }
    /// A source the app provides itself: Yingxia's own (listed by the active service subscription and arriving
    /// from it, `CloudSources.isRecommended`), a drive in Cloud Files, or a Telegram channel. A subscription
    /// entry merely claiming `yingxia.builtin` is an ordinary source: it gets no account cookie in its ext and
    /// DriveAccess still asks before it reads a sign-in. It never falls back to a subscription's JAR.
    public var isBuiltIn: Bool { isCloudFiles || isTelegram || CloudSources.isRecommended(self) }
    public var isBilibili: Bool { key == Bilibili.siteKey }
    /// The service account whose sign-in the source uses ("bilibili"), if any. Only a built-in source's
    /// account is honoured, so a claiming entry cannot name an account and receive its cookie.
    public var account: String? { CloudSources.isRecommended(self) ? yingxia["account"]?.string : nil }
    /// An SF Symbol for the source's icon, if its entry names one.
    public var symbol: String? { yingxia["symbol"]?.string }

    /// Yingxia's own sources run on the in-process runtime on every platform, even the Mac's.
    var runsInProcess: Bool { isBuiltIn && !isCloudFiles && runtime == .javascript }

    /// A built-in source's ext: its entry's own (an object) plus the app's language, the account's cookie, and the
    /// pictures the app plays beyond what AVPlayer decodes (`decodes`): ByteVC2, which the repackager converts (#957).
    /// Hongguo offers an episode it has only in ByteVC2 to an app that lists it, and tells older ones it can't play.
    var builtInExtension: JSONValue {
        if isCloudFiles { return .object([:]) }
        var fields = raw["ext"]?.object ?? [:]
        fields["lang"] = .string(L10n.resolvedLanguage())
        fields["decodes"] = .array([.string("bvc2")])
        if account != nil { fields["cookie"] = .string(SourceAccounts.cookie(account)) }
        return .object(fields)
    }

    /// The entry's name in `language`, when the entry gives names (`yingxia.names`).
    static func localizedName(_ entry: [String: JSONValue], language: String = L10n.resolvedLanguage()) -> String? {
        entry["yingxia"]?.object?["names"]?.object?[language]?.string ?? entry["names"]?.object?[language]?.string
    }
}
