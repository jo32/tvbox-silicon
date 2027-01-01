import Foundation
import Testing
@testable import TVCore

// Downloading a whole book: few chapters at once, a source that signs in, a source that stops answering.

private actor Calls {
    var running = 0, most = 0, asked: [(Int, Bool)] = []
    func start(_ index: Int, _ reading: Bool) { running += 1; most = max(most, running); asked.append((index, reading)) }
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

/// A source that answers with a stand-in the second time mustn't cost the reader the list of chapters (#11391).
@Test func novelKeepsItsChaptersWhenASourceLosesThem() {
    #expect(NovelBooks.lostChapters(1, saved: 7464))
    #expect(!NovelBooks.lostChapters(7000, saved: 7464))
    #expect(!NovelBooks.lostChapters(1, saved: 12))
    #expect(!NovelBooks.lostChapters(1, saved: 0))
}
