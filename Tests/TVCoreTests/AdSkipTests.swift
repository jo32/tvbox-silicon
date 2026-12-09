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

/// Playlists that are not cut, each for its own reason.
@Test(arguments: [
    ("live", playlist([run(ad, prefix: "ad", count: 2), run(film, prefix: "seg", count: 40, discontinuity: true)], ended: false)),
    ("master", "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\nlow.m3u8\n#EXT-X-ENDLIST\n"),
    // Ten minutes from elsewhere is not an ad.
    ("long foreign run", playlist([run(film, prefix: "seg", count: 100), run(ad, prefix: "ad", count: 70, discontinuity: true),
                                   run(film, prefix: "seg", count: 100, discontinuity: true)])),
    ("short video", playlist([run(ad, prefix: "ad", count: 1), run(film, prefix: "seg", count: 10, discontinuity: true)])),
    ("run with its own key", playlist([run(film, prefix: "seg", count: 50),
                                       run(ad, prefix: "ad", count: 1, discontinuity: true, extra: ["#EXT-X-KEY:METHOD=AES-128,URI=\"https://ads.other.example/k\""]),
                                       run(film, prefix: "seg", count: 20, discontinuity: true)])),
])
func playlistsLeftAlone(_ reason: String, _ text: String) {
    #expect(AdSkip.clean(text, origin: origin) == nil, "\(reason)")
}

