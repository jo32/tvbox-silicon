import Foundation

/// The order music sources are asked in, as the listener arranged it (owner 12-16: Audio Source › Change Order… and
/// Music Settings › Search Order). Kept per source (provider), not per catalog: a subscription channel, the LX Music
/// sources as one block (their own order is `LXSourceLibrary`'s), the sources marked music. Nothing saved means the
/// recommended order, exactly as before.
public enum MusicSearchOrder {
    /// No dot in the key: dotted keys don't redraw on iOS 17 (`StoredSetting`).
    static let key = "musicSearchOrder"

    public static func saved(_ defaults: UserDefaults = .standard) -> [MusicProviderID] {
        (defaults.stringArray(forKey: key) ?? []).map(MusicProviderID.init(rawValue:))
    }
    public static func isCustom(_ defaults: UserDefaults = .standard) -> Bool { !saved(defaults).isEmpty }
    public static func save(_ providers: [MusicProviderID], defaults: UserDefaults = .standard) {
        defaults.set(providers.map(\.rawValue), forKey: key)
    }
    /// Back to the recommended order. The LX Music sources keep their own order.
    public static func reset(_ defaults: UserDefaults = .standard) { defaults.removeObject(forKey: key) }

    /// Each source once, where it first comes in `routes`.
    public static func providers(in routes: MusicRoutes) -> [MusicProviderID] {
        var seen: [MusicProviderID] = []
        for route in routes.order where !seen.contains(route.provider) { seen.append(route.provider) }
        return seen
    }

    /// The listener's order over the sources there are now. A source the listener never placed (a channel a
    /// subscription update added) keeps its recommended place: right after the source it follows there.
    public static func merged(_ user: [MusicProviderID], recommended: [MusicProviderID]) -> [MusicProviderID] {
        var result: [MusicProviderID] = []
        for provider in user where recommended.contains(provider) && !result.contains(provider) { result.append(provider) }
        for (index, provider) in recommended.enumerated() where !result.contains(provider) {
            if let before = recommended[..<index].last(where: result.contains), let at = result.firstIndex(of: before) {
                result.insert(provider, at: at + 1)
            } else {
                result.insert(provider, at: 0)
            }
        }
        return result
    }

    /// A row of the Search Order page: a source, or one of the LX Music sources (which stay together, as one source).
    public enum Item: Hashable, Identifiable, Sendable {
        case provider(MusicProviderID)
        case lx(String)
        public var id: String {
            switch self {
            case .provider(let provider): "p:" + provider.rawValue
            case .lx(let id): "lx:" + id
            }
        }
        public var provider: MusicProviderID {
            switch self {
            case .provider(let provider): provider
            case .lx: .lx
            }
        }
    }

    /// The rows for `providers`: the LX block opened into its sources, in their order (left out when there are none).
    public static func items(providers: [MusicProviderID], lx: [String]) -> [Item] {
        providers.flatMap { provider -> [Item] in provider == .lx ? lx.map(Item.lx) : [.provider(provider)] }
    }

    /// The order after the rows at `offsets` move to `destination` (as `List.onMove` gives them): the sources by where
    /// each first comes, and the LX Music sources' own order. An LX source moved above every other one takes the block
    /// with it; a channel dropped among the LX sources lands beside the block.
    public static func moved(_ items: [Item], from offsets: IndexSet, to destination: Int) -> (providers: [MusicProviderID], lx: [String]) {
        var list = items
        let moving = offsets.filter(list.indices.contains).map { list[$0] }
        for index in offsets.sorted(by: >) where list.indices.contains(index) { list.remove(at: index) }
        let at = min(list.count, max(0, destination - offsets.filter { $0 < destination }.count))
        list.insert(contentsOf: moving, at: at)
        var providers: [MusicProviderID] = []
        for item in list where !providers.contains(item.provider) { providers.append(item.provider) }
        let lx = list.compactMap { item -> String? in if case .lx(let id) = item { id } else { nil } }
        return (providers, lx)
    }

    /// The whole order after some of its sources were reordered among themselves (the Recommended Channels page shows
    /// only the channels): they take the places they held between the others, in their new order.
    public static func reordered(_ all: [MusicProviderID], subset: [MusicProviderID]) -> [MusicProviderID] {
        let members = Set(subset)
        var next = subset.filter(all.contains).makeIterator()
        return all.map { members.contains($0) ? (next.next() ?? $0) : $0 }
    }
}

extension MusicRoutes {
    /// The routes in the listener's order of sources: a stable sort by source, so each source's catalogs keep their
    /// recommended order. The first choices that run side by side are the routes of as many sources, from the top, as
    /// the recommended first choices had.
    public func arranged(_ user: [MusicProviderID]) -> MusicRoutes {
        guard !user.isEmpty else { return self }
        let order = MusicSearchOrder.merged(user, recommended: MusicSearchOrder.providers(in: self))
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let sorted = self.order.enumerated()
            .sorted { (rank[$0.element.provider] ?? .max, $0.offset) < (rank[$1.element.provider] ?? .max, $1.offset) }
            .map(\.element)
        let leading = Set(order.prefix(Set(self.order.prefix(primaries).map(\.provider)).count))
        return MusicRoutes(order: sorted, primaries: sorted.prefix { leading.contains($0.provider) }.count)
    }
}

extension LXSourceLibrary {
    /// Puts the sources in `ids`' order (Search Order); any not in it stay after, in their order.
    public func arrange(_ ids: [String]) {
        update { list in
            let rank = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            list = list.enumerated().sorted { (rank[$0.element.id] ?? .max, $0.offset) < (rank[$1.element.id] ?? .max, $1.offset) }.map(\.element)
        }
    }
}
