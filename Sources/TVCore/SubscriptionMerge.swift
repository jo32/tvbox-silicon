import Foundation

/// Where a merged source came from. Its relative addresses, `ext` and default spider resolve
/// against its own subscription, never against the first one in the list.
public struct SourceProvenance: Codable, Hashable, Sendable {
    public let origin: URL
    public let spider: URL?
    public init(origin: URL, spider: URL?) { self.origin = origin; self.spider = spider }
}

extension Site {
    /// The key the subscription gave this source. `key` differs only when a merge renamed a clash;
    /// plugins, history and per-source settings keep using this one.
    public var sourceKey: String { raw["key"]?.string ?? key }
    /// The address this source resolves against: its own subscription's, else `fallback`.
    public func origin(or fallback: URL) -> URL { provenance?.origin ?? fallback }
    /// The spider archive a JAR source without its own `jar` runs from.
    public func spider(or fallback: URL?) -> URL? { provenance.map(\.spider) ?? fallback }

    /// Two entries are one source when they run the same way once their addresses are resolved.
    /// An archive whose MD5 the subscription declares is known by it: mirrors of one subscription
    /// host the same spider at different addresses.
    func fingerprint(origin: URL, spider: URL?, spiderChecksum: String?) -> String {
        let api = runtime == .jar ? self.api : ((try? WebAddress.resolve(self.api, relativeTo: origin).absoluteString) ?? self.api)
        let archive: String
        if runtime != .jar {
            archive = ""
        } else if let jar = raw["jar"]?.string, !jar.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            archive = Self.declaredChecksum(jar) ?? (try? pluginURL(origin: origin, fallback: spider))?.absoluteString ?? ""
        } else {
            archive = spiderChecksum ?? spider?.absoluteString ?? ""
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let ext = (try? pluginExtension(origin: origin)).flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        return [String(type), api, archive, ext].joined(separator: "\n")
    }

    /// The MD5 an archive address declares after `;md5;`, when it is a well-formed one.
    static func declaredChecksum(_ address: String) -> String? {
        let fields = address.components(separatedBy: ";md5;")
        guard fields.count > 1 else { return nil }
        let checksum = fields[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return checksum.count == 32 && checksum.allSatisfy(\.isHexDigit) ? "md5:" + checksum : nil
    }
}

extension Subscription {
    /// The source a watched title came from. History keeps the subscription address of the device
    /// that played it (#2064): another device can reach the same subscription at another address,
    /// and a refresh can redirect this one (#8399). The exact address and key win; otherwise the
    /// one source with that key and name, so Continue Playing still opens the saved episode
    /// instead of searching the title again (#9821). The key alone isn't enough: unrelated
    /// subscriptions reuse keys, and the video's ID would then be asked of the wrong source.
    public func site(forHistory context: PlaybackHistoryContext) -> Site? {
        if let exact = sites.first(where: { $0.origin(or: origin) == context.origin && $0.sourceKey == context.sourceKey }) {
            return exact
        }
        let same = sites.filter { $0.sourceKey == context.sourceKey && ($0.name == context.sourceName || $0.ownName == context.sourceName) }
        return same.count == 1 ? same[0] : nil
    }

    /// How many sources have each key and name (`historySource`), for asking `site(forHistory:)`'s question of a whole
    /// history without going through every source for each line.
    public var sourcesByKeyAndName: [String: Int] {
        var counts: [String: Int] = [:]
        for site in sites {
            for name in Set([site.name, site.ownName ?? site.name]) { counts[Self.historySource(key: site.sourceKey, name: name), default: 0] += 1 }
        }
        return counts
    }
    public static func historySource(key: String, name: String) -> String { key + "\n" + name }

    /// This subscription with its sources and/or live playlists held out of the merge
    /// (#5790), origin and raw kept so provenance and spider resolution are unchanged.
    public func filtered(sites: Bool, live: Bool) -> Subscription {
        if sites && live { return self }
        return Subscription(origin: origin, importedAt: importedAt,
                            sites: sites ? self.sites : [], lives: live ? lives : [], raw: raw)
    }

