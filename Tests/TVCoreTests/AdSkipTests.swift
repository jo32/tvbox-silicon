import Foundation
import Testing
@testable import TVCore

private let origin = URL(string: "https://cdn.film.example/v/abc/index.m3u8")!

/// `count` ten-second segments named `prefix`0000.ts, from `base`.
private func run(_ base: String, prefix: String, count: Int, seconds: Double = 10, discontinuity: Bool = false, extra: [String] = []) -> [String] {
    var lines = discontinuity ? ["#EXT-X-DISCONTINUITY"] : []
    lines += extra
    for index in 0..<count {
        lines += ["#EXTINF:\(seconds),", "\(base)\(prefix)\(String(format: "%04d", index)).ts"]
    }
    return lines
}

private func playlist(_ parts: [[String]], ended: Bool = true) -> String {
    (["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:10", "#EXT-X-MEDIA-SEQUENCE:0"] + parts.flatMap { $0 } + (ended ? ["#EXT-X-ENDLIST"] : [])).joined(separator: "\n")
}

private let film = "https://cdn.film.example/v/abc/"
private let ad = "https://ads.other.example/a/"

@Test func anAdRunFromAnotherHostAtTheStartGoesAway() throws {
    let text = playlist([run(ad, prefix: "ad", count: 2, discontinuity: false), run(film, prefix: "seg", count: 60, discontinuity: true)])
    let result = try #require(AdSkip.clean(text, origin: origin))
    #expect(result.runs == 1)
    #expect(result.seconds == 20)
    #expect(result.host == "ads.other.example")
    #expect(!result.text.contains("ads.other.example"))
    #expect(result.text.components(separatedBy: "seg").count - 1 == 60)
    // The discontinuity that was before the film's first segment, now first of all, is gone.
    #expect(!result.text.contains("#EXT-X-DISCONTINUITY"))
    #expect(result.text.contains("#EXT-X-ENDLIST"))
}

@Test func anAdRunInTheMiddleGoesAndTheFilmKeepsItsJoin() throws {
    let text = playlist([run(film, prefix: "seg", count: 30), run(ad, prefix: "ad", count: 1, seconds: 15, discontinuity: true),
                         run(film, prefix: "seg", count: 30, discontinuity: true)])
    let result = try #require(AdSkip.clean(text, origin: origin))
    #expect(result.runs == 1 && result.seconds == 15)
    #expect(result.text.components(separatedBy: "#EXT-X-DISCONTINUITY").count - 1 == 1)
    #expect(!result.text.contains("/a/ad"))
}

@Test func removingTooMuchLeavesTheWholePlaylist() {
    // Short runs, but together a fifth of the video.
    let text = playlist([run(film, prefix: "seg", count: 20), run(ad, prefix: "ad", count: 2, discontinuity: true),
                         run(film, prefix: "seg", count: 20, discontinuity: true), run(ad, prefix: "ad", count: 3, discontinuity: true),
                         run(film, prefix: "seg", count: 20, discontinuity: true)])
    #expect(AdSkip.clean(text, origin: origin) != nil) // 50 s of 260 s: under the share.
    let heavy = playlist([run(film, prefix: "seg", count: 12), run(ad, prefix: "ad", count: 3, discontinuity: true), run(film, prefix: "seg", count: 12, discontinuity: true), run(ad, prefix: "ad", count: 3, discontinuity: true)])
    #expect(AdSkip.clean(heavy, origin: origin) == nil) // 60 s of 300 s is a fifth.
}

@Test func randomlyNamedFilmSegmentsDoNotLetARepeatedAdWin() throws {
    // 8K playlist shape: every film segment has a fresh random name, so the film must not shatter into one
    // family per segment while the repeated ad (same 6 names, three times) holds more time than any one of
    // them and gets taken for the film. family() now ignores the file name entirely.
    func randomNamed(_ count: Int, discontinuity: Bool) -> [String] {
        var lines = discontinuity ? ["#EXT-X-DISCONTINUITY"] : []
        for index in 0..<count {
            let name = String(format: "%08X", index * 2654435761 % 4294967295)
            lines += ["#EXTINF:3,", "\(film)\(name).ts"]
        }
        return lines
    }
    let adDir = "https://cdn.film.example/20261009/"
    let text = playlist([run(adDir, prefix: "a", count: 6, seconds: 2.9333),
                         randomNamed(320, discontinuity: true),
                         run(adDir, prefix: "a", count: 6, seconds: 2.9333, discontinuity: true),
                         randomNamed(320, discontinuity: true),
                         run(adDir, prefix: "a", count: 6, seconds: 2.9333, discontinuity: true),
                         randomNamed(323, discontinuity: true)])
    let (result, segments) = try cut(text)
    #expect(segments == 18 && result.runs == 3)
    #expect(!result.text.contains("/20261009/"))
}

// The shapes of four playlists captured from live sources (#1394): the film from one folder, the same short ad from
// another at the start and at every break, each part after a discontinuity.
private let aes = "#EXT-X-KEY:METHOD=AES-128,URI=\"https://cdn.film.example/v/abc/key.key\",IV=0x00000000000000000000000000000000"
private let plain = "#EXT-X-KEY:METHOD=NONE"
private let intro = "https://cdn.film.example/20261116/df50c5905e2cbc7e/"
private let breakAd = "https://cdn.film.example/20261116/625264b24905f8e9/"

