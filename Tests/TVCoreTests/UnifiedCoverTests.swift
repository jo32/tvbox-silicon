import Foundation
import Testing
@testable import TVCore

@Suite struct UnifiedCoverTests {
    private let proxy = URL(string: "https://worker.example/images")!

    // MARK: - resource key

    @Test func keyUsesVodIDFirst() {
        #expect(UnifiedCover.resourceKey(vodID: " 12345 ", title: "The Matrix") == "id:12345")
        #expect(UnifiedCover.resourceKey(vodID: "", title: "The Matrix")?.hasPrefix("name:") == true)
        #expect(UnifiedCover.resourceKey(vodID: "", title: "   ") == nil)
    }

    @Test func normalizedTitleFoldsResolutionCaseWidthAndScript() {
        let a = UnifiedCover.normalizedTitle("THE MATRIX 4K")
        let b = UnifiedCover.normalizedTitle("the_matrix 1080p")
        let c = UnifiedCover.normalizedTitle("黑客帝國")
        let d = UnifiedCover.normalizedTitle("黑客帝国 2160P")
        #expect(a == b)
        #expect(a == "thematrix")
        #expect(c == d)
    }

    // MARK: - field priority and validity

    @Test func bestCoverFollowsFieldPriority() {
        let fields = ["thumb": "https://x/t.jpg", "vod_pic": "https://x/main.jpg", "poster": "https://x/p.jpg"]
        let best = UnifiedCover.bestCover(in: fields)
        #expect(best?.field == "vod_pic")
        #expect(best?.url.absoluteString == "https://x/main.jpg")
    }

    @Test func bestCoverSkipsInvalidAndPlaceholderValues() {
        let fields = [
            "vod_pic": "noimage",
            "cover": "ftp://x/c.jpg",
            "poster": "",
            "pic": "https://valid/p.jpg",
        ]
        let best = UnifiedCover.bestCover(in: fields)
        #expect(best?.field == "pic")
    }

    @Test func validCoverRejectsPlaceholdersAndNonHTTP() {
        #expect(UnifiedCover.isValidCover("https://x/a.jpg"))
        #expect(UnifiedCover.isValidCover("http://x/a.jpg?q=1"))
        #expect(!UnifiedCover.isValidCover("data:image/png;base64,AAA"))
        #expect(!UnifiedCover.isValidCover("//x/a.jpg"))
        #expect(!UnifiedCover.isValidCover("default"))
        #expect(!UnifiedCover.isValidCover("  "))
        #expect(!UnifiedCover.isValidCover("https://x/placeholder"))
    }

    // MARK: - merge

    @Test func mergesAcrossLinesAndFillsOnlyEmpty() {
        // Same film, same vod_id on three lines. Quark has a poster; the other two are empty.
        let lines = [
            CoverLine(line: "夸克2", vodID: "42", title: "测试片", fields: ["vod_pic": "https://img/q.jpg"]),
            CoverLine(line: "线路B", vodID: "42", title: "测试片", fields: [:]),
            CoverLine(line: "线路C", vodID: "42", title: "测试片", fields: ["cover": ""]),
        ]
        let merged = UnifiedCover.merge(lines)
        #expect(merged.count == 1)
        let card = merged[0]
        #expect(card.coverURL?.absoluteString == "https://img/q.jpg")
        #expect(card.sourceLine == "夸克2")
        #expect(card.filledLines == ["线路B", "线路C"])
        #expect(card.missingLines.isEmpty)
        #expect(card.keptLines == ["夸克2"])
        #expect(!card.proxied)
    }

    @Test func doesNotOverwriteAnExistingCoverOnAnotherLine() {
        let lines = [
            CoverLine(line: "A", vodID: "7", title: "T", fields: ["vod_pic": "https://img/a.jpg"]),
            CoverLine(line: "B", vodID: "7", title: "T", fields: ["poster": "https://img/b.jpg"]),
        ]
        let card = UnifiedCover.merge(lines).first!
        // A wins as source; B already has a cover so it is kept, not filled.
        #expect(card.coverURL?.absoluteString == "https://img/a.jpg")
        #expect(card.filledLines.isEmpty)
        #expect(card.keptLines == ["A", "B"])
    }

    @Test func protectedCoverIsNeitherReplacedNorUsedAsSource() {
        let lines = [
            CoverLine(line: "A", vodID: "9", title: "T", fields: ["vod_pic": "https://img/a.jpg"], protectedCover: true),
            CoverLine(line: "B", vodID: "9", title: "T", fields: [:]),
        ]
        let card = UnifiedCover.merge(lines).first!
        // The only donor is protected, so B stays missing; A keeps its own cover.
        #expect(card.missing)
        #expect(card.missingLines == ["B"])
        #expect(card.keptLines == ["A"])
        #expect(card.coverURL == nil)
    }

    @Test func protectedCoverIsUsedForItsOwnLineOnly() {
        let lines = [
            CoverLine(line: "A", vodID: "9", title: "T", fields: ["vod_pic": "https://img/a.jpg"], protectedCover: true),
            CoverLine(line: "B", vodID: "9", title: "T", fields: ["cover": "https://img/b.jpg"]),
        ]
        let card = UnifiedCover.merge(lines).first!
        // B is the only donor; A's protected cover is untouched.
        #expect(card.coverURL?.absoluteString == "https://img/b.jpg")
        #expect(card.sourceLine == "B")
        #expect(card.keptLines == ["A", "B"])
    }