    /// Several subscriptions shown as one, in the order given.
    ///
    /// Each source keeps its own subscription (`provenance`), so it resolves and runs as it did
    /// alone. A source an earlier subscription already offers, the same once resolved, appears
    /// once; repeats inside one subscription stay, as they always have. Unrelated sources often
    /// share a key across subscriptions, so a later one gets its subscription's tag on the key and
    /// keeps the original as `sourceKey`. Live playlists and parse services are joined without repeats.
    public static func merge(_ parts: [Subscription]) -> Subscription? {
        guard let first = parts.first else { return nil }
        var sites: [Site] = [], keys = Set<String>(), offered = Set<String>()
        var lives: [LiveSource] = [], liveURLs = Set<URL>()
        var parses: [JSONValue] = [], parseURLs = Set<String>()
        var hosts: [JSONValue] = [], hostEntries = Set<String>()
        var doh: [JSONValue]?
        for part in parts {
            let provenance = SourceProvenance(origin: part.origin, spider: part.spiderURL)
            var own = Set<String>()
            for var site in part.sites {
                let fingerprint = site.fingerprint(origin: part.origin, spider: part.spiderURL, spiderChecksum: part.spiderChecksum)
                guard !offered.contains(fingerprint) else { continue }
                own.insert(fingerprint)
                if !keys.insert(site.key).inserted {
                    let renamed = site.key + "@" + part.tag
                    guard keys.insert(renamed).inserted else { continue }
                    site = Site(key: renamed, name: site.name, type: site.type, api: site.api, raw: site.raw, detectedRuntime: site.detectedRuntime)
                }
                site.provenance = provenance
                sites.append(site)
            }
            offered.formUnion(own)
            for live in part.lives where liveURLs.insert(live.url).inserted { lives.append(live) }
            for parse in part.raw["parses"]?.array ?? [] {
                guard let url = parse.object?["url"]?.string, parseURLs.insert(url).inserted else { continue }
                parses.append(parse)
            }
            for host in part.raw["hosts"]?.array ?? [] {
                guard let text = host.string, hostEntries.insert(text).inserted else { continue }
                hosts.append(host)
            }
            if doh == nil, let providers = part.raw["doh"]?.array, !providers.isEmpty { doh = providers }
        }
        var raw = first.raw
        if !parses.isEmpty { raw["parses"] = .array(parses) }
        if !hosts.isEmpty { raw["hosts"] = .array(hosts) }
        if raw["doh"] == nil, let doh { raw["doh"] = .array(doh) }
        return Subscription(origin: first.origin, importedAt: parts.map(\.importedAt).max() ?? first.importedAt,
                            sites: sites, lives: lives, raw: raw)
    }

    /// The MD5 the subscription declares for its spider archive.
    var spiderChecksum: String? { raw["spider"]?.string.flatMap(Site.declaredChecksum) }

    /// A short, stable tag for this subscription's address.
    var tag: String { String(PluginChecksum.sha256(Data(origin.absoluteString.utf8)).prefix(6)) }

