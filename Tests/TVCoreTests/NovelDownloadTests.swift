import Foundation
import Testing
@testable import TVCore

// Downloading a whole book: few chapters at once, a source that signs in, a source that stops answering.

private actor Calls {
    var running = 0, most = 0, asked: [(Int, Bool)] = []
    func start(_ index: Int, _ reading: Bool) { running += 1; most = max(most, running); asked.append((index, reading)) }
    func end() { running -= 1 }
}

@Test func novelDownloadKeepsToItsLanes() async {
    let calls = Calls()
    let result = await NovelBooks.download(Array(0..<20), lanes: 4) { index, reading in
        await calls.start(index, reading)
        try? await Task.sleep(for: .milliseconds(5))
        await calls.end()
        return index == 7 ? .failed : .saved
    }
    #expect(result == NovelBooks.Download(saved: 19, failed: 1))
    #expect(await calls.most <= 4)
    #expect(await calls.asked.count == 20)
}

@Test func novelDownloadFollowsTheSignInAndGivesUp() async {
    let calls = Calls()
    let signedIn = await NovelBooks.download(Array(0..<6), lanes: 1) { index, reading in
        await calls.start(index, reading)
        return reading ? .saved : .signedIn
    }
    #expect(signedIn.saved == 6)
    #expect(await calls.asked.map(\.1) == [false, true, true, true, true, true])
    let dead = await NovelBooks.download(Array(0..<100), lanes: 4) { _, _ in .failed }
    #expect(dead.stopped && dead.saved == 0 && dead.failed < 10)
}

@Test func novelDownloadStopsWhenCancelled() async {
    let task = Task {
        await NovelBooks.download(Array(0..<1000), lanes: 4) { _, _ in
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return .cancelled }
            return .saved
        }
    }
    try? await Task.sleep(for: .milliseconds(60))
    task.cancel()
    let result = await task.value
    #expect(result.saved < 100 && result.failed == 0 && !result.stopped)
}

@Test func novelSourcePace() {
    func pace(_ rate: Any?) -> Duration? {
        var object: [String: Any] = ["bookSourceUrl": "https://example.com", "bookSourceName": "x"]
        object["concurrentRate"] = rate
        return NovelSource(object: object)?.requestInterval
    }
    #expect(pace(nil) == nil && pace("") == nil && pace("0") == nil)
    #expect(pace("1000") == .milliseconds(1000))
    #expect(pace("2/5000") == .milliseconds(2500))
    #expect(pace(1500) == .milliseconds(1500))
}

@Test func novelDownloadPaceSpacesStarts() {
    let now = ContinuousClock.now
    #expect(NovelBooks.paceStart(after: nil, now: now) == now)
    #expect(NovelBooks.paceStart(after: now - .seconds(5), now: now) == now)
    #expect(NovelBooks.paceStart(after: now + .seconds(5), now: now) == now + .seconds(5))
    // The chapters under way failing together, as when the app stops off screen, don't end the book.
    #expect(NovelBooks.downloadLanes < NovelBooks.downloadFailures)
}

@Test func novelSourceOverlap() {
    func overlap(_ rate: Any?) -> Int? {
        var object: [String: Any] = ["bookSourceUrl": "https://example.com", "bookSourceName": "x"]
        object["concurrentRate"] = rate
        return NovelSource(object: object)?.requestOverlap
    }
    #expect(overlap(nil) == 1 && overlap("1000") == 1 && overlap(1500) == 1)
    #expect(overlap("2/5000") == 2 && overlap("50/1000") == NovelBooks.downloadLanes && overlap("0/1000") == 1)
}
