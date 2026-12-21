import Foundation
import Testing
@testable import TVCore

private actor SearchRecorder {
    private(set) var queries: [String] = []
    private var active = 0
    private(set) var maxActive = 0

    func start(_ query: String) {
        queries.append(query)
        active += 1
        maxActive = max(maxActive, active)
    }

    func end() { active -= 1 }

    func snapshot() -> (queries: [String], maxActive: Int) { (queries, maxActive) }
}

private func discoveryVideo(_ id: String, _ name: String) -> Video { Video(id: id, name: name) }

@Test func discoverFindsEverySeasonFromTheFirstSearchAndKeepsTheCurrentOne() async throws {
    let current = discoveryVideo("s2", "X 第二季")
    let recorder = SearchRecorder()
    let answers: [String: [Video]] = [
        "X": [discoveryVideo("v1", "X"), discoveryVideo("s2", "X 第二季"), discoveryVideo("v3", "X 第三季"),
              discoveryVideo("y2", "Y 第二季")],
    ]
    let found = try await SeasonTitles.discover(for: current) { query in
        await recorder.start(query)
        await recorder.end()
        return answers[query] ?? []
    }
    #expect(found.map(\.season) == [1, 2, 3])
    #expect(found.map(\.video.id) == ["v1", "s2", "v3"])
    let firstQueries = await recorder.snapshot().queries
    #expect(firstQueries == ["X"])

    // The current video is always in the result, even when the search answer does not include it.
    let missing = try await SeasonTitles.discover(for: current) { query in
        query == "X" ? [discoveryVideo("v1", "X"), discoveryVideo("v3", "X 第三季")] : []
    }
    #expect(missing.map(\.season) == [1, 2, 3])
    #expect(missing.first { $0.season == 2 }?.video.id == "s2")
}

@Test func discoverLooksUpTheNextSeasonByItsOwnName() async throws {
    let current = discoveryVideo("s2", "庆余年 第2季")
    let recorder = SearchRecorder()
    let answers: [String: [Video]] = [
        "庆余年": [discoveryVideo("s1", "庆余年"), discoveryVideo("s2", "庆余年 第2季")],
        "庆余年 第3季": [discoveryVideo("s3", "庆余年 第3季")],
    ]
    let found = try await SeasonTitles.discover(for: current) { query in
        await recorder.start(query)
        await recorder.end()
        return answers[query] ?? []
    }
    #expect(found.map(\.season) == [1, 2, 3])
    #expect(found.map(\.video.id) == ["s1", "s2", "s3"])
    let nextQueries = await recorder.snapshot().queries
    #expect(nextQueries.contains("庆余年 第3季"))
}

@Test func discoverFillsSkippedSeasonsThreeAtATime() async throws {
    let current = discoveryVideo("s6", "X 第六季")
    let recorder = SearchRecorder()
    let answers: [String: [Video]] = [
        "X": [discoveryVideo("s1", "X"), discoveryVideo("s4", "X 第四季"), discoveryVideo("s6", "X 第六季")],
        "X 第二季": [discoveryVideo("s2", "X 第二季")],
        "X 第三季": [discoveryVideo("s3", "X 第三季")],
        "X 第五季": [discoveryVideo("s5", "X 第五季")],
    ]
    let found = try await SeasonTitles.discover(for: current) { query in
        await recorder.start(query)
        try? await Task.sleep(for: .milliseconds(25))
        await recorder.end()
        return answers[query] ?? []
    }
    #expect(found.map(\.season) == [1, 2, 3, 4, 5, 6])
    let snapshot = await recorder.snapshot()
    #expect(snapshot.queries.contains("X 第七季"))
    #expect(snapshot.queries.contains("X 第二季") && snapshot.queries.contains("X 第三季") && snapshot.queries.contains("X 第五季"))
    #expect(snapshot.maxActive <= 3)
    #expect(snapshot.maxActive >= 2)
}

@Test func discoverTreatsATitleWithoutASeasonAsTheFirstAndSearchesTheSecond() async throws {
    let current = discoveryVideo("v1", "某剧")
    let recorder = SearchRecorder()
    let answers: [String: [Video]] = [
        "某剧": [discoveryVideo("v1", "某剧")],
        "某剧第二季": [discoveryVideo("v2", "某剧第二季")],
    ]
    let found = try await SeasonTitles.discover(for: current) { query in
        await recorder.start(query)
        await recorder.end()
        return answers[query] ?? []
    }
    #expect(found.map(\.season) == [1, 2])
    let seasonTwoQueries = await recorder.snapshot().queries
    #expect(seasonTwoQueries.contains("某剧第二季"))
}

@Test func discoverSurvivesFailedExtraSearchesAndThrowsWhenTheFirstFails() async throws {
    struct LookupFailure: Error {}
    let current = discoveryVideo("s2", "X 第二季")
    // The first answer has only the current season; the next-season and gap searches fail, which is swallowed.
    let found = try await SeasonTitles.discover(for: current) { query in
        if query == "X" { return [] }
        throw LookupFailure()
    }
    #expect(found.map(\.season) == [2])
    #expect(found.first?.video.id == "s2")

    await #expect(throws: LookupFailure.self) {
        _ = try await SeasonTitles.discover(for: current) { _ in throw LookupFailure() }
    }
}

@Test func discoverStopsWhenCancelled() async {
    let task = Task {
        try await SeasonTitles.discover(for: discoveryVideo("1", "X 第一季")) { _ in
            try await Task.sleep(for: .seconds(5))
            return []
        }
    }
    task.cancel()
    do {
        _ = try await task.value
        Issue.record("discover did not stop when cancelled")
    } catch is CancellationError {
        // Expected.
    } catch {
        Issue.record("unexpected error: \(error)")
    }
}
