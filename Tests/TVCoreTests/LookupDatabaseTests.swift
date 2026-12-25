import Foundation
import Testing
@testable import TVCore

private func temporaryLookups() -> (URL, Database?) {
    let url = FileManager.default.temporaryDirectory.appending(path: "lookups-\(UUID().uuidString).sqlite")
    return (url, LookupDatabase.open(url: url))
}

private func answer(_ status: TMDBMatch.Status = .notFound, unmatched: String = "") -> TMDBMatch.Answer {
    TMDBMatch.Answer(status: status, match: nil, season: nil, numbering: .season, unmatched: unmatched, candidates: [], details: nil)
}

@Test func tmdbAnswersAreRowsReadOneAtATimeAndCappedByAge() async throws {
    let (url, database) = temporaryLookups()
    defer { Database.remove(url) }
    let store = TMDBMatchStore(database: database, choicesURL: url.deletingLastPathComponent().appending(path: "choices-\(UUID().uuidString).json"))
    let now = Date()
    for index in 0..<(TMDBMatchStore.limit + 5) {
        await store.save(answer(unmatched: "\(index)"), for: "s|\(index)", now: now.addingTimeInterval(Double(index)))
    }
    #expect(await store.count() == TMDBMatchStore.limit)
    // The oldest five went; the rest read back as saved.
    #expect(await store.kept(for: "s|4") == nil)
    #expect(await store.kept(for: "s|5")?.unmatched == "5")
    #expect(await store.kept(for: "s|\(TMDBMatchStore.limit + 4)")?.unmatched == "\(TMDBMatchStore.limit + 4)")
    // Saved again, a key is new again.
    await store.save(answer(unmatched: "again"), for: "s|5", now: now.addingTimeInterval(10_000))
    await store.save(answer(), for: "s|new", now: now.addingTimeInterval(10_001))
    #expect(await store.kept(for: "s|5")?.unmatched == "again")
    #expect(await store.kept(for: "s|6") == nil)
    // Another instance on the same file (the next launch) sees them.
    let reopened = TMDBMatchStore(database: LookupDatabase.open(url: url))
    #expect(await reopened.kept(for: "s|5")?.unmatched == "again")
    // Without a file nothing is kept, and nothing fails.
    let none = TMDBMatchStore(database: nil)
    await none.save(answer(), for: "x")
    #expect(await none.kept(for: "x") == nil)
}

@Test func legacyLookupFilesAndKeysAreRemoved() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for name in ["tmdb-matches.json", "cloud-posters.json", "source-health.json", "keep.json"] { try Data("{}".utf8).write(to: folder.appending(path: name)) }
    let suite = "lookups." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(Data("{}".utf8), forKey: "douban.ratings")
    LookupDatabase.removeLegacy(caches: folder, defaults: defaults)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["keep.json"])
    #expect(defaults.data(forKey: "douban.ratings") == nil)
    // Nothing left to remove: no settings change either, which would redraw every page.
    var changes = 0
    let observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: nil) { _ in changes += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }
    LookupDatabase.removeLegacy(caches: folder, defaults: defaults)
    #expect(changes == 0)
}

@Test func subtitleMemoryKeepsTheMostRecentlyUsedLinesPerLanguage() throws {
    let directory = URL.temporaryDirectory.appending(path: "subtitle-memory-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    // The old per-language JSON files are deleted, not read.
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(#"[["Hello","안녕"]]"#.utf8).write(to: directory.appending(path: "ko.json"))
    let memory = SubtitleTranslationMemory(directory: directory)
    memory.load("ko")
    #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "ko.json").path))
    #expect(memory.translation("Hello", into: "ko") == nil)
    let most = SubtitleTranslationMemory.most
    for index in 0..<most { memory.remember("ko \(index)", for: "line \(index)", into: "ko") }
    memory.remember("ja 0", for: "line 0", into: "ja")
    memory.save()
    #expect(memory.count("ko") == most)
    // A line used again (found in the file by another launch) is renewed and outlives newer ones.
    let next = SubtitleTranslationMemory(directory: directory)
    #expect(next.translation("line 7", into: "ko") == "ko 7")
    next.save()
    next.remember("ko new", for: "line new", into: "ko")
    next.save()
    // Past `most`, the least recently used fifth went.
    #expect(next.count("ko") == most + 1 - (1 + most / 5))
    let third = SubtitleTranslationMemory(directory: directory)
    #expect(third.translation("line 7", into: "ko") == "ko 7")
    #expect(third.translation("line new", into: "ko") == "ko new")
    // Each language has its own lines and cap.
    #expect(third.translation("line 0", into: "ja") == "ja 0")
    #expect(third.count("ja") == 1)
}

@Test func subtitleMemoryAnswersFromMemoryUntilSaved() {
    let memory = SubtitleTranslationMemory(directory: nil)
    #expect(memory.translation("Hi", into: "ko") == nil)
    // A miss is remembered; a line added afterwards still wins.
    memory.remember("안녕", for: "Hi", into: "ko")
    #expect(memory.translation("Hi", into: "ko") == "안녕")
    // More lines than the in-memory table holds: the unsaved ones still answer, and the saved ones come from the file.
    for index in 0..<(SubtitleTranslationMemory.recentLimit + 10) { memory.remember("\(index)", for: "l\(index)", into: "ko") }
    #expect(memory.translation("l0", into: "ko") == "0")
    memory.save()
    for index in 0..<(SubtitleTranslationMemory.recentLimit + 10) { _ = memory.translation("miss \(index)", into: "ko") }
    #expect(memory.translation("l1", into: "ko") == "1")
    #expect(memory.translation("Hi", into: "ko") == "안녕")
}