/// Another folder on the film's host, and a relative address pointing there, are a run of their own.
@Test(arguments: ["https://cdn.film.example/promo/", "../promo/"])
func anotherFolderIsARunWhereverItIsNamed(_ promo: String) {
    let base = promo.hasPrefix("..") ? "" : film
    let text = playlist([run(base, prefix: "seg", count: 50), run(promo, prefix: "p", count: 2, discontinuity: true), run(base, prefix: "seg", count: 20, discontinuity: true)])
    #expect(AdSkip.clean(text, origin: origin)?.runs == 1)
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

@Test func theSameAdIsStillCutFromAShortFilm() throws {
    // The Z2 ad (the same 9-segment block at the start and in the middle) in a short film:
    // 51.5 s of ads in a 503 s video is 10.2%, just over the old 10% share, so it was left in whole.
    let ad = "https://cdn.film.example/20261009/RCP0FQBQ/9622kb/hls/"
    let text = playlist([run(ad, prefix: "a", count: 9, seconds: 2.8622),
                         run(film, prefix: "seg", count: 52, seconds: 3, discontinuity: true),
                         run(ad, prefix: "a", count: 9, seconds: 2.8622, discontinuity: true),
                         run(film, prefix: "seg", count: 99, seconds: 3, discontinuity: true)])
    let (result, segments) = try cut(text)
    #expect(segments == 18 && result.runs == 2)
    #expect(!result.text.contains("RCP0FQBQ"))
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

@Test func fingerprintAdsWithoutAnyDiscontinuityAreCutByFamilyChange() throws {
    // iQIYI-style: 5 fingerprint segments from /stream/ in the middle, 0 discontinuity tags in the whole file.
    // Runs are split where the family changes, and the same guards decide.
    let stream = "https://cdn.film.example/stream/"
    var lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:10", "#EXT-X-MEDIA-SEQUENCE:0"]
    for index in 0..<60 { lines += ["#EXTINF:3,", "\(film)seg\(String(format: "%04d", index)).ts"] }
    for index in 0..<4 { lines += ["#EXTINF:4.0,", "\(stream)f\(index).ts"] }
    lines += ["#EXTINF:1.566667,", "\(stream)f4.ts"]
    for index in 60..<120 { lines += ["#EXTINF:3,", "\(film)seg\(String(format: "%04d", index)).ts"] }
    lines += ["#EXT-X-ENDLIST"]
    let text = lines.joined(separator: "\n")
    let (result, segments) = try cut(text)
    #expect(segments == 5 && result.runs == 1)
    #expect(abs(result.seconds - 17.566667) < 0.01)
    #expect(!result.text.contains("/stream/"))
}

@Test func hashNamedSegmentsOfOneFolderAreOneFamily() throws {
    func hashed(_ count: Int, _ discontinuity: Bool) -> [String] {
        var lines = discontinuity ? ["#EXT-X-DISCONTINUITY"] : []
        for index in 0..<count { lines += ["#EXTINF:10,", "\(film)\(String(index * 7919 + 1048576, radix: 16)).ts"] }
        return lines
    }
    let text = playlist([hashed(30, false), run(ad, prefix: "ad", count: 1, discontinuity: true), hashed(30, true)])
    #expect(try #require(AdSkip.clean(text, origin: origin)).runs == 1)
}

@Test func theCleanedPlaylistKeepsItsHeaderAndSegmentOrder() throws {
    let text = playlist([run(ad, prefix: "ad", count: 1), run(film, prefix: "seg", count: 30, discontinuity: true)])
    let result = try #require(AdSkip.clean(text, origin: origin))
    let lines = result.text.components(separatedBy: "\n")
    #expect(lines.prefix(4) == ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:10", "#EXT-X-MEDIA-SEQUENCE:0"])
    let segments = lines.filter { $0.hasSuffix(".ts") }
    #expect(segments == segments.sorted() && segments.count == 30)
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

@Test func aFilmSplitByItsOwnDiscontinuitiesLosesOnlyItsAds() throws {
    // "X1": 131 discontinuities, most of them inside the film; five ads.
    var parts = [run(intro, prefix: "seg_k8bord_", count: 4, seconds: 3.7575, extra: [plain]), part(250, seconds: 3, key: aes, piece: 10)]
    for count in [256, 212, 255, 249] {
        parts += [run(breakAd, prefix: "seg_t7_", count: 4, seconds: 3.7425, discontinuity: true, extra: [plain]), part(count, seconds: 3, key: aes, piece: 10)]
    }
    let (result, segments) = try cut(playlist(parts))
    #expect(segments == 20 && result.runs == 5)
    #expect(abs(result.seconds - 74.91) < 0.01)
}

@Test func anUnencryptedIntroAndBreakGoFromAPlainFilm() throws {
    // "Y2": one intro and no keys after the header's.
    let y2 = playlist([run("https://cdn.film.example/20261117/5jnnmlLG/870kb/hls/", prefix: "a", count: 9, seconds: 2.8967, extra: [plain]),
                       run(film, prefix: "seg", count: 119, seconds: 2.9866, discontinuity: true)])
    let first = try cut(y2)
    #expect(first.segments == 9 && abs(first.result.seconds - 26.07) < 0.01)
    // "Z2": the same ad at the start and in the middle, METHOD=NONE set again on every part.
    let ad = "https://cdn.film.example/20261009/RCP0FQBQ/9622kb/hls/"
    let z2 = playlist([run(ad, prefix: "a", count: 9, seconds: 2.8622, extra: [plain]), part(2053, seconds: 3, key: plain),
                       run(ad, prefix: "a", count: 9, seconds: 2.8622, discontinuity: true, extra: [plain]), part(913, seconds: 3, key: plain)])
    let second = try cut(z2)
    #expect(second.segments == 18 && second.result.runs == 2)
    #expect(!second.result.text.contains("RCP0FQBQ"))
}

@Test func anAdsKeyStaysWhenTheFilmAfterItReliesOnIt() {
    // The film after the ad doesn't set its key again, so it plays with the ad's: cutting the ad would change it.
    let text = playlist([part(60, seconds: 6, key: aes), run(ad, prefix: "ad", count: 2, discontinuity: true, extra: [plain]), part(60, seconds: 6, key: nil)])
    #expect(AdSkip.clean(text, origin: origin) == nil)
}

@Test func manyDifferentShortRunsAreNotAds() {
    // Five different short runs, each from its own folder, look more like clips of the video than like an ad.
    var parts = [run(film, prefix: "seg", count: 40)]
    for index in 0..<5 {
        parts += [run("https://cdn.film.example/clip\(index)/", prefix: "c", count: 1, discontinuity: true), run(film, prefix: "seg", count: 40, discontinuity: true)]
    }
    #expect(AdSkip.clean(playlist(parts), origin: origin) == nil)
    // The same ad five times is one ad.
    var repeated = [run(film, prefix: "seg", count: 40)]
    for _ in 0..<5 { repeated += [run(ad, prefix: "ad", count: 1, discontinuity: true), run(film, prefix: "seg", count: 40, discontinuity: true)] }
    #expect(AdSkip.clean(playlist(repeated), origin: origin)?.runs == 5)
}

@Test func bainennjiaowaFixedAdAtEveryBreakGoes() throws {
    // 白嫩娇娃, measured 2026-12-09 from three real videos (204 s / 1020 s / 3082 s): the same ad block at
    // the start, in the middle and at the end — 6 segments, 17.6 s each, from /20261119/eklZ2YH9/1000kb/hls/,
    // on the same host as the film (/20240710/IcgBUeaq/2000kb/hls/) but another folder, each run after a
    // discontinuity (4 in the file). The film time is scaled to the middle video's share so the 15% guard holds:
    // the 204 s video carries the same 52.8 s of ads, 25.9% of it, and the guard leaves it whole.
    let ad = "https://cdn.film.example/20261119/eklZ2YH9/1000kb/hls/"
    let filmPath = "https://cdn.film.example/20240710/IcgBUeaq/2000kb/hls/"
    let text = playlist([run(ad, prefix: "a", count: 6, seconds: 2.9333),
                         run(filmPath, prefix: "seg", count: 70, seconds: 3, discontinuity: true),
                         run(ad, prefix: "a", count: 6, seconds: 2.9333, discontinuity: true),
                         run(filmPath, prefix: "seg", count: 50, seconds: 3, discontinuity: true),
                         run(ad, prefix: "a", count: 6, seconds: 2.9333, discontinuity: true)])
    let (result, segments) = try cut(text)
    #expect(segments == 18 && result.runs == 3)
    #expect(abs(result.seconds - 52.8) < 0.01)
    #expect(result.host == "cdn.film.example")
    #expect(!result.text.contains("eklZ2YH9"))
    #expect(result.text.components(separatedBy: "seg").count - 1 == 120)
    #expect(result.text.components(separatedBy: "#EXT-X-DISCONTINUITY").count - 1 == 1)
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

// The five measured videos behind the keyword list (弟大勿勃, 2026-12-10): each ad block is built from the
// sample's real folder, host and segment counts, its measured seconds per segment, and a film scaled down so
// the 15% share guard still holds. The ad runs are the regression-critical part and are kept exact.
@Test func didawuboMILK264KeywordAdGoes() throws {
    // MILK264 (1211617): 18 segments, 51.5 s, 9 at the start and 9 in the middle, from
    // 2609.lbsl2026.com/20261009/RCP0FQBQ/9622kb/hls — 澳门新葡京 160999.COM.
    let ad = "https://2609.lbsl2026.com/20261009/RCP0FQBQ/9622kb/hls/"
    let filmPath = "https://2609.lbsl2026.com/20261118/xwXJ5w0r/3375kb/hls/"
    let text = playlist([run(ad, prefix: "a", count: 9, seconds: 2.8611),
                         run(filmPath, prefix: "seg", count: 300, seconds: 3, discontinuity: true),
                         run(ad, prefix: "a", count: 9, seconds: 2.8611, discontinuity: true),
                         run(filmPath, prefix: "seg", count: 300, seconds: 3, discontinuity: true)])
    let (result, segments) = try cut(text)
    #expect(segments == 18 && result.runs == 2)
    #expect(abs(result.seconds - 51.5) < 0.01)
    #expect(!result.text.contains("RCP0FQBQ") && !result.text.contains("9622kb"))
    #expect(result.text.components(separatedBy: "\n").filter { $0.hasSuffix(".ts") }.count == 600)
}

@Test func didawuboSOAV116KeywordAdGoes() throws {
    // SOAV116 (1211575): the same ad shape as MILK264 on another host — 18 segments, 51.5 s, 9 at the start
    // and 9 in the middle, from 2609.dadi2026.com/20261009/RCP0FQBQ/9622kb/hls.
    let ad = "https://2609.dadi2026.com/20261009/RCP0FQBQ/9622kb/hls/"
    let filmPath = "https://2609.dadi2026.com/20261119/qZkHY5Qc/1500kb/hls/"
    let text = playlist([run(ad, prefix: "a", count: 9, seconds: 2.8611),
                         run(filmPath, prefix: "seg", count: 300, seconds: 3, discontinuity: true),
                         run(ad, prefix: "a", count: 9, seconds: 2.8611, discontinuity: true),
                         run(filmPath, prefix: "seg", count: 300, seconds: 3, discontinuity: true)])
    let (result, segments) = try cut(text)
    #expect(segments == 18 && result.runs == 2)
    #expect(abs(result.seconds - 51.5) < 0.01)
    #expect(!result.text.contains("RCP0FQBQ") && !result.text.contains("9622kb"))
    #expect(result.text.components(separatedBy: "\n").filter { $0.hasSuffix(".ts") }.count == 600)
}

@Test func didawuboPPPE336KeywordAdGoes() throws {
    // PPPE336 (1211579): 14 segments, 39.1 s, 7 at the start and 7 at the end, from dpew.erlgnf.com — PG 游戏
    // 633634.com. The first block's folder hash (Oa86MFPa) is not in the list; the host rule catches it.
    let adStart = "https://dpew.erlgnf.com/20261201/Oa86MFPa/2000kb/hls/"
    let adEnd = "https://dpew.erlgnf.com/20260924/C7bAbClC/2000kb/hls/"
    let filmPath = "https://gazbe.gmttj.com/a3/20261119/DZ4t40hS/2000kb/hls/"
    let text = playlist([run(adStart, prefix: "a", count: 7, seconds: 2.8571),
                         run(filmPath, prefix: "seg", count: 500, seconds: 3, discontinuity: true),
                         run(adEnd, prefix: "a", count: 7, seconds: 2.7286, discontinuity: true)])
    let (result, segments) = try cut(text)
    #expect(segments == 14 && result.runs == 2)
    #expect(abs(result.seconds - 39.1) < 0.01)
    #expect(!result.text.contains("erlgnf.com"))
    #expect(result.text.components(separatedBy: "\n").filter { $0.hasSuffix(".ts") }.count == 500)
}

@Test func didawuboMIKR130KeywordAdGoes() throws {
    // MIKR130 (1184746, 东方色文化): 14 segments, 38.3 s, 7 at the start and 7 at the end, from
    // dpew.erlgnf.com — 澳门新葡京 933934.COM plus PG 游戏. Same host rule as PPPE336.
    let adStart = "https://dpew.erlgnf.com/20261021/R4JPx0Qg/2000kb/hls/"
    let adEnd = "https://dpew.erlgnf.com/20260924/C7bAbClC/2000kb/hls/"
    let filmPath = "https://gazbe.gmttj.com/a3/20261119/9OBeDsac/2000kb/hls/"
    let text = playlist([run(adStart, prefix: "a", count: 7, seconds: 2.7429),
                         run(filmPath, prefix: "seg", count: 500, seconds: 3, discontinuity: true),
                         run(adEnd, prefix: "a", count: 7, seconds: 2.7286, discontinuity: true)])
    let (result, segments) = try cut(text)
    #expect(segments == 14 && result.runs == 2)
    #expect(abs(result.seconds - 38.3) < 0.01)
    #expect(!result.text.contains("erlgnf.com"))
    #expect(result.text.components(separatedBy: "\n").filter { $0.hasSuffix(".ts") }.count == 500)
}

@Test func didawubo1211633StructuralAdGoes() throws {
    // 1211633 (蜜桃影像 AV 女優面試): 8 segments, 29.1 s, 4 at the start and 4 at the end, from
    // jpxm3u8.com/20261209/<16-hex>/seg_k5uqhu_*.jpg — 美狮美高梅 www.3334.pl. The ad addresses are relative
    // lines in the playlist, which is what the date/hash/seg_ pattern matches; the film's own addresses are
    // absolute URLs on jpts1.top and do not match it.
    func relativeAd(_ dir: String, _ seconds: Double, discontinuity: Bool) -> [String] {
        var lines = discontinuity ? ["#EXT-X-DISCONTINUITY"] : []
        for index in 0..<4 {
            lines += ["#EXTINF:\(seconds),", "\(dir)/seg_k5uqhu_\(String(format: "%05d", index)).jpg"]
        }
        return lines
    }
    let filmPath = "https://jpts1.top/20261118/93ccc210a615bf46/"
    let text = playlist([relativeAd("/20261209/dec4c55fc9f499ae", 3.75, discontinuity: false),
                         run(filmPath, prefix: "seg", count: 120, seconds: 3, discontinuity: true),
                         relativeAd("/20261209/16dcf0e771be085f", 3.525, discontinuity: true)])
    let (result, segments) = try cut(text)
    #expect(segments == 8 && result.runs == 2)
    #expect(abs(result.seconds - 29.1) < 0.01)
    #expect(!result.text.contains("seg_k5uqhu"))
    #expect(!result.text.contains("dec4c55fc9f499ae") && !result.text.contains("16dcf0e771be085f"))
    #expect(result.text.components(separatedBy: "\n").filter { $0.hasSuffix(".ts") }.count == 120)
}

@Test func keywordMarkersMatchAdLinesAndNotFilmLines() {
    // The markers, checked against the raw address lines of the five videos: every ad line hits, no film
    // line does. The structural pattern only matches the relative line as written — resolving it to an
    // absolute URL first drops the anchor, which is exactly how 1211633's eight segments were missed once.
    #expect(AdSkip.matchesKeyword("https://2609.lbsl2026.com/20261009/RCP0FQBQ/9622kb/hls/lNyGCaVC.ts"))
    #expect(AdSkip.matchesKeyword("https://dpew.erlgnf.com/20261201/Oa86MFPa/2000kb/hls/ogfuVAzH.ts"))
    #expect(AdSkip.matchesKeyword("https://dpew.erlgnf.com/20260924/C7bAbClC/2000kb/hls/ogfuVAzH.ts"))
    #expect(AdSkip.matchesKeyword("/20261209/dec4c55fc9f499ae/seg_k5uqhu_00000.jpg"))
    #expect(!AdSkip.matchesKeyword("https://jpxm3u8.com/20261209/dec4c55fc9f499ae/seg_k5uqhu_00000.jpg"))
    #expect(!AdSkip.matchesKeyword("https://2609.lbsl2026.com/20261118/xwXJ5w0r/3375kb/hls/0j93SEwE.ts"))
    #expect(!AdSkip.matchesKeyword("https://gazbe.gmttj.com/a3/20261119/DZ4t40hS/2000kb/hls/auSXk6BI.ts"))
    #expect(!AdSkip.matchesKeyword("https://jpts1.top/20261118/93ccc210a615bf46/seg_00000.jpg"))
    #expect(!AdSkip.matchesKeyword("https://cdn.film.example/v/abc/seg0000.ts"))
}

@Test func keywordAdInTheFilmsOwnFolderGoes() throws {
    // An ad that sits in the film's own folder: family() only sees host and folder, so it cannot tell the
    // two apart and the family rule leaves the run alone. The marker list can — every segment here is named
    // after a numeric ad id from the list, so the keyword arm cuts it.
    func named(_ names: [String], discontinuity: Bool) -> [String] {
        var lines = discontinuity ? ["#EXT-X-DISCONTINUITY"] : []
        for name in names { lines += ["#EXTINF:3,", "\(film)\(name)"] }
        return lines
    }
    let adNames = (0..<6).map { "1787319-\($0).ts" }
    let text = playlist([run(film, prefix: "seg", count: 100, seconds: 3),
                         named(adNames, discontinuity: true),
                         run(film, prefix: "seg", count: 100, seconds: 3, discontinuity: true)])
    let (result, segments) = try cut(text)
    #expect(segments == 6 && result.runs == 1)
    #expect(!result.text.contains("1787319"))
}

@Test func aRunWithOnlySomeKeywordSegmentsIsLeftAlone() {
    // One segment named after an ad id does not make the run an ad: the keyword arm needs every segment in
    // the run to match, so a film run that happens to contain one such name is left alone.
    var mixed = ["#EXT-X-DISCONTINUITY"]
    mixed += ["#EXTINF:3,", "\(film)1787319-0.ts"]
    for index in 1..<6 { mixed += ["#EXTINF:3,", "\(film)seg\(String(format: "%04d", index)).ts"] }
    let text = playlist([run(film, prefix: "seg", count: 100, seconds: 3), mixed,
                         run(film, prefix: "seg", count: 100, seconds: 3, discontinuity: true)])
    #expect(AdSkip.clean(text, origin: origin) == nil)
}

@Test func aLongKeywordRunIsLeftAlone() {
    // Ten keyword-named segments are 100 s, past the run cap: the length guard applies to the keyword arm
    // exactly as it does to the family arm, so the run stays.
    let ad = "https://cdn.film.example/20261009/RCP0FQBQ/9622kb/hls/"
    let text = playlist([run(film, prefix: "seg", count: 100, seconds: 3),
                         run(ad, prefix: "a", count: 10, seconds: 10, discontinuity: true),
                         run(film, prefix: "seg", count: 100, seconds: 3, discontinuity: true)])
    #expect(AdSkip.clean(text, origin: origin) == nil)
}