    @Test func noCoverNeverInventsOne() {
        let lines = [
            CoverLine(line: "A", vodID: "3", title: "T", fields: ["vod_pic": "noimage"]),
            CoverLine(line: "B", vodID: "3", title: "T", fields: [:]),
        ]
        let card = UnifiedCover.merge(lines).first!
        #expect(card.missing)
        #expect(card.coverURL == nil)
        #expect(Set(card.missingLines) == ["A", "B"])
    }

    @Test func differentVodIDsStayApart() {
        let lines = [
            CoverLine(line: "A", vodID: "1", title: "Different One", fields: ["vod_pic": "https://img/a.jpg"]),
            CoverLine(line: "B", vodID: "2", title: "Another Film", fields: [:]),
        ]
        #expect(UnifiedCover.merge(lines).count == 2)
    }

    @Test func sameTitleDifferentVodIDsFoldTogether() {
        let lines = [
            CoverLine(line: "夸克2", vodID: "100", title: "同一部片 4K", fields: ["vod_pic": "https://img/q.jpg"]),
            CoverLine(line: "B", vodID: "200", title: "同一部片 1080P", fields: [:]),
        ]
        let merged = UnifiedCover.merge(lines)
        #expect(merged.count == 1)
        #expect(merged[0].filledLines == ["B"])
    }

    @Test func sameVodIDDifferentTitlesFoldTogether() {
        let lines = [
            CoverLine(line: "A", vodID: "77", title: "Name A", fields: ["vod_pic": "https://img/a.jpg"]),
            CoverLine(line: "B", vodID: "77", title: "Name B", fields: [:]),
        ]
        #expect(UnifiedCover.merge(lines).count == 1)
    }

    // MARK: - proxy

    @Test func antiHotlinkCoverIsProxied() {
        let lines = [CoverLine(line: "A", vodID: "5", title: "T", fields: ["vod_pic": "https://img.alicdn.com/a.jpg?sign=abc"])]
        let card = UnifiedCover.merge(lines, proxyBase: proxy).first!
        #expect(card.proxied)
        #expect(card.coverURL?.host() == "worker.example")
        #expect(card.coverURL?.query()?.contains("img.alicdn.com") == true)
    }

    @Test func ordinaryCoverIsNotProxied() {
        let lines = [CoverLine(line: "A", vodID: "6", title: "T", fields: ["vod_pic": "https://images.example/a.jpg"])]
        let card = UnifiedCover.merge(lines, proxyBase: proxy).first!
        #expect(!card.proxied)
        #expect(card.coverURL?.absoluteString == "https://images.example/a.jpg")
    }

    // MARK: - report

    @Test func reportHasRequestedColumnsAndStatistics() {
        let lines = [
            CoverLine(line: "夸克2", vodID: "42", title: "影片一", fields: ["vod_pic": "https://img/q.jpg"]),
            CoverLine(line: "B", vodID: "42", title: "影片一", fields: [:]),
            CoverLine(line: "A", vodID: "43", title: "缺封面", fields: [:]),
            CoverLine(line: "B", vodID: "44", title: "影片二", fields: ["vod_pic": "https://img.alicdn.com/x.jpg?sign=1"]),
        ]
        let (merged, report) = UnifiedCover.unify(lines, proxyBase: proxy)
        #expect(report.totalResources == 3)
        #expect(report.coveredResources == 2)
        #expect(report.missingResources == 1)
        #expect(report.proxiedResources == 1)
        #expect(report.coverage == 2.0 / 3.0)
        let first = report.rows[0]
        #expect(first.vodID == "42")
        #expect(first.title == "影片一")
        #expect(first.coverURL == "https://img/q.jpg")
        #expect(first.filledLines == "B")
        #expect(first.sourceLine == "夸克2")
        #expect(merged.count == 3)
    }
}

@Suite struct UnifiedCoverResolverTests {
    @Test func readsPriorityFieldsFromDetail() {
        let detail: [String: JSONValue] = [
            "vod_id": .string("1"), "vod_name": .string("N"),
            "vod_pic": .string(""), "cover": .string("https://img/c.jpg"), "thumb": .string("https://img/t.jpg"),
        ]
        let line = UnifiedCoverResolver.line(line: "A", detail: detail)
        #expect(line.vodID == "1")
        #expect(line.fields["cover"] == "https://img/c.jpg")
        #expect(line.fields["vod_pic"] == nil)
        #expect(UnifiedCover.bestCover(in: line.fields)?.field == "cover")
    }

    @Test func marksProtectedResourcesFromKeys() {
        let entries = ["A": [["vod_id": .string("1"), "vod_name": .string("N"), "vod_pic": .string("https://img/a.jpg")]]]
        let lines = UnifiedCoverResolver.lines(entries: entries, protectedKeys: ["id:1"])
        #expect(lines.count == 1)
        #expect(lines[0].protectedCover)
    }

    @Test func dropsLinesWithoutIdentity() {
        let entries = ["A": [["vod_name": .string("N")]]]
        #expect(UnifiedCoverResolver.lines(entries: entries).isEmpty)
    }
}
