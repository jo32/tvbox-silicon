import Foundation

// The host of a Watch Together room lends it the subscription the title plays from, for friends who don't have it
// (Services/watch-room `Shared`). A guest's app keeps it in memory for that room alone: it is never one of the viewer's
// subscriptions, so nothing lists, saves, backs up or syncs it.

public struct WatchShared: Codable, Hashable, Sendable {
    public static func permits(line: String) -> Bool { PreferredCloudLine.provider(of: line) == nil }

    /// Construct a fresh, minimal public catalog descriptor. Never serialize a subscription,
    /// a plugin's extension, a drive link, request headers, a source key or an episode URL.
    public static func catalog(_ site: Site, video: String) -> WatchShared? {
        guard site.native, !site.isBuiltIn, !site.isCatPawOpen else { return nil }
        let descriptor = WatchShared(address: site.api, site: "cms-\(site.type)", video: video)
        return descriptor?.catalogType == nil ? nil : descriptor
    }

    private var catalogType: Int? {
        guard list == nil, let video, video.wholeMatch(of: /[0-9]{1,18}/) != nil,
              let url = Self.url(address), url.scheme == "https", url.port == nil,
              address.wholeMatch(of: #/https://[a-zA-Z0-9.-]+/(?:index[.]php/)?api[.]php/provide/vod/?/#) != nil else { return nil }
        switch site {
        case "cms-1": return 1
        case "cms-4": return 4
        default: return nil
        }
    }

    public func catalogClient(http: HTTPClient) -> CatalogClient? {
        guard let type = catalogType, let origin = Self.url(address), let site else { return nil }
        LentSubscriptions.shared.add(origin)
        return CatalogClient(site: Site(key: site, name: origin.host() ?? site, type: type, api: address, raw: [:]),
                             origin: origin, http: http)
    }

    /// Public catalog endpoint or public Bilibili page.
    public var address: String
    /// The source's key and the title's ID there.
    public var site: String?
    public var video: String?
    /// For live TV: the playlist's address.
    public var list: String?
    /// Whose it is; the room says so.
    public var by: String?

    /// Nil when the subscription can't be lent: a file on the device, an address at home, or one with a sign-in in it.
    public init?(address: String, site: String? = nil, video: String? = nil, list: String? = nil) {
        for key in [site, video].compactMap({ $0 }) {
            guard key.wholeMatch(of: /[a-zA-Z0-9_.-]+/) != nil else { return nil }
        }
        guard Self.url(address) != nil, address.count <= 1500, (site?.count ?? 0) <= 200, (video?.count ?? 0) <= 800 else { return nil }
        if let list { guard Self.url(list) != nil, list.count <= 1500 else { return nil } }
        self.address = address; self.site = site; self.video = video; self.list = list
    }

    /// A title on Bilibili: its ID there is everyone's, so a friend's app opens it from their own Bilibili source, with their
    /// own account. `lender`: the host's subscription, for a friend without that source; without one only the ID is told.
    public init?(bilibili video: String, lender: String?) {
        guard let page = Self.bilibiliPage(video) else { return nil }
        if let lender, let lent = WatchShared(address: lender, site: Bilibili.siteKey, video: video) { self = lent; return }
        self.init(address: page, site: Bilibili.siteKey, video: video)
    }
    /// The title's ID on Bilibili, when that is where it is.
    public var bilibili: String? { site == Bilibili.siteKey ? video.flatMap { Self.bilibiliPage($0) == nil ? nil : $0 } : nil }
    /// Whether it lends a subscription, not only says where the title is.
    public var lends: Bool { bilibili.map { address != Self.bilibiliPage($0) } ?? true }
    /// The page of a video (`BV…`) or of a film or show (`season_…`), as the source names them.
    static func bilibiliPage(_ video: String) -> String? {
        if video.wholeMatch(of: /BV[0-9A-Za-z]{8,12}/) != nil { return "https://www.bilibili.com/video/" + video }
        if let season = video.wholeMatch(of: /season_(\d{1,12})/) { return "https://www.bilibili.com/bangumi/play/ss" + season.1 }
        return nil
    }

    public func isSame(as other: WatchShared?) -> Bool {
        guard let other else { return false }
        return address == other.address && site == other.site && video == other.video && list == other.list
    }

    /// The address when a friend's device may open it. Asked again there: a room's word is not enough to send
    /// someone's device to an address in their own home.
    public static func url(_ address: String) -> URL? {
        guard let url = try? WebAddress.resolve(address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil, let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        guard let plain = address.removingPercentEncoding, !plain.contains(where: { "?#|".contains($0) }) else { return nil }
        #if DEBUG
        // The simulators' own server.
        if host == "127.0.0.1", UserDefaults.standard.string(forKey: "qaWatchRooms") != nil { return url }
        #endif
        return isPublic(host) ? url : nil
    }

    static func isPublic(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if host.contains(":") {
            guard let address = IPv6(host) else { return false }
            return address.isPublic
        }
        guard host.contains("."), ![".local", ".lan", ".home", ".internal", ".localhost", ".invalid", ".arpa"].contains(where: host.hasSuffix) else { return false }
        // 127.1, 0x7f.1 and 2130706433 are addresses too, to the system.
        var four = in_addr()
        guard inet_aton(host, &four) != 0 else { return true }
        return isPublic(UInt32(bigEndian: four.s_addr))
    }
    private static func isPublic(_ four: UInt32) -> Bool {
        let blocks: [(UInt32, UInt32)] = [(0x0000_0000, 8), (0x0A00_0000, 8), (0x6440_0000, 10), (0x7F00_0000, 8), (0xA9FE_0000, 16), (0xAC10_0000, 12), (0xC0A8_0000, 16), (0xE000_0000, 3)]
        return !blocks.contains { base, bits in four >> (32 - bits) == base >> (32 - bits) }
    }
    private struct IPv6 {
        let bytes: [UInt8]
        init?(_ text: String) {
            var address = in6_addr()
            guard inet_pton(AF_INET6, text, &address) == 1 else { return nil }
            bytes = withUnsafeBytes(of: &address) { Array($0) }
        }
        var isPublic: Bool {
            // Global addresses are 2000::/3; an IPv4 one written as IPv6 is not among them.
            bytes[0] & 0xE0 == 0x20
        }
    }
}

/// The subscriptions friends lent this app since it was opened, by the address their sources resolve against. A source of
/// one gets none of the viewer's sign-ins, variables or cookies (`DriveAccess`, the plugin hosts), and what plays from it is
/// remembered nowhere (`Incognito`), since it couldn't be opened again. They stay here after the room: a request or a
/// player may still be finishing.
public final class LentSubscriptions: @unchecked Sendable {
    public static let shared = LentSubscriptions()
    private let lock = NSLock()
    private var origins: Set<String> = []
    public init() {}

    public func add(_ origin: URL) { lock.withLock { _ = origins.insert(origin.absoluteString) } }
    /// The viewer has these as their own now.
    public func own(_ mine: [URL]) { lock.withLock { origins.subtract(mine.map(\.absoluteString)) } }
    public func contains(_ origin: URL?) -> Bool {
        guard let origin else { return false }
        return lock.withLock { !origins.isEmpty && origins.contains(origin.absoluteString) }
    }
    var isEmpty: Bool { lock.withLock { origins.isEmpty } }
}
