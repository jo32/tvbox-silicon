import Foundation
import Observation

/// A page's rows in the viewer's order: the page's own sections, and on Watch Now the home rows of sources the viewer
/// added (#3808, #3663). A section the saved order doesn't name yet (new in an update) goes where it stands by default.
public enum RowOrder {
    /// `saved` in its order, then each default row it lacks, placed after the default row before it.
    /// Rows in `saved` that aren't in `defaults` stay only when `keeps` says so (a source's row); others are dropped.
    public static func arrange(_ saved: [String], defaults: [String], keeps: (String) -> Bool = { _ in false }) -> [String] {
        let known = Set(defaults)
        var seen = Set<String>()
        var rows = saved.filter { (known.contains($0) || keeps($0)) && seen.insert($0).inserted }
        for (index, row) in defaults.enumerated() where !seen.contains(row) {
            // After the nearest default row before it that is placed, else first.
            let before = defaults[..<index].reversed().first { seen.contains($0) }
            let at = before.flatMap { rows.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            rows.insert(row, at: at)
            seen.insert(row)
        }
        return rows
    }

    /// `rows` with the rows at `offsets` moved before `destination`, as a list's drag does.
    public static func move(_ rows: [String], fromOffsets offsets: IndexSet, toOffset destination: Int) -> [String] {
        let moving = offsets.filter { rows.indices.contains($0) }.map { rows[$0] }
        var rest = rows.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        let at = destination - offsets.filter { $0 < destination }.count
        rest.insert(contentsOf: moving, at: min(max(0, at), rest.count))
        return rest
    }

    /// `rows` with `row` one place earlier (`by: -1`) or later (`by: 1`).
    public static func step(_ rows: [String], _ row: String, by offset: Int) -> [String] {
        guard let index = rows.firstIndex(of: row), rows.indices.contains(index + offset) else { return rows }
        var rows = rows
        rows.swapAt(index, index + offset)
        return rows
    }
}

/// Watch Now's rows in the viewer's order, and the sources whose home rows it shows (#3808). Kept with the profile's
/// playback settings, as pinned sources are, and synced the same way.
@MainActor @Observable public final class WatchNowLayout {
    public static let sourcePrefix = "source:"
    static let key = "watchNowLayout.v1"
    private var saved: [String]
    /// Bumps on every change, so rows built from it are rebuilt.
    public private(set) var revision = 0
    private let defaults: UserDefaults
    /// Called after the order changes here (not after `adopt`), for iCloud sync.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        saved = defaults.stringArray(forKey: Self.key) ?? []
    }

    /// A source's row, as saved: subscription-qualified like a pin, so it survives imports.
    public static func row(_ site: Site, origin: URL) -> String {
        sourcePrefix + EpisodeSkipSettings.scope(origin: site.origin(or: origin), source: site.sourceKey, video: "")
    }
    public static func isSource(_ row: String) -> Bool { row.hasPrefix(sourcePrefix) }

    /// Every row in order: the sections (`sections`, in their default order) and the sources added.
    public func rows(sections: [String]) -> [String] { RowOrder.arrange(saved, defaults: sections, keeps: Self.isSource) }
    /// The sources added, in order.
    public var sourceRows: [String] { saved.filter(Self.isSource) }
    public func contains(_ site: Site, origin: URL) -> Bool { saved.contains(Self.row(site, origin: origin)) }

    /// Adds the source's row after the rows already there, or takes it away.
    public func toggle(_ site: Site, origin: URL, sections: [String]) {
        let row = Self.row(site, origin: origin)
        if saved.contains(row) { remove(row) } else { save(rows(sections: sections) + [row]) }
    }
    public func remove(_ row: String) { save(saved.filter { $0 != row }) }
    /// Saves `rows` as the order, as the editor shows it.
    public func reorder(_ rows: [String]) { save(rows) }

    /// Rows saved under a subscription's old address, moved to its new one (#982).
    public func moveOrigin(from old: URL, to new: URL) {
        var seen = Set<String>()
        let moved = saved.map { row -> String in
            guard Self.isSource(row) else { return row }
            let scope = String(row.dropFirst(Self.sourcePrefix.count))
            return EpisodeSkipSettings.rescope(scope, from: old, to: new).map { Self.sourcePrefix + $0 } ?? row
        }.filter { seen.insert($0).inserted }
        save(moved)
    }

    /// The saved order, as iCloud sync compares it.
    public var savedKeys: [String] { saved }
    /// The order merged with other devices'.
    public func adopt(_ keys: [String]) {
        guard keys != saved else { return }
        saved = keys
        defaults.set(keys, forKey: Self.key)
        revision += 1
    }

    private func save(_ rows: [String]) {
        guard rows != saved else { return }
        saved = rows
        defaults.set(rows, forKey: Self.key)
        revision += 1
        onChange?()
    }
}
