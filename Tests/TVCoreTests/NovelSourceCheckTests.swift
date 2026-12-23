import Foundation
import Testing
@testable import TVCore

private func bookSources(_ count: Int) throws -> [NovelSource] {
    let items = (0..<count).map { #"{"bookSourceUrl":"https://\#($0).example","bookSourceName":"S\#($0)","searchUrl":"/s?q={{key}}","ruleSearch":{}}"# }
    return try #require(NovelSource.list(from: Data(("[" + items.joined(separator: ",") + "]").utf8)))
}

private func scratch() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("novel-check-\(UUID().uuidString)") }

@MainActor private func finish(_ check: NovelSourceCheck) async throws {
    for _ in 0..<500 where check.running { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!check.running)
}

@Test @MainActor func bookSourceCheckListsOnlyTheSourcesThatFailed() async throws {
    let root = scratch(); defer { try? FileManager.default.removeItem(at: root) }
    let sources = try bookSources(4)
    let check = NovelSourceCheck(root: root)
    check.start(sources, width: 2) { source in
        switch source.name {
        case "S0": .working(seconds: 1)
        case "S1": .failed("HTTP 404")
        case "S2": .timedOut
        default: .skipped
        }
    }
    try await finish(check)
    #expect(check.done == 4 && check.total == 4 && !check.stopped)
    #expect(check.failing(in: sources).map(\.name) == ["S1", "S2"])
    #expect(check.working(in: sources) == 1)
    // Not asked, offline or cancelled: nothing is said about the source.
    #expect(check.outcome(sources[3]) == nil)

    // Kept for the next launch.
    var reopened = NovelSourceCheck(root: root)
    for _ in 0..<300 where reopened.finishedAt == nil {
        try await Task.sleep(for: .milliseconds(10)); reopened = NovelSourceCheck(root: root)
    }
    #expect(reopened.failing(in: sources).map(\.name) == ["S1", "S2"])
}

@Test @MainActor func aSkippedAnswerKeepsTheOlderOneAndStoppingEndsTheCheck() async throws {
    let root = scratch(); defer { try? FileManager.default.removeItem(at: root) }
    let sources = try bookSources(3)
    let check = NovelSourceCheck(root: root)
    check.start(sources) { _ in .failed("down") }
    try await finish(check)
    check.start(sources) { _ in .skipped }
    try await finish(check)
    #expect(check.failing(in: sources).count == 3)
    check.start(sources) { _ in .working(seconds: 0.1) }
    try await finish(check)
    #expect(check.failing(in: sources).isEmpty)

    check.start(sources, width: 1) { _ in try? await Task.sleep(for: .seconds(30)); return .timedOut }
    #expect(check.running)
    check.stop()
    #expect(!check.running && check.stopped)
    try await Task.sleep(for: .milliseconds(100))
    #expect(check.failing(in: sources).isEmpty)
}