    /// The subscriptions a directory (多仓) lists: `urls` as [{name, url}], or `storeHouse` as
    /// [{sourceName, sourceUrl}]. Nil when the document is not a directory.
    public static func directory(_ data: Data, origin: URL, addedAt: Date = Date()) -> [SubscriptionEntry]? {
        guard let raw = try? SubscriptionDocument.decode(data), raw["sites"] == nil, raw["lives"] == nil else { return nil }
        var seen = Set<String>()
        let entries = ((raw["urls"]?.array ?? []) + (raw["storeHouse"]?.array ?? [])).compactMap { item -> SubscriptionEntry? in
            guard let fields = item.object, let text = (fields["url"] ?? fields["sourceUrl"])?.string,
                  let url = try? WebAddress.resolve(text, relativeTo: origin),
                  seen.insert(SubscriptionAddress.canonicalKey(url)).inserted else { return nil }
            return SubscriptionEntry.newlyAdded(address: url.absoluteString,
                                                name: (fields["name"] ?? fields["sourceName"])?.string ?? "",
                                                enabled: false, at: addedAt)
        }
        return entries.isEmpty ? nil : entries
    }
}

/// When two subscription addresses are the same subscription. Importing an address that is already
/// kept updates that entry in place instead of adding a second copy, so the comparison has to see
/// through the spellings one address arrives in: scheme and host case, a default port written out,
/// a trailing slash, `.`/`..` segments, percent-escapes of unreserved characters, and a fragment
/// (never sent to the server). The query stays as written — it can name a different list — and so
/// does a `|User-Agent=…` header suffix, which changes what the address answers.
public enum SubscriptionAddress {
    public static func canonicalKey(_ address: String) -> String {
        URL(string: address).map(canonicalKey) ?? address
    }
    public static func canonicalKey(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty else { return url.absoluteString }
        parts.scheme = scheme
        // A trailing dot names the same host (`example.com.` is `example.com`).
        var name = host.lowercased()
        while name.hasSuffix(".") { name.removeLast() }
        parts.host = name
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        if let user = parts.percentEncodedUser { parts.percentEncodedUser = normalizedEscapes(user) }
        if let password = parts.percentEncodedPassword { parts.percentEncodedPassword = normalizedEscapes(password) }
        parts.fragment = nil
        // `percentEncodedPath` keeps the escapes the address arrived with; normalise those, then
        // resolve dot segments and drop empty ones (a trailing slash, a doubled slash).
        var segments: [String] = []
        for segment in normalizedEscapes(parts.percentEncodedPath).split(separator: "/", omittingEmptySubsequences: true) {
            switch segment {
            case ".": continue
            case "..": if !segments.isEmpty { segments.removeLast() }
            default: segments.append(String(segment))
            }
        }
        parts.percentEncodedPath = segments.isEmpty ? "" : "/" + segments.joined(separator: "/")
        if let query = parts.percentEncodedQuery {
            parts.percentEncodedQuery = query.isEmpty ? nil : normalizedEscapes(query)
        }
        return parts.string ?? url.absoluteString
    }
    /// `%7e` and `~` are one character; the escapes that stay are written in upper case.
    private static func normalizedEscapes(_ text: String) -> String {
        var out = "", index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            if text[index] == "%", let hi = text[next...].first, hi.isHexDigit,
               let lo = text[text.index(after: next)...].first, lo.isHexDigit,
               let byte = UInt8(String([hi, lo]), radix: 16) {
                let scalar = UnicodeScalar(byte)
                if CharacterSet.alphanumerics.contains(scalar) || "-._~".contains(Character(scalar)) {
                    out.append(Character(scalar))
                } else {
                    out += "%" + String([hi, lo]).uppercased()
                }
                index = text.index(next, offsetBy: 2)
            } else {
                out.append(text[index]); index = next
            }
        }
        return out
    }
}