/// A film part of `count` segments that is split by discontinuities of its own every `piece` segments, its key set once.
private func part(_ count: Int, seconds: Double, key: String?, piece: Int = .max) -> [String] {
    var lines: [String] = []
    var left = count
    while left > 0 {
        let size = min(piece, left)
        lines += run(film, prefix: "seg", count: size, seconds: seconds, discontinuity: true, extra: left == count ? (key.map { [$0] } ?? []) : [])
        left -= size
    }
    return lines
}

private func cut(_ text: String) throws -> (result: AdSkip.Result, segments: Int) {
    let result = try #require(AdSkip.clean(text, origin: origin))
    let before = text.components(separatedBy: "\n").filter { !$0.hasPrefix("#") }.count
    let after = result.text.components(separatedBy: "\n").filter { !$0.isEmpty && !$0.hasPrefix("#") }.count
    return (result, before - after)
}

@Test func theSameUnencryptedAdAtEveryBreakOfAnEncryptedFilmGoes() throws {
    // "A": an intro, then six breaks of one ad, each marked METHOD=NONE; the film sets its AES key again after each.
    var parts = [run(intro, prefix: "seg_k8bord_", count: 4, seconds: 3.7575, extra: [plain]), part(154, seconds: 6, key: aes)]
    for count in [195, 153, 161, 194, 161, 160] {
        parts += [run(breakAd, prefix: "seg_t7_", count: 4, seconds: 3.7425, discontinuity: true, extra: [plain]), part(count, seconds: 6, key: aes)]
    }
    let text = playlist(parts)
    let (result, segments) = try cut(text)
    #expect(segments == 28 && result.runs == 7)
    #expect(abs(result.seconds - 104.85) < 0.01)
    #expect(!result.text.contains("/20261116/"))
    // The film's own key is there before every part of it, as it was.
    #expect(result.text.components(separatedBy: aes).count == text.components(separatedBy: aes).count)
    #expect(result.text.components(separatedBy: plain).count - 1 == 1) // the header's, before the first film key
}

@Test func anAdsKeyIsCarriedAcrossARemovedRun() throws {
    // The film after the ad doesn't set its key again, so it plays with the ad's METHOD=NONE. The old
    // code left the whole playlist alone rather than change that; the key is now carried across the
    // removed run instead, so the ad goes and every kept segment plays with exactly the key it had.
    let text = playlist([part(60, seconds: 6, key: aes), run(ad, prefix: "ad", count: 2, discontinuity: true, extra: [plain]), part(60, seconds: 6, key: nil)])
    let (result, segments) = try cut(text)
    #expect(segments == 2 && result.runs == 1 && abs(result.seconds - 20) < 0.01)
    #expect(!result.text.contains("/a/ad"))
    // The second film part still plays with METHOD=NONE, as it did: the carried key sits right before it.
    let lines = result.text.components(separatedBy: "\n")
    #expect(lines.filter { $0 == plain }.count == 1 && lines.filter { $0 == aes }.count == 1)
    #expect((lines.firstIndex(of: plain) ?? 0) > (lines.firstIndex(of: aes) ?? 0))
}

@Test func aPlainFilmWithNoAdsIsLeftAlone() {
    // The same film folder with no ad runs: discontinuities of its own are not a reason to cut anything.
    let filmPath = "https://cdn.film.example/20240710/IcgBUeaq/2000kb/hls/"
    let split = playlist([run(filmPath, prefix: "seg", count: 60, seconds: 3),
                          run(filmPath, prefix: "seg", count: 60, seconds: 3, discontinuity: true)])
    #expect(AdSkip.clean(split, origin: origin) == nil)
    let single = playlist([run(filmPath, prefix: "seg", count: 120, seconds: 3)])
    #expect(AdSkip.clean(single, origin: origin) == nil)
}

@Test func aMixedRunHoldingFilmSegmentsIsKeptWhole() throws {
    // The middle run is mostly another family, but one of its segments is the film's: cutting the
    // run would remove that film segment with the ad, so the whole run stays. A later pure ad run
    // still goes.
    let mixed = run(ad, prefix: "mixad", count: 3, discontinuity: true) + run(film, prefix: "keep", count: 1)
    let text = playlist([run(film, prefix: "seg", count: 30), mixed,
                         run(film, prefix: "seg", count: 30, discontinuity: true),
                         run(ad, prefix: "puread", count: 2, discontinuity: true),
                         run(film, prefix: "seg", count: 30, discontinuity: true)])
    let result = try #require(AdSkip.clean(text, origin: origin))
    #expect(result.runs == 1 && result.seconds == 20)
    #expect(result.text.contains("keep0000.ts"))
    #expect(result.text.contains("mixad0000.ts"))
    #expect(!result.text.contains("puread"))
    // With no pure ad run beside it, nothing is cut at all.
    let onlyMixed = playlist([run(film, prefix: "seg", count: 30), mixed,
                              run(film, prefix: "seg", count: 30, discontinuity: true)])
    #expect(AdSkip.clean(onlyMixed, origin: origin) == nil)
}
