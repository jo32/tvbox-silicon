import Foundation
import Testing
@testable import TVCore

private func musicSource(_ name: String, enabled: Bool = true) -> LXSource {
    LXSource(id: name, info: LXSourceInfo(name: name, description: "", version: "", author: "", homepage: ""), sources: ["tx": ["128k"]], origin: nil, enabled: enabled)
}

@MainActor private func finish(_ check: MusicSourceCheck) async throws {
    for _ in 0..<500 where check.running { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!check.running)
}

@Test @MainActor func musicSourceCheckListsTheOnesThatFailedAndTheQuickestFirst() async throws {
    let sources = ["slow", "quick", "broken", "silent", "unasked"].map { musicSource($0) }
    let check = MusicSourceCheck()
    check.start(sources, songs: { _ in [:] }) { source, _ in
        switch source.id {
        case "slow": .working(seconds: 5)
        case "quick": .working(seconds: 1)
        case "broken": .failed("HTTP 404")
        case "silent": .timedOut
        default: .skipped
        }
    }
    try await finish(check)
    #expect(check.done == 5 && check.total == 5 && check.finishedAt != nil)
    #expect(check.failing(in: sources).map(\.id) == ["broken", "silent"])
    #expect(check.responding(in: sources).map(\.source.id) == ["quick", "slow"])
    // Offline, or out of requests: nothing is said about the source.
    #expect(check.outcome(sources[4]) == nil)
}

@Test @MainActor func aStoppedMusicSourceCheckKeepsWhatItHas() async throws {
    let sources = [musicSource("a"), musicSource("b")]
    let check = MusicSourceCheck()
    check.start(sources, songs: { _ in [:] }) { _, _ in .failed("down") }
    try await finish(check)
    check.start(sources, songs: { _ in [:] }) { _, _ in try? await Task.sleep(for: .seconds(30)); return .working(seconds: 1) }
    #expect(check.running)
    check.stop()
    #expect(!check.running)
    try await Task.sleep(for: .milliseconds(100))
    #expect(check.failing(in: sources).count == 2)
}

/// Without the song in any of its catalogs (this device is offline, say) a source isn't asked, so it isn't blamed.
@Test func aMusicSourceWithNoSongToAskForIsSkipped() async {
    #expect(await MusicSourceCheck.probe(musicSource("a"), [:]) == .skipped)
}

@Test @MainActor func aMusicSourceCheckThatLearnedNothingSaysSo() async throws {
    // Offline or out of requests: every source is skipped, which is not every source working.
    let sources = ["a", "b"].map { musicSource($0) }
    let check = MusicSourceCheck()
    #expect(check.unchecked(in: sources).count == 2)
    check.start(sources, songs: { _ in [:] }) { _, _ in .skipped }
    try await finish(check)
    #expect(check.finishedAt != nil && check.failing(in: sources).isEmpty && check.unchecked(in: sources).count == 2)
    check.start(sources, songs: { _ in [:] }) { source, _ in source.id == "a" ? .working(seconds: 1) : .skipped }
    try await finish(check)
    #expect(check.unchecked(in: sources).map(\.id) == ["b"])
}

/// One song a working source lacks isn't its failure: the others are asked for too, a song at a time across its catalogs.
@Test func aMusicSourceIsAskedForEverySong() {
    func song(_ id: String, _ platform: MusicPlatform) -> MusicTrack {
        var track = MusicTrack(source: PlaybackHistoryContext(origin: URL(string: "https://example.com")!, sourceKey: "k", sourceName: "s", videoID: id, videoName: id,
                                                              poster: nil, episodeID: id, episodeName: id, episodeFlag: ""), address: id)
        track.ids = [platform: id]
        return track
    }
    let songs: [MusicPlatform: [MusicTrack]] = [.qq: [song("q1", .qq), song("q2", .qq)], .kuwo: [song("k1", .kuwo)]]
    #expect(MusicSourceCheck.questions([.qq, .kuwo], songs).map(\.2) == ["q1", "k1", "q2"])
    #expect(MusicSourceCheck.questions([.netease], songs).isEmpty)
}
