import Foundation
import Observation

/// How far a restore has come, for its page: the part being restored, how many of its items are done, and the whole as a
/// fraction. Only the slow parts count: what is downloaded or runs a script to be checked.
@MainActor @Observable public final class RestoreProgress {
    /// The part being restored now; nil until the first slow one starts.
    public private(set) var part: BackupPart?
    private var done: [BackupPart: Int] = [:]
    private var totals: [BackupPart: Int] = [:]

    public init(_ document: BackupDocument) {
        func expect(_ part: BackupPart, _ count: Int) { if document.includes(part), count > 0 { totals[part] = count } }
        expect(.subscriptions, document.profiles.first?.subscriptions.filter(\.enabled).count ?? 0)
        expect(.musicSources, document.musicSources.count + document.musicExtensions.count)
        expect(.bookSources, document.bookLists.count)
        expect(.comicSources, document.comicSources.count + document.profiles.reduce(0) { $0 + ($1.comics?.sources.count ?? 0) })
        expect(.liveSources, document.livePlugins.count + document.otherProfilesLivePlugins)
        expect(.subtitleSources, document.subtitleSources?.count ?? 0)
    }

    /// How many of the current part's items are done, and how many it has.
    public var count: (done: Int, total: Int) { part.map { (done[$0] ?? 0, totals[$0] ?? 0) } ?? (0, 0) }

    /// The whole restore, 0 to 1.
    public var fraction: Double {
        let total = totals.values.reduce(0, +)
        return total == 0 ? 0 : Double(done.values.reduce(0, +)) / Double(total)
    }

    /// The items of `part` turned out to be `total`.
    public func expect(_ part: BackupPart, _ total: Int) {
        totals[part] = total > 0 ? total : nil
        done[part] = total > 0 ? min(done[part] ?? 0, total) : nil
    }

    /// `count` of `part`'s items are done. It never goes back, and never past the part's total.
    public func reach(_ part: BackupPart, _ count: Int) {
        guard let total = totals[part] else { return }
        self.part = part
        done[part] = min(total, max(done[part] ?? 0, count))
    }
}
