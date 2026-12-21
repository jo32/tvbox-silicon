import Foundation
import Testing
@testable import TVCore

/// What the comic page shows about a comic: a clean update day whatever a source packs into it, and the tag groups
/// sorted into creators, status, genres and the rest.
@Suite struct MangaDetailFactsTests {
    @Test func updateTimeShowsOnlyTheDay() {
        // A follow-updates marker: day | chapter id | language.
        #expect(MangaDetails.displayDate("2026-12-17|d32cb74e-f471-4a96-8775-55aef96f026d|id") == "2026-12-17")
        #expect(MangaDetails.displayDate("2026-12-17T10:22:33+00:00") == "2026-12-17")
        #expect(MangaDetails.displayDate("2026-12-17 10:22") == "2026-12-17")
        #expect(MangaDetails.displayDate(" 2026-12-17 ") == "2026-12-17")
        #expect(MangaDetails.displayDate("1766000000000") == MangaDetails.dayText(Date(timeIntervalSince1970: 1_766_000_000)))
        #expect(MangaDetails.displayDate("1766000000") == MangaDetails.dayText(Date(timeIntervalSince1970: 1_766_000_000)))
        // A source's own words and an empty value pass through.
        #expect(MangaDetails.displayDate("昨天") == "昨天")
        #expect(MangaDetails.displayDate("") == "")
        #expect(MangaDetails.displayDate("|") == "")
    }

    @Test func scriptDetailsCarryACleanUpdateTime() throws {
        let details = try MangaDetails(["title": "A", "updateTime": "2026-12-17|abc|en", "chapters": ["1": "1"]], id: "a", source: "s")
        #expect(details.updateTime == "2026-12-17")
    }

    @Test func sortsTagGroups() {
        let facts = MangaDetailFacts(tags: [
            (name: "Tags", values: ["Action", "Romance", "action"]),
            (name: "Status", values: ["ongoing"]),
            (name: "Authors", values: ["Kaede"]),
            (name: "Artists", values: ["Kakara", "Kaede"]),
            (name: "female", values: ["glasses"]),
        ])
        #expect(facts.genres.map(\.value) == ["Action", "Romance"])
        #expect(facts.genres.first?.namespace == "Tags")
        #expect(facts.status == .init(namespace: "Status", value: "ongoing"))
        // An artist who also wrote it is named once.
        #expect(facts.creators.map(\.value) == ["Kaede", "Kakara"])
        #expect(facts.creators.map(\.namespace) == ["Authors", "Artists"])
        #expect(facts.groups.map(\.name) == ["female"])
        // Chinese group names too.
        let chinese = MangaDetailFacts(tags: [(name: "作者", values: ["小明"]), (name: "标签", values: ["热血"]), (name: "状态", values: ["连载中"])])
        #expect(chinese.creators.map(\.value) == ["小明"])
        #expect(chinese.genres.map(\.value) == ["热血"])
        #expect(chinese.status?.value == "连载中")
    }

    @Test func statusWords() {
        #expect(MangaStatus("ongoing") == .ongoing)
        #expect(MangaStatus("Publishing finished") == .completed)
        #expect(MangaStatus("On hiatus") == .hiatus)
        #expect(MangaStatus("Cancelled") == .discontinued)
        #expect(MangaStatus("連載中") == .ongoing)
        #expect(MangaStatus("weekly") == .unknown)
        #expect(MangaStatus.text(" weekly ") == "weekly")
    }
}