/// A subscription the viewer added. Any number can be on; the app shows them merged, in list order.
public struct SubscriptionEntry: Codable, Hashable, Identifiable, Sendable {
    public var address: String
    public var name: String
    public var enabled: Bool
    /// When this entry was first added to the subscription list. Nil for entries saved before this field existed.
    public var addedAt: Date?
    /// The user's own note on this subscription, shown beside its name so several
    /// subscriptions can be told apart. Empty when unset.
    public var note: String
    /// Whether this subscription's sources / live playlists join the merge (#5790): one
    /// subscription can lend only its live playlists, or only its sources. Both on unless
    /// switched off; entries saved before these existed decode as on.
    public var sitesEnabled: Bool = true
    public var liveEnabled: Bool = true
    public var id: String { address }
    /// Whether `address` names this subscription, however it is spelled (`SubscriptionAddress`).
    public func isSameSubscription(as address: String) -> Bool {
        SubscriptionAddress.canonicalKey(self.address) == SubscriptionAddress.canonicalKey(address)
    }
    public init(address: String, name: String = "", enabled: Bool = true, note: String = "",
                sitesEnabled: Bool = true, liveEnabled: Bool = true, addedAt: Date? = nil) {
        self.address = address; self.name = name; self.enabled = enabled; self.addedAt = addedAt; self.note = note
        self.sitesEnabled = sitesEnabled; self.liveEnabled = liveEnabled
    }
    /// A subscription list entry created now, distinct from entries decoded from older saves with no known add date.
    public static func newlyAdded(address: String, name: String = "", enabled: Bool = true,
                                  at date: Date = Date()) -> SubscriptionEntry {
        SubscriptionEntry(address: address, name: name, enabled: enabled, addedAt: date)
    }
    private enum CodingKeys: String, CodingKey { case address, name, enabled, addedAt, note, sitesEnabled, liveEnabled }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        address = try values.decode(String.self, forKey: .address)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        addedAt = try values.decodeIfPresent(Date.self, forKey: .addedAt)
        // Entries saved before notes existed have no key; they must still load.
        note = try values.decodeIfPresent(String.self, forKey: .note) ?? ""
        sitesEnabled = try values.decodeIfPresent(Bool.self, forKey: .sitesEnabled) ?? true
        liveEnabled = try values.decodeIfPresent(Bool.self, forKey: .liveEnabled) ?? true
    }
    /// Its name, else where it lives and its file: many subscriptions share a host such as
    /// raw.githubusercontent.com, so a GitHub address reads as its repository. A Telegram channel reads as its @handle.
    public var title: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.isEmpty else { return name }
        guard let url = URL(string: address), let host = url.host() else { return address }
        if ImportedFiles.isImported(address) { return url.lastPathComponent }
        // A public Telegram channel by its handle, not as "t.me" with the channel under it (#4559).
        if let channel = TelegramSource.channel(url) { return "@" + channel }
        let parts = url.pathComponents.filter { $0 != "/" }
        let place = host == "raw.githubusercontent.com" && parts.count > 2 ? parts[0] + "/" + parts[1]
            : host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return parts.last.map { place + " · " + $0 } ?? place
    }
    /// A refresh can redirect the same address to a new origin (#8399). Return the origin whose saved
    /// state should follow this copy, unless another subscription still uses it.
    public func replaceCopy(with value: Subscription, in documents: inout [String: Subscription], previousOrigin: URL? = nil) -> URL? {
        let old = previousOrigin ?? documents[address]?.origin
        documents[address] = value
        guard let old, old.absoluteString != value.origin.absoluteString,
              !documents.values.contains(where: { $0.origin.absoluteString == old.absoluteString }) else { return nil }
        return old
    }

    /// The file name its last good copy is kept under.
    public var cacheName: String { PluginChecksum.sha256(Data(address.utf8)) + ".json" }
}

/// What an added address holds: one subscription, a directory that lists several, or AList servers
/// (the server itself, or a TVBox AList configuration that lists them) for Cloud Files.
public enum SubscriptionImport: Sendable {
    case subscription(Subscription)
    case directory([SubscriptionEntry])
    case alist([AListServer])
    /// A Venera comic source list (`index.json` of venera-configs or a copy), with how many sources it lists:
    /// it feeds the Manga section, not Watch Now.
    case comicSources(Int)
    /// A Legado book source list (one JSON array of `bookSourceUrl` sources), with the data downloaded:
    /// it feeds the Novels section.
    case novelSources(Int, Data)
    /// A page of Legado book source lists, or a Legado subscription source (订阅源) that opens one: the lists it links
    /// to, for the viewer to choose from in Book Sources.
    case novelIndex([NovelSourceOffer])
    /// An LX Music custom source (洛雪音源), the script's text: people add these here too (#1177). It goes to Music's
    /// LX Music Sources, not Watch Now. Only content that is no subscription reads as one.
    case lxMusicSource(String)
    /// An RSS/Atom feed (#6035), the address it was fetched from and the document read there: it
    /// feeds the RSS section. Recognised by its content, never by a `.xml`/`.rss` suffix — a feed
    /// directory's feeds live at extensionless addresses (`plink.anyfeeder.com/thepaper`).
    case feed(URL, FeedDocument)
    /// An OPML list of feeds (#6035): every feed it names, for the RSS section to add at once.
    case feedList([FeedOutline])
    /// An M3U whose every entry is marked `radio="true"`: it goes to Music › Radio, not Live.
    case radioPlaylist([RadioStation])
}

