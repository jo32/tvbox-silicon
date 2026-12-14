import Foundation
import Testing
@testable import TVCore

/// Dialogue highlighting detects quoted speech for colouring, without altering the chapter text (#6337).
@Suite struct NovelDialogueHighlightTests {

    @Test func detectsQuotedDialogueIncludingMarks() {
        let line: NSString = "她轻声说道：“每一次阅读，都是与新的世界相遇。”然后停下了。"
        let ranges = NovelDialogueHighlight.ranges(in: line)
        #expect(ranges.count == 1)
        let span = ranges[0]
        #expect(span.location == 6)                 // starts at the opening “
        let found = line.substring(with: span)
        #expect(found == "“每一次阅读，都是与新的世界相遇。”")
    }

    @Test func detectsEverySupportedQuotePair() {
        let cases: [(String, String)] = [
            ("他说：“你好。”", "“你好。”"),
            ("he said \"hi\" now", "\"hi\""),
            ("她说「再见」", "「再见」"),
            ("彼は『行く』と言った", "『行く』"),
        ]
        for (line, expected) in cases {
            let ranges = NovelDialogueHighlight.ranges(in: line as NSString)
            #expect(ranges.count == 1, "quote detection for \(line)")
            #expect((line as NSString).substring(with: ranges[0]) == expected)
        }
    }

    @Test func ignoresUnmatchedAndEmptyQuotes() {
        #expect(NovelDialogueHighlight.ranges(in: "她说道：“没有闭合" as NSString).isEmpty)
        #expect(NovelDialogueHighlight.ranges(in: "空引号：“”后面" as NSString).isEmpty)
    }

    @Test func quotesDoNotCrossParagraphBreaks() {
        let text: NSString = "上段“开头\n下段还有结尾”文字"
        #expect(NovelDialogueHighlight.ranges(in: text).isEmpty)
        let two: NSString = "甲：“第一句。”\n乙：“第二句。”"
        let ranges = NovelDialogueHighlight.ranges(in: two)
        #expect(ranges.count == 2)
    }

    @Test func findsMultipleSpansOnOneLine() {
        let text: NSString = "甲：“早。”乙：“好。”"
        let ranges = NovelDialogueHighlight.ranges(in: text)
        #expect(ranges.count == 2)
        #expect(text.substring(with: ranges[0]) == "“早。”")
        #expect(text.substring(with: ranges[1]) == "“好。”")
    }

    @Test func parsesHexColours() {
        let red = NovelDialogueHighlight.rgb("#FF0000")
        #expect(red != nil)
        #expect(red?.r == 1 && red?.g == 0 && red?.b == 0)
        let short = NovelDialogueHighlight.rgb("#F00")
        #expect(short == nil)
        let noHash = NovelDialogueHighlight.rgb("00FF00")
        #expect(noHash?.g == 1)
        #expect(NovelDialogueHighlight.rgb("not a colour") == nil)
    }

    @Test func interpolatesGradientAcrossPalette() {
        let palette = ["#000000", "#FFFFFF"]
        let start = NovelDialogueHighlight.color(at: 0, palette: palette)
        let middle = NovelDialogueHighlight.color(at: 0.5, palette: palette)
        let end = NovelDialogueHighlight.color(at: 1, palette: palette)
        #expect(start?.r == 0)
        #expect(end?.r == 1)
        #expect(abs((middle?.r ?? -1) - 0.5) < 0.001)
        // Out-of-range positions clamp instead of crashing.
        #expect(NovelDialogueHighlight.color(at: -1, palette: palette)?.r == 0)
        #expect(NovelDialogueHighlight.color(at: 2, palette: palette)?.r == 1)
    }

    @Test func singleColourModeAlwaysUsesFirstStop() {
        let palette = ["#FF0000", "#00FF00", "#0000FF"]
        for t in [0.0, 0.3, 0.7, 1.0] {
            let c = NovelDialogueHighlight.color(at: t, palette: Array(palette.prefix(1)))
            #expect(c?.r == 1 && c?.g == 0 && c?.b == 0)
        }
    }

    @Test func emptyPaletteReturnsNil() {
        #expect(NovelDialogueHighlight.color(at: 0.5, palette: []) == nil)
        #expect(NovelDialogueHighlight.color(at: 0.5, palette: ["bad"]) == nil)
    }
}
