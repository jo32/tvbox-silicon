import Foundation
import os
import Testing
@testable import TVCore

struct DanmakuTests {
    private func varint(_ value: UInt64) -> [UInt8] {
        var value = value, bytes: [UInt8] = []
        repeat { var byte = UInt8(value & 0x7F); value >>= 7; if value > 0 { byte |= 0x80 }; bytes.append(byte) } while value > 0
        return bytes
    }
    private func element(ms: UInt64, mode: UInt64, color: UInt64, text: String) -> [UInt8] {
        let body = [0x10] + varint(ms) + [0x18] + varint(mode) + [0x20] + varint(25) + [0x28] + varint(color)
            + [0x32, 2, 0x61, 0x62] + [0x3A] + varint(UInt64(text.utf8.count)) + Array(text.utf8) + [0x49] + Array(repeating: 0, count: 8)
        return [0x0A] + varint(UInt64(body.count)) + body
    }

    @Test func segmentsParseIntoTimedComments() {
        let data = Data(element(ms: 61_500, mode: 1, color: 0xFF0000, text: "前方高能") + element(ms: 2_000, mode: 5, color: 0xFFFFFF, text: "top")
                        + element(ms: 3_000, mode: 7, color: 0xFFFFFF, text: "[positioned]") + element(ms: 4_000, mode: 4, color: 0, text: "  "))
        let comments = BilibiliDanmaku.parse(data)
        #expect(comments.map(\.text) == ["前方高能", "top"])
        #expect(comments[0].time == 61.5 && comments[0].position == .scroll && comments[0].color == 0xFF0000)
        #expect(comments[1].position == .top)
    }

    @Test func aRefusedVideoReadsItsCommentsFromItsFile() async {
        // #8761: refused at the first segment, every video opened with no comments at all.
        let file = [Danmaku(time: 9, position: .scroll, text: "b"), Danmaku(time: 2, position: .top, text: "a")]
        let shown = await BilibiliDanmaku.load(cid: "test-file", duration: 300) { _ in .refused } whole: { file }
        #expect(shown.map(\.text) == ["a", "b"])
        // Whole, so opening the video again asks for nothing.
        let kept = await BilibiliDanmaku.load(cid: "test-file", duration: 300) { _ in
            Issue.record("asked again")
            return .refused
        }
        #expect(kept.count == 2)
        // Segments that answer never ask for the file.
        let segments = await BilibiliDanmaku.load(cid: "test-segments", duration: 300) { _ in .comments([file[0]]) } whole: {
            Issue.record("asked for the file")
            return []
        }
        #expect(segments.count == 1)
    }

    @Test func aFailedSegmentIsAskedForAgainAndAnEmptyOneIsNot() async {
        // A segment whose request fails is not an empty segment: what arrived is shown, but the incomplete
        // answer is not kept, so opening the video again asks for the missing stretch again.
        let one = Danmaku(time: 1, position: .scroll, text: "a")
        let two = Danmaku(time: 400, position: .scroll, text: "b")
        let partial = await BilibiliDanmaku.load(cid: "test-failed", duration: 720) { $0 == 1 ? .comments([one]) : .failed }
        #expect(partial.map(\.text) == ["a"])
        let whole = await BilibiliDanmaku.load(cid: "test-failed", duration: 720) { $0 == 1 ? .comments([one]) : .comments([two]) }
        #expect(whole.map(\.text) == ["a", "b"])
        // A segment that answers with no comments (past the end, or a quiet stretch) is complete: it is kept.
        let quiet = await BilibiliDanmaku.load(cid: "test-quiet", duration: 720) { $0 == 1 ? .comments([one]) : .comments([]) }
        #expect(quiet.map(\.text) == ["a"])
        let kept = await BilibiliDanmaku.load(cid: "test-quiet", duration: 720) { _ in
            Issue.record("asked again")
            return .failed
        }
        #expect(kept.map(\.text) == ["a"])
    }

    @Test func layoutKeepsCommentsApartAndDropsWhatDoesNotFit() {
        var layout = DanmakuLayout(width: 1000, height: 400, laneHeight: 50, scrollArea: 0.5, scrollDuration: 10)
        #expect(layout.scrollLanes == 4 && layout.fixedLanes == 2)
        let comment = Danmaku(time: 0, position: .scroll, text: "x")
        // Four at once take four lanes; a fifth has none.
        let lanes = (0..<5).map { _ in layout.place(comment, width: 200, at: 0)?.lane }
        #expect(lanes == [0, 1, 2, 3, nil])
        // Once the first has fully entered with a gap, its lane is free again.
        #expect(layout.place(comment, width: 200, at: 3)?.lane == 0)
        // A much longer (faster) comment must not catch the one ahead, so it waits for another lane.
        #expect(layout.place(comment, width: 3000, at: 3.2) == nil)
        // Pinned comments stack in their own rows.
        layout = DanmakuLayout(width: 1000, height: 400, laneHeight: 50, scrollArea: 0.5, scrollDuration: 10)
        let fixed = Danmaku(time: 0, position: .top, text: "t")
        #expect(layout.place(fixed, width: 100, at: 0)?.lane == 0)
        #expect(layout.place(fixed, width: 100, at: 1)?.lane == 1)
        #expect(layout.place(fixed, width: 100, at: 4.5)?.lane == 0)
    }