extension Subscription {
    /// The request headers written after an added address, as TVBox writes them after a channel's:
    /// `https://…/iptv.m3u?…|User-Agent=qqlive`. Some playlists answer, and their channels play, only for one user agent,
    /// and a bare playlist has no `ua` field to name it. The address keeps them (its `|` encoded as `%7C`), so a refresh
    /// sends them again. Only header names count: a `|` in the address's own query stays part of it.
    static func headerSuffix(_ url: URL) -> (url: URL, headers: [String: String]) {
        let text = url.absoluteString
        guard let bar = text.range(of: "%7C", options: [.caseInsensitive, .backwards]),
              let base = URL(string: String(text[..<bar.lowerBound])) else { return (url, [:]) }
        var headers: [String: String] = [:]
        for pair in text[bar.upperBound...].split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { $0.removingPercentEncoding ?? String($0) }
            guard kv.count == 2, let name = headerNames[kv[0].lowercased()] else { return (url, [:]) }
            headers[name] = kv[1]
        }
        return headers.isEmpty ? (url, [:]) : (base, headers)
    }
    private static let headerNames = ["user-agent": "User-Agent", "ua": "User-Agent", "referer": "Referer", "referrer": "Referer",
                                      "origin": "Origin", "cookie": "Cookie"]
}

extension HTTPClient {
    /// `fresh`: the viewer added the address by hand, so it reads what the address holds now, and a lone spider's script
    /// becomes the one its source runs. Adding a script again is how people get its new version (#1431).
    /// `radio`: false for a subscription already kept, so a live list added before radio playlists stays in Live.
    public func subscriptionImport(_ address: URL, fresh: Bool = false, staging: ImportScript? = nil,
                                   radio: Bool = true) async throws -> SubscriptionImport {
        let (url, headers) = Subscription.headerSuffix(address)
        // A public Telegram channel's address is a subscription of its own; its page is not fetched as one.
        if let channel = TelegramSource.channel(url) { return .subscription(TelegramSource.subscription(channel, origin: url)) }
        // Any other Telegram address (an invite link, a private channel, a user) has no public
        // preview, so refuse it plainly instead of fetching its landing page and failing obscurely.
        if TelegramSource.isTelegramHost(url) {
            throw TVError.unsupported(L10n.text("Only public Telegram channels can be added. Invite links and private channels have no public preview."))
        }
        let (data, finalURL) = try await get(url, headers: ["User-Agent": Self.subscriptionUserAgent].merging(headers) { $1 },
                                             fresh: fresh, limit: Self.subscriptionLimit)
        if let bundle = CatPawOpen.bundle(data, at: finalURL) { return .subscription(try await CatPawOpen.subscription(bundle: bundle, origin: finalURL, http: self)) }
        // A script marked as a feed: it answers with articles, for the RSS section (`FeedScript`).
        if let feed = try await FeedScript.read(data, origin: finalURL, http: self) { return .feed(finalURL, feed) }
        if let count = MangaSources.listedCount(data) { return .comicSources(count) }
        if let sources = NovelSource.list(from: data) { return .novelSources(sources.count, data) }
        if let pages = NovelSourceIndex.pages(from: data) { return .novelIndex(try await NovelSourceIndex.offers(pages: pages, http: self)) }
        if let servers = AListServer.list(from: data) { return .alist(servers) }
        if let entries = Subscription.directory(data, origin: finalURL) { return .directory(entries) }
        // Before the subscription parse, which reads any M3U as a live playlist.
        if radio, let stations = RadioStation.marked(in: data, origin: finalURL, headers: headers) { return .radioPlaylist(stations) }
        // RSS/Atom and OPML are XML, so they are sniffed after every JSON kind above and confirmed
        // by parsing, before the page scan and the subscription parse: a feed's article HTML must
        // not read as a page of book source lists, and its commas and addresses must not read as a
        // TXT live playlist.
        if let feed = Self.feedImport(data, origin: finalURL) { return feed }
        let offers = NovelSourceIndex.offers(inPage: data, origin: finalURL)
        if !offers.isEmpty { return .novelIndex(offers) }
        do {
            let subscription = try await Subscription.parse(data, origin: finalURL, headers: headers).sniffingScripts(http: self)
            if fresh, subscription.isSingleSpider {
                if let staging { await staging.stage(data, for: finalURL) }
                else { await PluginDownloads.shared.store(data, for: finalURL) }
            }
            return .subscription(subscription)
        }
        catch {
            // An LX Music source isn't a subscription, but people add one here to play music (#1177).
            if let script = LXSourceLibrary.script(in: data) { return .lxMusicSource(script) }
            // An AList server answers its address with its web page.
            if let server = await AList.probe(url, session: session) { return .alist([server]) }
            throw error
        }
    }

