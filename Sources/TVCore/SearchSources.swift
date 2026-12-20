import Foundation
import Observation

/// Which sources a search asks (#1552), apart from hiding them: a hidden source leaves browsing too, one left out here
/// only leaves search. Two rules, and they differ for the sources a subscription adds later:
/// - `.except`: every source but the listed ones (a blacklist). A new source is searched.
/// - `.only`: just the listed ones (a whitelist). A new source waits until it is ticked.
/// Keys are subscription-qualified, as `HiddenSources`'s.
@MainActor @Observable public final class SearchSources {
    public enum Mode: String, Sendable, CaseIterable { case except, only }

    public private(set) var mode: Mode
    /// Left out (`.except`) or the only ones asked (`.only`), in the order they were listed.
    private var keys: [String] { didSet { lookup = Set(keys) } }
    /// The same keys for `includes`, which runs for every source on every search.
    private var lookup: Set<String>
    /// Bumps on every change, so a cached count can be reused until then.
    public private(set) var revision = 0
    private let defaults: UserDefaults
    /// Called after the viewer changes it (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    private static let keysKey = "searchSources.keys.v1"
    private static let modeKey = "searchSources.mode.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.stringArray(forKey: Self.keysKey) ?? []
        keys = saved
        lookup = Set(saved)
        mode = Mode(rawValue: defaults.string(forKey: Self.modeKey) ?? "") ?? .except
    }

    /// Whether search is narrowed at all: a whitelist always is, a blacklist once it lists a source.
    public var isLimited: Bool { mode == .only || !lookup.isEmpty }

    private func key(_ site: Site, origin: URL) -> String {
        EpisodeSkipSettings.scope(origin: site.origin(or: origin), source: site.sourceKey, video: "")
    }

    public func includes(_ site: Site, origin: URL) -> Bool {
        switch mode {
        case .except: lookup.isEmpty || !lookup.contains(key(site, origin: origin))
        case .only: lookup.contains(key(site, origin: origin))
        }
    }

    /// Ticks or unticks many sources in one change: one save, one revision.
    public func set(_ sites: [Site], origin: URL, included: Bool) {
        // Listed means left out under `.except` and asked under `.only`.
        let listed = mode == .only ? included : !included
        var next = keys
        if listed {
            var present = lookup
            for site in sites {
                let key = key(site, origin: origin)
                if present.insert(key).inserted { next.append(key) }
            }
        } else {
            let dropped = Set(sites.map { key($0, origin: origin) })
            next.removeAll { dropped.contains($0) }
        }
        guard next != keys else { return }
        keys = next
        save()
    }

    /// Switches the rule and keeps what is ticked now. `sites` are the sources the viewer can tick: a whitelist made
    /// from a blacklist lists every one of them that was searched.
    public func setMode(_ new: Mode, sites: [Site], origin: URL) {
        guard new != mode else { return }
        var seen = Set<String>()
        let all = sites.map { key($0, origin: origin) }.filter { seen.insert($0).inserted }
        let ticked = Set(sites.filter { includes($0, origin: origin) }.map { key($0, origin: origin) })
        mode = new
        keys = new == .only ? all.filter(ticked.contains) : all.filter { !ticked.contains($0) }
        save()
    }

    /// Every source searched again.
    public func reset() {
        guard isLimited || mode != .except else { return }
        mode = .except
        keys = []
        save()
    }

    /// Keys saved under a subscription's old address, moved to its new one (#982).
    public func moveOrigin(from old: URL, to new: URL) {
        let next = EpisodeSkipSettings.rescope(keys, from: old, to: new)
        guard next != keys else { return }
        keys = next
        save()
    }

    /// The saved keys, in order, as a backup keeps them.
    public var savedKeys: [String] { keys }

    /// A backup's or another device's rule and list.
    public func adopt(mode: Mode, keys: [String]) {
        guard mode != self.mode || keys != self.keys else { return }
        self.mode = mode
        self.keys = keys
        save(notify: false)
    }

    /// iCloud's items: each listed key, and `#only` while the list is a whitelist. They merge item by item like hidden
    /// sources', so the rule travels with the list it was set with.
    public static let onlyItem = "#only"
    public var syncItems: [String] { (mode == .only ? [Self.onlyItem] : []) + keys }
    public func adoptSync(_ items: [String]) {
        adopt(mode: items.contains(Self.onlyItem) ? .only : .except, keys: items.filter { $0 != Self.onlyItem })
    }

    private func save(notify: Bool = true) {
        defaults.set(keys, forKey: Self.keysKey)
        defaults.set(mode.rawValue, forKey: Self.modeKey)
        revision += 1
        if notify { onChange?() }
    }
}

extension SearchSources {
    /// The order a search's source list is shown in (#6214): sources with results first, most results first; then
    /// sources still waiting for their answer (`nil`), in their own order; sources that answered with nothing last.
    /// Ties keep the order given, so the viewer's own source order and the built-in order still decide among equals.
    /// Only the source list is ordered — the merged results (`SearchModel.matches`) keep their own order.
    public nonisolated static func byResultCount<Element>(_ items: [Element], count: (Element) -> Int?) -> [Element] {
        items.enumerated().sorted { lhs, rhs in
            let leftCount = count(lhs.element), rightCount = count(rhs.element)
            let left = (group(leftCount), leftCount ?? 0), right = (group(rightCount), rightCount ?? 0)
            if left.0 != right.0 { return left.0 < right.0 }
            if left.0 == 0, left.1 != right.1 { return left.1 > right.1 }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// 0: answered with results; 1: still waiting (`nil`); 2: answered with nothing.
    private nonisolated static func group(_ count: Int?) -> Int {
        guard let count else { return 1 }
        return count > 0 ? 0 : 2
    }
}
