import Foundation
import Testing
@testable import TVCore

private func rankingLine(_ name: String, _ address: String) -> Channel {
    Channel(name: name, group: "TV", url: URL(string: address)!)
}

@Test func linesSortByTheirMeasuredResponseTime() {
    let lines = ["slow", "unknown", "dead", "quick", "other"].map { rankingLine($0, "https://live.example/\($0)") }
    let results: [String: ChannelProbe.Result] = ["slow": .answered(milliseconds: 380), "dead": .failed, "quick": .answered(milliseconds: 90)]
    #expect(LiveLineRanking.sortedIndices(lines) { results[$0.lastPathComponent] } == [3, 0, 1, 4, 2])
    // Nothing measured: the playlist's order.
    #expect(LiveLineRanking.sortedIndices(lines) { _ in nil } == [0, 1, 2, 3, 4])
    #expect(LiveLineRanking.sortedIndices([]) { _ in nil }.isEmpty)
}

/// Sorting on, a line chosen or locked, sorting off, then the lines' addresses renewed (#5516): the position saved is the
/// playlist's, so the same line opens, not the one that stands where the chosen one stood in the sorted list.
@Test func aLineRememberedWhileSortedIsTheSameLineOnceUnsorted() throws {
    let suite = "live-line-sorted-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let scope = LiveLineMemory.scope(sourceID: "iptv", group: "TV", name: "News")
    let playlist = [rankingLine("a", "https://a.example/1"), rankingLine("b", "https://b.example/2")]
    let renewed = [rankingLine("a", "https://a.example/new-1"), rankingLine("b", "https://b.example/new-2")]
    // B answers sooner, so it is listed first.
    let order = LiveLineRanking.sortedIndices(playlist) { $0.host() == "b.example" ? .answered(milliseconds: 80) : .answered(milliseconds: 900) }
    #expect(order == [1, 0])
    LiveLineMemory.remember(order[0], of: playlist, scope: scope, defaults: defaults)
    #expect(LiveLineMemory.startIndex(for: scope, lines: playlist, defaults: defaults) == 1)
    #expect(LiveLineMemory.startIndex(for: scope, lines: renewed, defaults: defaults) == 1)
    // Still sorted, with new addresses: the same line, wherever it stands now.
    #expect(LiveLineMemory.startIndex(for: scope, lines: renewed, defaults: defaults).flatMap { order.firstIndex(of: $0) } == 0)
    LiveLineMemory.clear(scope, defaults: defaults)
    #expect(LiveLineMemory.lock(order[0], of: playlist, scope: scope, defaults: defaults))
    #expect(LiveLineMemory.startIndex(for: scope, lines: renewed, defaults: defaults) == 1)
}

@Test func liveLineRankingOrdersByMeasuredSpeedAndKeepsTies() {
    let lines = [rankingLine("a", "https://a.example/1.flv"), rankingLine("b", "https://b.example/2.m3u8"),
                 rankingLine("c", "https://c.example/3.m3u8"), rankingLine("d", "https://d.example/4.m3u8"),
                 rankingLine("e", "https://e.example/5.m3u8")]
    let speeds: [String: ChannelProbe.Speed] = ["a.example": .failed, "b.example": .slow, "c.example": .fast,
                                                "d.example": .fair, "e.example": .fast]
    let speed: (URL) -> ChannelProbe.Speed? = { url in url.host.flatMap { speeds[$0] } }
    #expect(LiveLineRanking.ordered(lines, speed: speed).map(\.name) == ["c", "e", "d", "b", "a"])
    #expect(LiveLineRanking.preferredIndex(lines, speed: speed) == 2)
    #expect(LiveLineRanking.orderedIndices([0, 1, 2, 3, 4], lines: lines, speed: speed).first == 2)
    // Equal speeds keep the playlist's order.
    #expect(LiveLineRanking.ordered(lines, speed: { _ in .fair }).map(\.name) == ["a", "b", "c", "d", "e"])
    // Nothing measured: every line counts the same, so the first line is picked.
    #expect(LiveLineRanking.ordered(lines, speed: { _ in nil }).map(\.name) == ["a", "b", "c", "d", "e"])
    #expect(LiveLineRanking.preferredIndex(lines, speed: { _ in nil }) == 0)
    // Ranks themselves: fast < fair < slow < unmeasured < failed.
    #expect(LiveLineRanking.rank(ChannelProbe.Speed.fast) < LiveLineRanking.rank(ChannelProbe.Speed.fair))
    #expect(LiveLineRanking.rank(ChannelProbe.Speed.fair) < LiveLineRanking.rank(ChannelProbe.Speed.slow))
    #expect(LiveLineRanking.rank(ChannelProbe.Speed.slow) < LiveLineRanking.rank(nil))
    #expect(LiveLineRanking.rank(nil) < LiveLineRanking.rank(ChannelProbe.Speed.failed))
    // Every line failed: there is no line to prefer. Empty list: nil too.
    #expect(LiveLineRanking.preferredIndex(lines, speed: { _ in .failed }) == nil)
    #expect(LiveLineRanking.preferredIndex([], speed: { _ in .fast }) == nil)
}

