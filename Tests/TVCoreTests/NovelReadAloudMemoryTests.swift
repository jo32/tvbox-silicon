import Foundation
import Testing
@testable import TVCore

/// Each book keeps the voice and speed it was read aloud with (#6825).
@Test func eachBookKeepsItsOwnVoiceAndSpeed() throws {
    let suite = "read-aloud-memory-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let memory = NovelReadAloudMemory(defaults: defaults)
    #expect(memory.settings(for: "book-a") == nil)
    memory.remember("book-a", voice: "kokoro:zf_001", rate: 1.5)
    memory.remember("book-b", voice: "system", rate: 0.75)
    #expect(memory.settings(for: "book-a")?.voice == "kokoro:zf_001")
    #expect(memory.settings(for: "book-a")?.rate == 1.5)
    #expect(memory.settings(for: "book-b")?.voice == "system")
    memory.remember("book-a", voice: "kokoro:zm_009", rate: 2)
    #expect(memory.settings(for: "book-a")?.voice == "kokoro:zm_009")
    #expect(memory.settings(for: "book-b")?.rate == 0.75)
    memory.remember("", voice: "system", rate: 1)
    #expect(memory.settings(for: "") == nil)
}

/// Only the books read most recently are kept.
@Test func readAloudMemoryKeepsTheLatestBooks() throws {
    let suite = "read-aloud-memory-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let memory = NovelReadAloudMemory(defaults: defaults)
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    for index in 0..<(NovelReadAloudMemory.limit + 5) {
        memory.remember("book-\(index)", voice: "system", rate: 1, now: start.addingTimeInterval(Double(index)))
    }
    #expect(memory.settings(for: "book-0") == nil)
    #expect(memory.settings(for: "book-4") == nil)
    #expect(memory.settings(for: "book-5") != nil)
    #expect(memory.settings(for: "book-\(NovelReadAloudMemory.limit + 4)") != nil)
}

@Test func readingSpeedMovesByTwentieths() {
    #expect(NovelReadAloudSpeed.stepped(0.75, by: 1) == 0.8)
    #expect(NovelReadAloudSpeed.stepped(0.8, by: 1) == 0.85)
    #expect(NovelReadAloudSpeed.stepped(1, by: -1) == 0.95)
    // It stays inside what the voice can do, and starts again from normal speed on a value that is no speed.
    #expect(NovelReadAloudSpeed.stepped(2.5, by: 1) == 2.5)
    #expect(NovelReadAloudSpeed.stepped(0.5, by: -1) == 0.5)
    #expect(NovelReadAloudSpeed.stepped(.nan, by: 1) == 1)
    // Twenty steps from one of the panel's speeds land exactly on another.
    #expect((0..<20).reduce(0.75) { rate, _ in NovelReadAloudSpeed.stepped(rate, by: 1) } == 1.75)
}

/// Reopening the book being read aloud after its reader closed (#10525): a fresher chapter list with new chapters
/// appended still takes the reading over, a list that moved or dropped the chapter being read does not.
@Test func readAloudResumeNeedsTheSameChapterInBothLists() {
    func chapter(_ index: Int, _ url: String, title: String = "") -> NovelChapter {
        NovelChapter(index: index, title: title.isEmpty ? "Chapter \(index)" : title, url: url)
    }
    let kept = [chapter(0, "a"), chapter(1, "b"), chapter(2, "c")]
    // The shelf found two new chapters while the book read on: the chapter being read is untouched.
    #expect(NovelReadAloudResume.canResume(kept: kept, reopened: kept + [chapter(3, "d"), chapter(4, "e")], chapter: 1))
    #expect(NovelReadAloudResume.canResume(kept: kept, reopened: kept, chapter: 2))
    // Chapters inserted before the one being read move it: no takeover.
    #expect(!NovelReadAloudResume.canResume(kept: kept, reopened: [chapter(0, "a"), chapter(1, "x"), chapter(2, "b")], chapter: 1))
    // The list shrank past the chapter being read, or holds another chapter there: no takeover.
    #expect(!NovelReadAloudResume.canResume(kept: kept, reopened: [chapter(0, "a")], chapter: 2))
    #expect(!NovelReadAloudResume.canResume(kept: kept, reopened: [chapter(0, "a"), chapter(1, "z")], chapter: 1))
    // A local book's chapters have no address: the title has to match as well.
    let local = [chapter(0, "", title: "One"), chapter(1, "", title: "Two")]
    #expect(NovelReadAloudResume.canResume(kept: local, reopened: local + [chapter(2, "", title: "Three")], chapter: 1))
    #expect(!NovelReadAloudResume.canResume(kept: local, reopened: [chapter(0, "", title: "One"), chapter(1, "", title: "Other")], chapter: 1))
}