    @Test(arguments: [0.5, 0.75, 1, 1.25, 1.5, 2])
    func mixedCommentTrajectoriesNeverOverlapAtAnySpeed(_ speed: Double) {
        var layout = DanmakuLayout(width: 1000, height: 400, laneHeight: 50, scrollArea: DanmakuArea.oneLine.share,
                                   scrollDuration: 9 * DanmakuStyle.scrollDurationMultiplier(speed))
        let positions: [Danmaku.Position] = [.top, .scroll, .scroll, .bottom, .scroll]
        let widths: [Double] = [120, 80, 600, 240, 1400, 320]
        var placements: [DanmakuLayout.Placement] = []
        for index in 0..<120 {
            let time = Double(index) / 4
            let comment = Danmaku(time: time, position: positions[index % positions.count], text: "\(index)")
            if let placed = layout.place(comment, width: widths[index % widths.count], at: time) { placements.append(placed) }
        }
        #expect(placements.contains { $0.comment.position == .scroll })
        #expect(placements.contains { $0.comment.position != .scroll })
        // Check the actual visible rectangles at 60 fps, including a long, fast follower behind short comments
        // and fixed comments sharing the single row. A fixed comment may pin over scrolling ones (#4821), so
        // only same-kind pairs are checked. This checks the whole trajectory after each accepted placement.
        var overlap: String?
        for frame in 0..<3000 {
            let time = Double(frame) / 60
            let visible = placements.filter { time >= $0.start && time < $0.start + layout.duration($0) }
            for (index, first) in visible.enumerated() {
                let left = first.speed > 0 ? layout.width - (time - first.start) * first.speed : (layout.width - first.width) / 2
                for second in visible.dropFirst(index + 1) where first.lane == second.lane && (first.speed > 0) == (second.speed > 0) {
                    let other = second.speed > 0 ? layout.width - (time - second.start) * second.speed : (layout.width - second.width) / 2
                    let shared = min(layout.width, left + first.width, other + second.width) - max(0, left, other)
                    if shared > 0.0001 { overlap = "\(first.comment.text), \(second.comment.text) at \(time)"; break }
                }
                if overlap != nil { break }
            }
            if overlap != nil { break }
        }
        #expect(overlap == nil, "Overlapping comments: \(overlap ?? "none")")
    }

}

/// Settings › Danmaku: the line choices and filters (#768, #924, #592, #638).
struct DanmakuSettingsTests {
    @Test func filterDropsWordsAndColors() {
        let comments = [
            Danmaku(time: 1, position: .scroll, color: 0xFE0302, text: "前方高能"),
            Danmaku(time: 2, position: .top, text: "顶部"),
            Danmaku(time: 3, position: .bottom, text: "底部"),
            Danmaku(time: 4, position: .scroll, text: "哈哈哈哈"),
            Danmaku(time: 5, position: .scroll, text: "SPOILER ahead"),
            Danmaku(time: 6, position: .scroll, text: "ｓｐｏｉｌｅｒ"),
        ]
        #expect(DanmakuFilter().apply(comments) == comments)
        // Plain words ignore case and width; /…/ is a pattern, and an invalid one is plain text.
        #expect(DanmakuFilter(words: ["spoiler", "/^哈+$/", "/[/"]).apply(comments).map(\.time) == [1, 2, 3])
        let white = DanmakuFilter(colors: false).apply(comments)
        #expect(white.allSatisfy { $0.color == 0xFFFFFF } && white.count == comments.count && white[0].text == "前方高能")
        #expect(DanmakuFilter.words(" a \n\n/b/\n") == ["a", "/b/"] && DanmakuFilter.stored(["a", "/b/"]) == "a\n/b/")
        #expect(DanmakuFilter.isPattern("/b/") && !DanmakuFilter.isPattern("//") && !DanmakuFilter.isPattern("a/"))
        // The script conversion (#10864) draws the converted text; blocked words matched it as written.
        #expect(DanmakuFilter(script: .traditional).apply(comments).first?.text == "前方高能")
        #expect(DanmakuFilter(script: .simplified).apply([Danmaku(time: 1, position: .scroll, text: "頭髮")]).first?.text == "头发")
        #expect(DanmakuFilter(words: ["头发"], script: .traditional)
            .apply([Danmaku(time: 1, position: .scroll, text: "头发")]).isEmpty)
    }

}

/// A blocked-words pattern with a nested quantifier backtracked exponentially over a comment that
/// almost matched, freezing the player; it is now matched as plain text, as an invalid pattern
/// already was. Ordinary patterns still work, and an over-long one falls back the same way.
@Test func danmakuFilterRefusesCatastrophicPatterns() {
    let long = "/" + String(repeating: "x", count: 200) + "/"
    let comments = [
        Danmaku(time: 1, position: .scroll, text: String(repeating: "a", count: 48) + "b"),
        Danmaku(time: 2, position: .scroll, text: "see /(a+)+$/ here"),
        Danmaku(time: 3, position: .scroll, text: "哈哈哈"),
        Danmaku(time: 4, position: .scroll, text: "abab"),
        Danmaku(time: 5, position: .scroll, text: "前方剧透"),
        Danmaku(time: 6, position: .scroll, text: String(repeating: "x", count: 200)),
        Danmaku(time: 7, position: .scroll, text: long),
    ]
    let filter = DanmakuFilter(words: ["/(a+)+$/", "/^哈+$/", "/(?:ab)+/", "/(剧透|spoiler)/", long])
    // 1 stays (the dangerous pattern is plain text now, and the comment is not that text), 2 goes
    // as that literal text, 3-5 go by their ordinary patterns, 6 stays (over-long pattern is plain
    // text), 7 goes as that literal text.
    #expect(filter.apply(comments).map(\.time) == [1, 6])
}
