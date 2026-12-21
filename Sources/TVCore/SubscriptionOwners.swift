import Foundation

/// Which of the viewer's subscriptions each source came from, for Global Search (#7895). Several subscriptions often
/// bring sources of the same name, and a search of every source left the viewer guessing whose each one was.
///
/// The same reading as the Sources page (`Store.subscriptionEntry(of:)`): a source is the first switched-on
/// subscription's whose copy has the origin the source was merged from (`SourceProvenance`). The copy's origin is the
/// one a refresh may have moved the address to (#8399), so a redirected subscription still names its sources. A
/// Telegram channel's source reads as built in, so it names the subscription it was added as (#6652). Yingxia's own
/// sources and drives name none.
///
/// Built once for a page from what is already in memory, then each source is one lookup: a search page with hundreds
/// of sources asks it again every time sources answer (#6235, #7868).
public struct SubscriptionOwners: Equatable, Sendable {
    /// A name longer than this is cut, so one long address (an imported file's, a host with a long file name) can't
    /// stretch a source chip across the row.
    public static let maxLength = 32

    private var byOrigin: [URL: String] = [:]
    private var byChannel: [String: String] = [:]
    /// How many switched-on subscriptions name at least one source.
    public private(set) var count = 0

    public init() {}

    public init(entries: [SubscriptionEntry], documents: [String: Subscription]) {
        var named = Set<String>()
        for entry in entries where entry.enabled {
            guard let document = documents[entry.address] else { continue }
            let name = Self.label(entry.title)
            guard !name.isEmpty else { continue }
            // Two addresses that lead to one origin are the first one's, as on the Sources page.
            if byOrigin[document.origin] == nil, document.sites.contains(where: { !$0.isBuiltIn }) {
                byOrigin[document.origin] = name
                named.insert(entry.address)
            }
            for site in document.sites where site.isTelegram && byChannel[site.key] == nil {
                byChannel[site.key] = name
                named.insert(entry.address)
            }
        }
        count = named.count
    }

    /// The subscription `site` came from, as the viewer calls it; nil for a built-in source or one no switched-on
    /// subscription brings.
    public func title(for site: Site) -> String? {
        if site.isTelegram { return byChannel[site.key] }
        guard !site.isBuiltIn, let origin = site.provenance?.origin else { return nil }
        return byOrigin[origin]
    }

    /// Whether naming subscriptions tells sources apart: with one subscription every source is that one's.
    public var distinguishes: Bool { count > 1 }

    /// `title(for:)` where it tells sources apart, else nil.
    public func shown(for site: Site) -> String? { distinguishes ? title(for: site) : nil }

    /// A subscription's title on one line, at most `maxLength` characters.
    static func label(_ title: String) -> String {
        let line = title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard line.count > maxLength else { return line }
        return String(line.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
