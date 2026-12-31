import Foundation
import Observation

/// A category row in the viewer's own order, with the chips they hid (#4157): a long press on a chip
/// moves it left or right, or hides it; hidden chips come back from the row's Hidden menu. Keys pair
/// the row's owner scope (as in `PinnedTabs`) with the chip's id, so one row's layout never moves
/// another's. Until the viewer arranges a row, it keeps its own order (pins first, as before); the
/// first move or hide saves the row as it then stood, hidden chips included, so showing one again
/// puts it back where it was.
@MainActor @Observable public final class TabLayout {
    private var orderKeys: [String] { didSet { orderedScopes = Self.scopes(of: orderKeys) } }
    private var hiddenKeys: [String] { didSet { hidden = Set(hiddenKeys) } }
    /// The rows with an order, and the hidden keys as a set: every chip asks both on each drawing, and reading the
    /// scope back out of each saved key is a JSON decode.
    private var orderedScopes: Set<String>
    private var hidden: Set<String>
    private let defaults: UserDefaults
    /// Called after either list changes here (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let order = defaults.packedList(forKey: "tabOrder.v1") ?? []
        let hiddenKeys = defaults.packedList(forKey: "hiddenTabs.v1") ?? []
        orderKeys = order
        self.hiddenKeys = hiddenKeys
        orderedScopes = Self.scopes(of: order)
        hidden = Set(hiddenKeys)
    }
    private static func scopes(of keys: [String]) -> Set<String> { Set(keys.compactMap { split($0)?.scope }) }

    private static func key(_ scope: String, _ id: String) -> String {
        // JSON encoding avoids collisions between identifiers containing delimiters, as in PinnedTabs.
        String(data: try! JSONEncoder().encode([scope, id]), encoding: .utf8)!
    }
    private static func split(_ key: String) -> (scope: String, id: String)? {
        guard let parts = try? JSONDecoder().decode([String].self, from: Data(key.utf8)), parts.count == 2 else { return nil }
        return (parts[0], parts[1])
    }

    /// Whether the viewer has arranged this row; until then the caller keeps its own order.
    public func hasOrder(scope: String) -> Bool { orderedScopes.contains(scope) }
    public func isHidden(scope: String, id: String) -> Bool { !hidden.isEmpty && hidden.contains(Self.key(scope, id)) }

    /// `items` in the saved order, hidden ones included (the caller leaves those out of the row);
    /// items the order hasn't seen yet (a category new since) follow, in the order given.
    public func arrange<Item>(_ items: [Item], scope: String, id: (Item) -> String) -> [Item] {
        guard hasOrder(scope: scope) else { return items }
        let rank = Dictionary(orderKeys.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let ranks = items.map { rank[Self.key(scope, id($0))] ?? Int.max }
        return items.indices.sorted { ranks[$0] == ranks[$1] ? $0 < $1 : ranks[$0] < ranks[$1] }.map { items[$0] }
    }

    /// Saves `ids` as the row's order, hidden chips among them; other rows keep theirs.
    public func saveOrder(scope: String, ids: [String]) {
        let rest = orderKeys.filter { Self.split($0)?.scope != scope }
        // Ids of this row the caller didn't list (a category the source dropped) keep no place:
        // they would only push the ones still there apart.
        save(order: ids.map { Self.key(scope, $0) } + rest)
    }

    /// Saves a new order of `ids`, the items there now, among `all`, the whole row as it stands: an item that isn't there
    /// now keeps its place for when it comes back (a library tile with nothing in it yet, #9428).
    public func saveOrder(scope: String, ids: [String], among all: [String]) {
        let there = Set(ids).intersection(all)
        var next = ids.filter(there.contains).makeIterator()
        saveOrder(scope: scope, ids: all.map { there.contains($0) ? next.next() ?? $0 : $0 })
    }

    /// Moves `id` one visible place earlier (`by: -1`) or later (`by: 1`). `current` is the row as
    /// it stands, hidden chips included; `visible` is what the row shows, so a move never swaps
    /// with a hidden chip and appears to do nothing.
    public func move(scope: String, id: String, by offset: Int, current: [String], visible: [String]) {
        guard let at = visible.firstIndex(of: id), visible.indices.contains(at + offset) else { return }
        var order = current
        guard let from = order.firstIndex(of: id), let to = order.firstIndex(of: visible[at + offset]) else { return }
        order.swapAt(from, to)
        saveOrder(scope: scope, ids: order)
    }

    /// Hides or shows a chip. `current` is the row as it stands, saved first when the row has no
    /// order yet, so showing the chip again returns it to its place.
    public func setHidden(scope: String, id: String, _ hidden: Bool, current: [String]) {
        if !hasOrder(scope: scope) { saveOrder(scope: scope, ids: current) }
        let key = Self.key(scope, id)
        save(hidden: hidden ? hiddenKeys + [key] : hiddenKeys.filter { $0 != key })
    }

    /// Shows every chip of the row again.
    public func showAll(scope: String) {
        save(hidden: hiddenKeys.filter { Self.split($0)?.scope != scope })
    }

    /// Forgets the row's order and hidden chips, so it stands as it came.
    public func reset(scope: String) {
        save(order: orderKeys.filter { Self.split($0)?.scope != scope })
        showAll(scope: scope)
    }

    /// Keys saved under a subscription's old address, moved to its new one, as in PinnedTabs.
    public func moveOrigin(from old: URL, to new: URL) {
        func moved(_ keys: [String]) -> [String] {
            var seen = Set<String>()
            return keys.map { stored in
                guard let pair = Self.split(stored), let scope = EpisodeSkipSettings.rescope(pair.scope, from: old, to: new) else { return stored }
                return Self.key(scope, pair.id)
            }.filter { seen.insert($0).inserted }
        }
        save(order: moved(orderKeys))
        save(hidden: moved(hiddenKeys))
    }

    /// The saved keys, as iCloud sync compares them.
    public var savedOrderKeys: [String] { orderKeys }
    public var savedHiddenKeys: [String] { hiddenKeys }
    /// The lists merged with other devices'.
    public func adoptOrder(_ keys: [String]) {
        guard keys != orderKeys else { return }
        orderKeys = keys
        defaults.set(packedList: keys, forKey: "tabOrder.v1")
    }
    public func adoptHidden(_ keys: [String]) {
        guard keys != hiddenKeys else { return }
        hiddenKeys = keys
        defaults.set(packedList: keys, forKey: "hiddenTabs.v1")
    }

    private func save(order keys: [String]) {
        guard keys != orderKeys else { return }
        orderKeys = keys
        defaults.set(packedList: keys, forKey: "tabOrder.v1")
        onChange?()
    }
    private func save(hidden keys: [String]) {
        var seen = Set<String>()
        let next = keys.filter { seen.insert($0).inserted }
        guard next != hiddenKeys else { return }
        hiddenKeys = next
        defaults.set(packedList: next, forKey: "hiddenTabs.v1")
        onChange?()
    }
}

/// How an iPad's adaptable tab view opens on launch (#10919): remember the last placement, or always open in the
/// sidebar or top tab bar.
public enum IPadSidebarPlacement: String, CaseIterable, Sendable {
    case remember, sidebar, topBar

    public static let key = "ipadSidebarPlacement"
    public static let standard = IPadSidebarPlacement.remember

    public var title: String {
        switch self {
        case .remember: L10n.text("Remember Last")
        case .sidebar: L10n.text("Sidebar")
        case .topBar: L10n.text("Top Tab Bar")
        }
    }

    /// Whether launch should hide the sidebar and show the top tab bar given the last recorded state.
    public func startsInTopBar(remembered: Bool) -> Bool {
        switch self {
        case .remember: remembered
        case .sidebar: false
        case .topBar: true
        }
    }
}