    /// The feed or OPML list `data` holds, or nil when it holds neither. The root element decides
    /// whether parsing is even attempted — a playlist, a script or a web page never reaches the XML
    /// parser — and the parse itself confirms it, so other XML (an XMLTV guide, say) is no feed.
    static func feedImport(_ data: Data, origin: URL) -> SubscriptionImport? {
        switch rootElement(data)?.lowercased() {
        case "rss", "feed", "rdf:rdf":
            return (try? FeedParser.parse(data, baseURL: origin)).map { .feed(origin, $0) }
        case "opml":
            guard let outlines = OPMLParser.outlines(data), !outlines.isEmpty else { return nil }
            return .feedList(outlines)
        default:
            return nil
        }
    }

    /// The document's root element name, skipping the byte-order mark, whitespace, processing
    /// instructions, comments and the doctype. Nil when the opening isn't markup of that shape;
    /// only the first 64 KB are looked at, which any feed's prolog fits in.
    private static func rootElement(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(65_536))
        var index = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        func starts(_ text: String) -> Bool {
            let needle = [UInt8](text.utf8)
            return bytes[index...].starts(with: needle)
        }
        func skipPast(_ text: String) -> Bool {
            let needle = [UInt8](text.utf8)
            var at = index
            while at + needle.count <= bytes.count {
                if bytes[at...].starts(with: needle) { index = at + needle.count; return true }
                at += 1
            }
            return false
        }
        while index < bytes.count {
            while index < bytes.count, bytes[index] == 0x20 || bytes[index] == 0x09
                    || bytes[index] == 0x0A || bytes[index] == 0x0D { index += 1 }
            if starts("<?") { guard skipPast("?>") else { return nil } }
            else if starts("<!--") { guard skipPast("-->") else { return nil } }
            else if starts("<!") { guard skipPast(">") else { return nil } }
            else { break }
        }
        guard index < bytes.count, bytes[index] == UInt8(ascii: "<") else { return nil }
        index += 1
        let start = index
        while index < bytes.count {
            let byte = bytes[index]
            let name = byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")
                || byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z")
                || byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
                || byte == UInt8(ascii: ":") || byte == UInt8(ascii: "-")
                || byte == UInt8(ascii: "_") || byte == UInt8(ascii: ".")
            guard name else { break }
            index += 1
        }
        guard index > start else { return nil }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }
}
