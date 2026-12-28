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

    @Test func aRefusedVideoIsNotAskedOnAndAnAnsweredOneIsNotAskedAgain() async {
        // #5639: every segment of a long video at once, on every opening, made the service refuse; the refusal read as no comments.
        #expect(BilibiliDanmaku.isRefusal(Data(#"{"code":-352,"message":"-352","ttl":1}"#.utf8)))
        #expect(!BilibiliDanmaku.isRefusal(Data(element(ms: 1_000, mode: 1, color: 0, text: "a"))) && !BilibiliDanmaku.isRefusal(Data()))
        let asked = OSAllocatedUnfairLock(initialState: [Int]())
        let one = Danmaku(time: 1, position: .scroll, text: "a")
        // Refused in the first few: the rest of the 24 segments are left alone, and nothing is kept.
        let refused = await BilibiliDanmaku.load(cid: "test-refused", duration: 24 * 360) { index in
            asked.withLock { $0.append(index) }
            return index == 2 ? .refused : .comments([one])
        }
        #expect(refused.count == BilibiliDanmaku.wave - 1 && asked.withLock { $0.sorted() } == Array(1...BilibiliDanmaku.wave))
        asked.withLock { $0 = [] }
        let again = await BilibiliDanmaku.load(cid: "test-refused", duration: 24 * 360) { index in
            asked.withLock { $0.append(index) }
            return .comments([Danmaku(time: Double(24 - index), position: .scroll, text: "b")])
        }
        #expect(again.count == 24 && again.map(\.time) == again.map(\.time).sorted() && asked.withLock { $0.count } == 24)
        // Answered in full: opening the same video again asks for nothing.
        let kept = await BilibiliDanmaku.load(cid: "test-refused", duration: 24 * 360) { _ in
            Issue.record("asked again")
            return .refused
        }
        #expect(kept.count == 24)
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

    @Test func areaLimitsHowMuchOfThePictureCommentsUse() {
        // A quarter of a 1000-point picture holds five 50-point rows, and top comments stay inside it too.
        let quarter = DanmakuLayout(width: 1000, height: 1000, laneHeight: 50, scrollArea: DanmakuArea.quarter.share)
        #expect(quarter.scrollLanes == 5 && quarter.fixedLanes == 5)
        let whole = DanmakuLayout(width: 1000, height: 1000, laneHeight: 50, scrollArea: DanmakuArea.full.share)
        #expect(whole.scrollLanes == 20 && whole.fixedLanes == 6)
        #expect(DanmakuArea.standard.share == 0.75 && DanmakuArea(rawValue: 50) == .half)
        #expect(DanmakuArea.allCases.map(\.next) == [.twoLines, .threeLines, .quarter, .half, .threeQuarters, .full, .oneLine])
    }

    @Test func oneLineKeepsEveryCommentInTheTopRow() {
        var layout = DanmakuLayout(width: 1000, height: 1000, laneHeight: 50, scrollArea: DanmakuArea.oneLine.share, scrollDuration: 10)
        #expect(layout.scrollLanes == 1 && layout.fixedLanes == 1)
        let scroll = Danmaku(time: 0, position: .scroll, text: "s")
        #expect(layout.place(scroll, width: 100, at: 0)?.lane == 0)
        // The row is taken until the first comment has moved in with a gap behind it; there is no second row to use.
        #expect(layout.place(scroll, width: 100, at: 0.5) == nil)
        #expect(layout.place(scroll, width: 100, at: 2)?.lane == 0)
        // A bottom comment has only that row too: it pins over the scrolling comments crossing it (#4821),
        var empty = DanmakuLayout(width: 1000, height: 1000, laneHeight: 50, scrollArea: DanmakuArea.oneLine.share, scrollDuration: 10)
        let foot = Danmaku(time: 0, position: .bottom, text: "b")
        #expect(layout.place(foot, width: 100, at: 2.5)?.lane == 0)
        #expect(empty.place(foot, width: 100, at: 0)?.lane == 0)
        // and holds it against top comments while it shows.
        #expect(empty.place(Danmaku(time: 1, position: .top, text: "t"), width: 100, at: 1) == nil)
        #expect(empty.place(foot, width: 100, at: 4.5)?.lane == 0)
    }

    @Test func styleMenuKeepsTheStoredChoice() {
        #expect(DanmakuStyle.fontSizes(including: 22) == [10, 12, 14, 16, 18, 20, 22, 24, 26, 30, 36])
        // A size or opacity the sheet's slider set between the menu's choices is still listed, so it shows as chosen.
        #expect(DanmakuStyle.fontSizes(including: 28) == [10, 12, 14, 16, 18, 20, 22, 24, 26, 28, 30, 36])
        #expect(DanmakuStyle.opacities(including: 0.85) == [1, 0.85, 0.7, 0.5, 0.3])
        #expect(DanmakuStyle.opacities(including: 0.6) == [1, 0.85, 0.7, 0.6, 0.5, 0.3])
        #expect(DanmakuStyle.textScale(33) == 1.5 && DanmakuStyle.textScale(80) == 36 / 22.0 && DanmakuStyle.textScale(.nan) == 1)
    }

    @Test func smallerFontSizesUseTheSameRangeInMenusAndRendering() {
        let range = DanmakuStyle.fontSizeRange
        #expect(DanmakuStyle.standardFontSize == 22)
        #expect(range == 10...36)
        let sizes = DanmakuStyle.fontSizes(including: DanmakuStyle.standardFontSize)
        #expect(sizes.first == range.lowerBound && sizes.last == range.upperBound)
        #expect(sizes.allSatisfy { range.contains($0) })

        #expect(DanmakuStyle.nextFontSize(after: 10) == 12)
        #expect(DanmakuStyle.nextFontSize(after: 12) == 14)
        #expect(DanmakuStyle.nextFontSize(after: 14) == 16)
        #expect(DanmakuStyle.nextFontSize(after: 28) == 30)
        #expect(DanmakuStyle.nextFontSize(after: 36) == 10)
        #expect(DanmakuStyle.fontSizes(including: 11).contains(11))

        #expect(DanmakuStyle.textScale(10) == 10 / 22.0)
        #expect(DanmakuStyle.textScale(10) < DanmakuStyle.textScale(12))
        #expect(DanmakuStyle.textScale(12) < DanmakuStyle.textScale(16))
        #expect(DanmakuStyle.textScale(16) == 16 / 22.0)
        #expect(DanmakuStyle.textScale(0) == 10 / 22.0)
        #expect(DanmakuStyle.textScale(36) == 36 / 22.0)
        #expect(DanmakuStyle.textScale(80) == DanmakuStyle.textScale(36))
        #expect(DanmakuStyle.textScale(.infinity) == 1)
    }

    @Test func scrollSpeedPreferencesAreBoundedAndKeepCustomChoices() {
        #expect(DanmakuStyle.standardSpeed == 1)
        #expect(DanmakuStyle.speeds(including: 1) == [0.5, 0.75, 1, 1.25, 1.5, 2])
        #expect(DanmakuStyle.speeds(including: 1.1) == [0.5, 0.75, 1, 1.1, 1.25, 1.5, 2])
        #expect(DanmakuStyle.clampedSpeed(-10) == 0.5 && DanmakuStyle.clampedSpeed(10) == 2)
        #expect(DanmakuStyle.clampedSpeed(1.1) == 1.1)
        for invalid in [Double.nan, .infinity, -.infinity] {
            #expect(DanmakuStyle.clampedSpeed(invalid) == 1)
            #expect(DanmakuStyle.scrollDurationMultiplier(invalid) == 1)
            #expect(DanmakuStyle.speeds(including: invalid) == [0.5, 0.75, 1, 1.25, 1.5, 2])
        }
        #expect(DanmakuStyle.scrollDurationMultiplier(-10) == 2)
        #expect(DanmakuStyle.scrollDurationMultiplier(10) == 0.5)
    }

    @Test(arguments: [0.5, 0.75, 1, 1.25, 1.5, 2])
    func speedChangesScrollingTravelWithoutChangingFixedLifetime(_ speed: Double) throws {
        var layout = DanmakuLayout(width: 1000, height: 400, laneHeight: 50,
                                   scrollDuration: 9 * DanmakuStyle.scrollDurationMultiplier(speed))
        let movingPlacement = layout.place(Danmaku(time: 0, position: .scroll, text: "moving"), width: 200, at: 0)
        let moving = try #require(movingPlacement)
        // The standard comment crosses all 1200 points in nine video seconds; speed scales that distance per second.
        #expect(abs(moving.speed - (1200 / 9.0) * speed) < 0.0001)
        #expect(abs(layout.duration(moving) * speed - 9) < 0.0001)
        let pinned = Danmaku(time: 0, position: .bottom, text: "pinned")
        let fixedPlacement = layout.place(pinned, width: 200, at: 0)
        let fixed = try #require(fixedPlacement)
        #expect(fixed.speed == 0 && layout.duration(fixed) == 4)
        // The first row remains occupied for the same four video seconds at every scrolling speed.
        #expect(layout.place(pinned, width: 200, at: 3.9)?.lane != fixed.lane)
        #expect(layout.place(pinned, width: 200, at: 4)?.lane == fixed.lane)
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

    @Test func topCommentsPinOverScrollingComments() {
        var layout = DanmakuLayout(width: 1000, height: 400, laneHeight: 50, scrollArea: 0.5, scrollDuration: 10)
        let moving = Danmaku(time: 0, position: .scroll, text: "x")
        let pinned = Danmaku(time: 0, position: .top, text: "t")
        // Lane 0 has a comment crossing the centre, but the top comment pins over it anyway: in a dense
        // source no lane stays clear for four seconds, and top comments starved to almost never (#4821).
        #expect(layout.place(moving, width: 200, at: 0)?.lane == 0)
        #expect(layout.place(pinned, width: 300, at: 1)?.lane == 0)
        // Scrolling comments still route around the pinned one where they can, so this one takes row 1.
        #expect(layout.place(moving, width: 200, at: 1.5)?.lane == 1)
        // With every scrolling lane busy, a top comment still shows; the next waits for a fixed row.
        var dense = DanmakuLayout(width: 1000, height: 400, laneHeight: 50, scrollArea: 0.5, scrollDuration: 10)
        for _ in 0..<4 { _ = dense.place(moving, width: 200, at: 0) }
        #expect(dense.place(pinned, width: 300, at: 0.5)?.lane == 0)
        #expect(dense.place(pinned, width: 300, at: 0.5)?.lane == 1)
        #expect(dense.place(pinned, width: 300, at: 0.5) == nil)
    }
}

struct CastMediaDanmakuTests {
    /// Playing the same address again (a downloaded episode, a replay) used to append it to the recent list once more,
    /// so the ninth registration evicted the entry it had just written and the comments silently vanished (#4347).
    @Test func registeringTheSameAddressAgainKeepsItsComments() {
        let track = URL(string: "https://example.com/\(UUID().uuidString)/replay.m3u8")!
        let feed = URL(string: "https://example.com/\(UUID().uuidString)/replay.mp4")!
        for _ in 0..<9 {
            DanmakuSource.register(track, bilibiliCID: "4347", duration: nil)
            #expect(DanmakuSource.register(feed, feed: "https://example.com/comments.xml", duration: nil))
        }
        #expect(DanmakuSource.has(track))
        #expect(DanmakuSource.has(feed))
    }

    @Test func feedForReturnsTheRegisteredFeed() {
        // A cached copy re-registers the feed under its own address (#4819); a Bilibili feed
        // registers as a cid track instead, so it reads back nil and its cid covers it.
        let stream = URL(string: "https://example.com/\(UUID().uuidString)/stream.m3u8")!
        let bilibili = URL(string: "https://example.com/\(UUID().uuidString)/bili.m3u8")!
        #expect(DanmakuSource.feed(for: stream) == nil)
        #expect(DanmakuSource.register(stream, feed: "https://example.com/comments.xml", duration: nil))
        #expect(DanmakuSource.feed(for: stream) == "https://example.com/comments.xml")
        #expect(DanmakuSource.register(bilibili, feed: "https://api.bilibili.com/x/v2/dm/web/seg.so?type=1&oid=4347", duration: nil))
        #expect(DanmakuSource.feed(for: bilibili) == nil)
        #expect(DanmakuSource.has(bilibili))
    }

    @Test func reregisteringCarriesCommentsToTheCopyAddress() {
        // The next episode precached while this one plays starts from a relay address; its source
        // comments, registered for the resolved address, must follow it there (#9650).
        let resolved = URL(string: "https://example.com/\(UUID().uuidString)/next.m3u8")!
        let relay = URL(string: "http://127.0.0.1:9/\(UUID().uuidString)/next.m3u8")!
        #expect(DanmakuSource.register(resolved, feed: "https://example.com/comments.xml", duration: 120))
        DanmakuSource.reregister(from: resolved, to: relay)
        #expect(DanmakuSource.has(relay))
        #expect(DanmakuSource.feed(for: relay) == "https://example.com/comments.xml")

        let bilibili = URL(string: "https://example.com/\(UUID().uuidString)/bili.m3u8")!
        let bilibiliRelay = URL(string: "http://127.0.0.1:9/\(UUID().uuidString)/bili.m3u8")!
        #expect(DanmakuSource.register(bilibili, feed: "https://api.bilibili.com/x/v2/dm/web/seg.so?type=1&oid=4347", duration: nil))
        DanmakuSource.reregister(from: bilibili, to: bilibiliRelay)
        #expect(DanmakuSource.has(bilibiliRelay))
    }

    @Test func castMp4AddressesNameTheirPart() {
        let cast = URL(string: "http://14.17.92.11/upgcxcode/88/70/42500557088/42500557088-1-192.mp4?e=x&ua=tvproj")!
        #expect(DanmakuSource.registerBilibiliMedia(cast) && DanmakuSource.has(cast))
        #expect(!DanmakuSource.registerBilibiliMedia(URL(string: "https://example.com/video.mp4")!))
    }
}

/// Settings › Danmaku: the line choices and filters (#768, #924, #592, #638).
struct DanmakuSettingsTests {
    @Test func lineChoicesKeepCommentsToTheirRows() {
        #expect(DanmakuArea.twoLines.lines == 2 && DanmakuArea.twoLines.share == 0 && DanmakuArea.oneLine.lines == 1)
        #expect(DanmakuArea.quarter.lines == nil && DanmakuArea(rawValue: 3) == .threeLines)
        var layout = DanmakuLayout(width: 1000, height: 1000, laneHeight: 50, lines: DanmakuArea.twoLines.lines)
        #expect(layout.scrollLanes == 2 && layout.fixedLanes == 2 && layout.bottomSharesTop)
        let scroll = Danmaku(time: 0, position: .scroll, text: "s")
        #expect(layout.place(scroll, width: 100, at: 0)?.lane == 0)
        #expect(layout.place(scroll, width: 100, at: 0)?.lane == 1)
        #expect(layout.place(scroll, width: 100, at: 0) == nil)
        // Top and bottom comments take turns in the same two rows, drawn from the top.
        var pinned = DanmakuLayout(width: 1000, height: 1000, laneHeight: 50, lines: 2)
        #expect(pinned.place(Danmaku(time: 0, position: .top, text: "t"), width: 100, at: 0)?.lane == 0)
        #expect(pinned.place(Danmaku(time: 0, position: .bottom, text: "b"), width: 100, at: 0)?.lane == 1)
        #expect(pinned.place(Danmaku(time: 0, position: .bottom, text: "b"), width: 100, at: 0) == nil)
        // Never more rows than the picture holds; a share of it keeps the old rule.
        #expect(DanmakuLayout(width: 1000, height: 120, laneHeight: 50, lines: 3).scrollLanes == 2)
        #expect(!DanmakuLayout(width: 1000, height: 1000, laneHeight: 50, scrollArea: 0.25).bottomSharesTop)
    }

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
    }

    @Test func titlesForTheSettingsPage() {
        #expect(DanmakuStyle.speedTitle(1.25) == "1.25×" && DanmakuStyle.speedTitle(9) == "2×")
    }

    @Test func lineSpacingSetsTheLanes() {
        // Nothing moves for anyone who never chose: the standard is the 1.35 lanes always had.
        #expect(DanmakuStyle.lineSpacing(DanmakuStyle.standardSpacing) == 1.35)
        #expect(DanmakuStyle.lineSpacing(9) == 2.1 && DanmakuStyle.lineSpacing(.nan) == 1.35 && DanmakuStyle.lineSpacing(1.2) == 1.15)
        #expect(DanmakuStyle.nextSpacing(after: 1.35) == 1.7 && DanmakuStyle.nextSpacing(after: 2.1) == 1.15)
        // Wider spacing: fewer, taller lanes over the same picture.
        #expect(DanmakuLayout(width: 1000, height: 600, laneHeight: 20 * 1.35).scrollLanes == 16)
        #expect(DanmakuLayout(width: 1000, height: 600, laneHeight: 20 * 2.1).scrollLanes == 10)
    }

    @Test func densityHidesRepeatsAndBusySeconds() {
        let spam = [0.0, 2, 4, 6, 11].map { Danmaku(time: $0, position: .scroll, text: "前方高能") }
        #expect(DanmakuDensity.standard.thin(spam) == spam && DanmakuFilter().apply(spam) == spam)
        // The same words show again once the last shown one is five seconds old (ten for Fewest).
        #expect(DanmakuDensity.fewer.thin(spam).map(\.time) == [0, 6, 11])
        #expect(DanmakuDensity.fewest.thin(spam).map(\.time) == [0, 11])
        // Case, width and spacing don't make it new.
        let wide = [Danmaku(time: 0, position: .scroll, text: "GG"), Danmaku(time: 1, position: .top, text: "ｇｇ ")]
        #expect(DanmakuDensity.fewer.thin(wide).count == 1)
        // A burst of ten different scrolling comments in one second, and two pinned ones, which are not counted.
        let burst = (0..<10).map { Danmaku(time: 10 + Double($0) / 10, position: .scroll, text: "c\($0)") }
            + [Danmaku(time: 10.95, position: .top, text: "top"), Danmaku(time: 10.96, position: .bottom, text: "bottom")]
        #expect(DanmakuDensity.fewer.thin(burst).filter { $0.position == .scroll }.count == 4)
        #expect(DanmakuDensity.fewest.thin(burst).filter { $0.position == .scroll }.count == 2)
        #expect(DanmakuDensity.fewest.thin(burst).filter { $0.position != .scroll }.count == 2)
        // Each comment's fate depends only on earlier ones, so a live track still only grows at the end.
        let track = (spam + burst).sorted { $0.time < $1.time }
        let all = DanmakuDensity.fewer.thin(track)
        for count in 1...track.count {
            let part = DanmakuDensity.fewer.thin(Array(track.prefix(count)))
            #expect(Array(all.prefix(part.count)) == part)
        }
        // Blocked words go first, so they don't use up a second's share.
        let blocked = DanmakuFilter(words: ["c0", "c1"], density: .fewest).apply(burst)
        #expect(blocked.filter { $0.position == .scroll }.map(\.text) == ["c2", "c3"])
        #expect(DanmakuDensity.fewest.next == .standard)
    }

    @Test func presetsWriteTheWholeLookAtOnce() {
        // Standard is exactly the look comments always had, so Reset to Standard is the same choice.
        #expect(DanmakuPreset.standard.values.area == DanmakuArea.standard)
        #expect(DanmakuPreset.standard.values.fontSize == DanmakuStyle.standardFontSize)
        #expect(DanmakuPreset.standard.values.opacity == DanmakuStyle.standardOpacity)
        #expect(DanmakuPreset.standard.values.density == .standard)
        // Minimal keeps comments to the top quarter, white and thinned; Full uses the whole picture.
        #expect(DanmakuPreset.minimal.values.area == .quarter && !DanmakuPreset.minimal.values.colors)
        #expect(DanmakuPreset.minimal.values.density == .fewest && !DanmakuPreset.minimal.values.top)
        #expect(DanmakuPreset.full.values.area == .full && DanmakuPreset.full.values.opacity == 1)
        for preset in DanmakuPreset.allCases {
            #expect(DanmakuPreset.matching(preset.values) == preset)
        }
        // One choice changed by hand is no preset at all: the page calls it Custom.
        var mixed = DanmakuPreset.standard.values
        mixed.opacity = 0.5
        #expect(DanmakuPreset.matching(mixed) == nil)
        #expect(DanmakuPreset.minimal.next == .standard && DanmakuPreset.full.next == .minimal)
    }
}