@Test func channelProbeKeepsASyncSpeedSnapshotForThePlayer() async {
    let probe = ChannelProbe(fetch: { request in
        if request.url?.host == "bad.example" { throw URLError(.cannotConnectToHost) }
        return 200
    })
    let good = URL(string: "https://good.example/live.m3u8")!
    let bad = URL(string: "https://bad.example/live.m3u8")!
    let unknown = URL(string: "https://unknown.example/live.m3u8")!
    // Before any probe nothing is known.
    #expect(probe.cachedSpeed(good) == nil)
    _ = await probe.probe(good)
    _ = await probe.probe(bad)
    // The snapshot is read synchronously, without awaiting the actor.
    #expect(probe.cachedSpeed(good) != nil)
    #expect(probe.cachedSpeed(good) != ChannelProbe.Speed.failed)
    #expect(probe.cachedSpeed(bad) == ChannelProbe.Speed.failed)
    #expect(probe.cachedSpeed(unknown) == nil)
    // The snapshot ranks the good line ahead of the bad one.
    let lines = [rankingLine("bad", bad.absoluteString), rankingLine("good", good.absoluteString)]
    #expect(LiveLineRanking.preferredIndex(lines, speed: { probe.cachedSpeed($0) }) == 1)
}

@Test func aReplayTakesNoPartInTheSpeedChoice() {
    let lines = [rankingLine("a", "https://a.example/replay.flv"), rankingLine("b", "https://b.example/replay.m3u8"),
                 rankingLine("c", "https://c.example/replay.m3u8")]
    let fastLast: (URL) -> ChannelProbe.Speed? = { url in
        switch url.host() {
        case "c.example": return .fast
        case "a.example": return .failed
        default: return nil
        }
    }
    // Live: the fastest measured line opens, and a fallback tries it before the others.
    #expect(LiveLineRanking.startIndex(remembered: nil, lines: lines, replay: false, speed: fastLast) == 2)
    #expect(LiveLineRanking.fallbackOrder([0, 1, 2], lines: lines, replay: false, speed: fastLast) == [2, 1, 0])
    // A replay: its first line, then the playlist's order, and the speeds are never even asked.
    var asked = 0
    let counting: (URL) -> ChannelProbe.Speed? = { asked += 1; return fastLast($0) }
    #expect(LiveLineRanking.startIndex(remembered: nil, lines: lines, replay: true, speed: counting) == 0)
    #expect(LiveLineRanking.fallbackOrder([1, 2, 0], lines: lines, replay: true, speed: counting) == [1, 2, 0])
    #expect(asked == 0)
    // A remembered line wins either way.
    #expect(LiveLineRanking.startIndex(remembered: 1, lines: lines, replay: false, speed: fastLast) == 1)
    #expect(LiveLineRanking.startIndex(remembered: 1, lines: lines, replay: true, speed: counting) == 1)
}

@Test func liveLineRankingSamplesOnceAndPreservesCircularTies() {
    let lines = (0..<3).map { rankingLine("TV", "https://example.org/\($0)") }
    var reads = 0
    let order = LiveLineRanking.fallbackOrder([2, 0], lines: lines, replay: false) { _ in
        reads += 1
        return .fast
    }
    #expect(order == [2, 0])
    #expect(reads == 2)
}

@Test func liveLineSwitchIgnoresPreviousFrameWhilePlaying() {
    var display = PictureReadiness()
    display.displayChanged(true)
    display.reset()
    display.displayChanged(true)
    var check = LiveLineMemory.PlayCheck()
    let attempt = UUID()
    #expect(!display.shouldReveal(itemReady: true, pendingResume: false, checkingPicture: false, repackagingSegments: false))
    #expect(check.note(.playing, line: 1, attempt: attempt) == false)
    display.displayChanged(false)
    display.displayChanged(true)
    #expect(display.hasFreshFrame && check.note(.picture, line: 1, attempt: attempt))
}

@Test func liveLineLabelShowsHostAndKnownSpeedOnly() {
    let url = URL(string: "https://cdn.example.com/live/index.m3u8?token=secret")!
    #expect(LiveLineLabel.text(index: 1, url: url, milliseconds: 320).contains("cdn.example.com"))
    #expect(LiveLineLabel.text(index: 1, url: url, milliseconds: 320).contains("320 ms"))
    #expect(!LiveLineLabel.text(index: 1, url: url, milliseconds: nil).contains("secret"))
    #expect(!LiveLineLabel.text(index: 0, url: url, milliseconds: nil).contains("ms"))
    // The picture and the playlist say more than the host.
    #expect(LiveLineLabel.text(index: 1, quality: "4K", playlist: "My TV", url: url, milliseconds: 90).hasSuffix("4K · My TV · 90 ms"))
    #expect(!LiveLineLabel.text(index: 1, quality: "4K", url: url, milliseconds: nil).contains("cdn"))
}

@Test func sortedLinesOpenOnTheQuickestUnlessTheViewerChose() {
    func kept(_ source: LiveLineMemory.Source, locked: Bool = false) -> LiveLineMemory.Remembered {
        LiveLineMemory.Remembered(url: "https://live.example/slow", index: 0, source: source, locked: locked)
    }
    // #9991: the line that merely played last time gives way once lines are sorted and one has answered.
    #expect(!LiveLineRanking.keepsRemembered(kept(.automatic), sorts: true, measured: true))
    // The viewer's own choice and a locked line stay.
    #expect(LiveLineRanking.keepsRemembered(kept(.manual), sorts: true, measured: true))
    #expect(LiveLineRanking.keepsRemembered(kept(.automatic, locked: true), sorts: true, measured: true))
    // Nothing measured, or sorting off: as before.
    #expect(LiveLineRanking.keepsRemembered(kept(.automatic), sorts: true, measured: false))
    #expect(LiveLineRanking.keepsRemembered(kept(.automatic), sorts: false, measured: true))
    #expect(LiveLineRanking.keepsRemembered(nil, sorts: true, measured: true))
}
