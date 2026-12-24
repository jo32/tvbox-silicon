import Foundation
import Testing
@testable import TVCore

private actor LineRefreshGate {
    private(set) var started = false
    private(set) var result: Bool?
    private var released = false

    func pause() async {
        started = true
        // A bounded wait, even if the test fails or never reaches release().
        for _ in 0..<200 {
            if released || Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func release() { released = true }

    func recordCancellation(_ cancelled: Bool) { result = cancelled }
}

@Test func switchingBackToAFreshLiveIndexCancelsTheObsoleteRefresh() async throws {
    let a = LiveSource(name: "A", url: URL(string: "https://a.invalid/playlist")!)
    let b = LiveSource(name: "B", url: URL(string: "https://b.invalid/playlist")!)
    let c = LiveSource(name: "C", url: URL(string: "https://c.invalid/playlist")!)
    func channel(_ source: LiveSource) -> Channel {
        Channel(name: "Test Channel", group: "", url: URL(string: "https://\(source.name.lowercased()).invalid/channel")!)
    }
    let lists = [a.id: [channel(a)], b.id: [channel(b)], c.id: [channel(c)]]
    let index = LiveLineIndex()
    defer { index.clear() }
    index.refresh([a, b]) { lists[$0.id] ?? [] }
    for _ in 0..<200 where index.count == 0 { try await Task.sleep(for: .milliseconds(10)) }
    try #require(index.count == 2)

    let gate = LineRefreshGate()
    index.refresh([a, c]) { source in
        if source.id == a.id {
            await gate.pause()
            await gate.recordCancellation(Task.isCancelled)
        }
        return lists[source.id] ?? []
    }
    do {
        for _ in 0..<200 {
            if await gate.started { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let started = await gate.started
        try #require(started)

        index.refresh([a, b]) { lists[$0.id] ?? [] }
        await gate.release()
        for _ in 0..<200 {
            if await gate.result != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let recorded = await gate.result
        let cancelled = try #require(recorded)
        #expect(cancelled)
        #expect(index.lines(for: channel(a), merging: true, hidden: []).map(\.url.host) == ["a.invalid", "b.invalid"])
    } catch {
        await gate.release()
        throw error
    }
}
