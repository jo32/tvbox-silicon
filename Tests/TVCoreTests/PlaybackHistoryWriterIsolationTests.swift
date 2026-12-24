import Foundation
import Testing
@testable import TVCore

@Test @MainActor func historyWritersShareStandardizedPathsButIsolateProfiles() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let firstFile = root.appending(path: "first/history.json")
    let alias = root.appending(path: "first/../first/history.json")
    let secondFile = root.appending(path: "second/history.json")
    let cache = MediaCache(root: root.appending(path: "cache"), budget: 0)
    let first = PlaybackHistoryPersistence.writer(for: firstFile)
    let reopened = PlaybackHistoryPersistence.writer(for: alias)
    let second = PlaybackHistoryPersistence.writer(for: secondFile)
    #expect(first === reopened)
    #expect(first !== second)
    #expect(first.latestEntries == nil && second.latestEntries == nil)
    #expect(first.latestRevision == 0 && second.latestRevision == 0)
    let idle = await first.flush()
    #expect(idle.revision == 0 && idle.error == nil)

    func entry(_ id: String, position: Double) -> PlaybackHistoryEntry {
        let context = PlaybackHistoryContext(origin: URL(string: "https://example.invalid/catalog")!,
            sourceKey: "source", sourceName: "Source", videoID: id, videoName: id,
            episodeID: "1", episodeName: "One", episodeFlag: "main")
        return PlaybackHistoryEntry(context: context, position: position, duration: 100,
                                    updatedAt: Date(timeIntervalSince1970: 100))
    }

    let a = entry("a", position: 10), b = entry("b", position: 20), updated = entry("a", position: 30)
    let firstRevision = first.enqueue([a], cache: cache) { _ in }
    let secondRevision = second.enqueue([b], cache: cache) { _ in }
    let updatedRevision = reopened.enqueue([updated], cache: cache) { _ in }
    #expect(firstRevision == 1 && secondRevision == 1 && updatedRevision == 2)
    #expect(first.latestEntries == [updated] && second.latestEntries == [b])
    #expect(first.latestRevision == 2 && second.latestRevision == 1)
    let one = await reopened.flush()
    let two = await second.flush()
    #expect(one.revision == 2 && one.error == nil)
    #expect(two.revision == 1 && two.error == nil)
    // Inspect independent files, not the writer's in-process snapshot.
    #expect(try JSONDecoder().decode([PlaybackHistoryEntry].self, from: Data(contentsOf: firstFile)) == [updated])
    #expect(try JSONDecoder().decode([PlaybackHistoryEntry].self, from: Data(contentsOf: secondFile)) == [b])
    let again = await first.flush()
    #expect(again.revision == one.revision && again.error == nil)
}
