import Foundation
import Testing
@testable import TVCore

// Check Comic Sources (#7182): failing and sign-in sources are listed apart; comic files are not asked.

private func source(_ key: String, kind: String? = nil) -> MangaInstalledSource {
    MangaInstalledSource(key: key, name: key, version: "1", origin: nil, installed: Date(), revision: "r", kind: kind)
}

@Test @MainActor func mangaSourceCheckListsFailingAndSignInApart() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "manga-check-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let check = MangaSourceCheck(root: root)
    let sources = [source("good"), source("dead"), source("locked"), source("file.book.cbz", kind: "file")]
    check.start(sources) { source in
        switch source.key {
        case "dead": MangaSourceCheck.Answer(outcome: .timedOut)
        case "locked": MangaSourceCheck.Answer(outcome: .working(seconds: 0.1), needsSignIn: true)
        default: MangaSourceCheck.Answer(outcome: .working(seconds: 0.1))
        }
    }
    for _ in 0..<100 where check.running { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!check.running && check.total == 3)
    #expect(check.failing(in: sources).map(\.key) == ["dead"])
    #expect(check.needingSignIn(in: sources).map(\.key) == ["locked"])
    #expect(check.working(in: sources) == 2)
}

@Test @MainActor func mangaSourceCheckRechecksOnlyTheFailingAndCountsTheUnchecked() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "manga-check-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let check = MangaSourceCheck(root: root)
    let sources = [source("good"), source("dead"), source("file.book.cbz", kind: "file")]
    check.start(sources) { source in
        MangaSourceCheck.Answer(outcome: source.key == "dead" ? .timedOut : .working(seconds: 0.1))
    }
    for _ in 0..<100 where check.running { try await Task.sleep(for: .milliseconds(20)) }
    #expect(check.failing(in: sources).map(\.key) == ["dead"])
    // A source installed since the check has not answered yet; the comic file is never asked.
    let grown = sources + [source("new")]
    #expect(check.unchecked(in: grown).map(\.key) == ["new"])
    let fullCheckAt = try #require(check.finishedAt)

    // Check These Again asks only the failing source, which answers now; the others keep their answers.
    check.recheckFailing(in: grown) { _ in
        try? await Task.sleep(for: .milliseconds(50))
        return MangaSourceCheck.Answer(outcome: .working(seconds: 0.1))
    }
    for _ in 0..<100 where check.running { try await Task.sleep(for: .milliseconds(20)) }
    #expect(check.total == 1)
    #expect(check.failing(in: grown).isEmpty && check.working(in: grown) == 2)
    #expect(check.unchecked(in: grown).map(\.key) == ["new"])
    // The recheck asked one source, so "last checked" still dates the last full check.
    #expect(check.finishedAt == fullCheckAt)
}
