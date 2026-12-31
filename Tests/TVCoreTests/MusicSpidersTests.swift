import Foundation
import Testing
@testable import TVCore

private let origin = URL(string: "https://sub.example/config.json")!

private func site(_ key: String, _ name: String) -> Site { Site(key: key, name: name, type: 3, api: "./\(key).js", raw: [:]) }

private func scratchDefaults() -> UserDefaults {
    let name = "MusicSpidersTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

// The report: one spider file was music as "明明音乐-映匣.js" and video as "Mingming.js". A mark decides, whatever the name.
@Test func aMarkDecidesWhatASourceIsWhateverItsName() {
    let defaults = scratchDefaults()
    let named = site("mm1", "明明音乐-映匣"), plain = site("mm2", "Mingming")
    #expect(SourceMediaKinds.kind(named, origin: origin, defaults: defaults) == .automatic)
    SourceMediaKinds.set(.music, for: plain, origin: origin, defaults: defaults)
    SourceMediaKinds.set(.video, for: named, origin: origin, defaults: defaults)
    #expect(SourceMediaKinds.kind(plain, origin: origin, defaults: defaults) == .music)
    #expect(SourceMediaKinds.kind(named, origin: origin, defaults: defaults) == .video)
    // Back to automatic forgets the mark.
    SourceMediaKinds.set(.automatic, for: plain, origin: origin, defaults: defaults)
    #expect(SourceMediaKinds.all(defaults: defaults).count == 1)
    // Another subscription's source with the same key is another source.
    #expect(SourceMediaKinds.kind(named, origin: URL(string: "https://other.example/")!, defaults: defaults) == .automatic)
}

// #6891: marked music sources follow the viewer's arranged order; unarranged ones keep subscription order after it.
@Test func markedMusicSourcesFollowTheArrangedOrder() {
    let defaults = scratchDefaults()
    let ids = ["a", "b", "c", "d"]
    #expect(SourceMediaKinds.ordered(ids, id: { $0 }, defaults: defaults) == ids)
    SourceMediaKinds.setOrder(["c", "a"], defaults: defaults)
    #expect(SourceMediaKinds.order(defaults: defaults) == ["c", "a"])
    #expect(SourceMediaKinds.ordered(ids, id: { $0 }, defaults: defaults) == ["c", "a", "b", "d"])
}

@Test func aSpiderMatchNeedsTheTitleAndAnArtist() {
    let catalog = MusicTrack(platform: .qq, songID: "q1", title: "晴天", artists: ["周杰伦"], duration: 269)
    let same = MusicTrack(platform: .spider, songID: "x", title: "晴天", artists: ["周杰伦", "林俊杰"])
    let other = MusicTrack(platform: .spider, songID: "y", title: "晴天", artists: ["别人"])
    let live = MusicTrack(platform: .spider, songID: "z", title: "晴天 (Live)", artists: ["周杰伦"])
    #expect(MusicMatching.sameSong(catalog, same))
    #expect(!MusicMatching.sameSong(catalog, other))
    #expect(!MusicMatching.sameSong(catalog, live))
}

// #10998: a source naming the song in Traditional characters still auto-matches the Simplified catalog entry.
@Test func aTraditionalTitleMatchesItsSimplifiedCatalogEntry() {
    let traditional = MusicTrack(platform: .spider, songID: "t", title: "愛情轉移", artists: ["陳奕迅"])
    let simplified = MusicTrack(platform: .qq, songID: "q2", title: "爱情转移", artists: ["陈奕迅"], duration: 262)
    #expect(MusicMatching.sameSong(traditional, simplified))
}
