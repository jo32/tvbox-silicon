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
