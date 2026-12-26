import Foundation
import Testing
@testable import TVCore

@Suite struct RecapTests {
    private var calendar: Calendar { var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!; return calendar }
    private func day(_ month: Int, _ day: Int, year: Int = 2026) -> Date { calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))! }

    private func logs() -> [YearLog] {
        var old = YearLog(year: 2025), log = YearLog(year: 2026)
        old.add(.video, key: "v:show", title: "Show", match: "s|show", parts: ["1", "2"], at: day(11, 1, year: 2025), calendar: calendar)
        log.add(.video, key: "v:show", title: "Show", parts: ["3"], at: day(2, 1), calendar: calendar)
        log.add(.video, key: "v:show2", title: "Show Season 2", match: "s|show2", parts: ["1", "2"], at: day(3, 1), calendar: calendar)
        log.add(.video, key: "v:film", title: "Film", match: "s|film", parts: ["HD"], at: day(1, 5), calendar: calendar)
        log.add(.video, key: "v:unknown", title: "Home Video", parts: ["clip"], at: day(6, 5), calendar: calendar)
        for _ in 0..<3 { log.add(.song, key: "a", title: "Song", detail: "One / Two", parts: [String](), at: day(4, 1), calendar: calendar) }
        log.add(.novel, key: "n:1", title: "Novel", detail: "Writer", parts: ["1", "2"], at: day(5, 1), calendar: calendar)
        return [old, log]
    }
    private func material(_ logs: [YearLog]) async -> Recap.Material {
        await Recap.material(logs) { item in
            switch item.title {
            case "Show", "Show Season 2": Recap.Title(work: "tv:1", name: "The Show", poster: URL(string: "https://image.tmdb.org/a.jpg"))
            case "Film": Recap.Title(work: "movie:2", name: "The Film", poster: URL(string: "https://image.tmdb.org/b.jpg"))
            default: nil
            }
        }
    }
    private func json(_ body: Recap.Body) throws -> [String: Any] { try JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as! [String: Any] }

    @Test func aYearIsWhatTheLogHolds() async throws {
        let material = await material([logs()[1]])
        #expect(material.titles.map(\.work) == ["tv:1", "movie:2"] && material.titles[0].episodes == 3, "two seasons are one show")
        #expect(material.movies == 2 && material.shows == 1 && material.episodes == 3, "a title TMDB doesn't know still counts")
        let body = try json(Recap.body(.year, material, draft: Recap.Draft(), now: day(12, 24)))
        #expect(body["year"] as? Int == 2026 && body["kind"] as? String == "year" && (body["months"] as? [Int])?.prefix(3) == [1, 1, 1])
        #expect((body["first"] as? [String: Any])?["work"] as? String == "movie:2" && (body["last"] as? [String: Any])?["work"] as? String == "tv:1")
        #expect((body["songs"] as? [[String: Any]])?.first?["artists"] as? [String] == ["One", "Two"])
        #expect(!String(decoding: try JSONEncoder().encode(Recap.body(.year, material, draft: Recap.Draft())), as: UTF8.self).contains("Home Video"), "an unknown title is never named")
    }

    @Test func aPersonalRecapAddsTheYearsUpAndFollowsTheChoices() async throws {
        var material = await material(logs())
        #expect(material.titles[0].episodes == 5 && material.year == 2026)
        material.recommended = [Recap.Title(work: "movie:9", name: "Loved", note: "See it")]
        var draft = Recap.Draft()
        draft.title = " Late Nights "; draft.opensWithRecommended = true; draft.hidden = [.songs, .months]; draft[picked: .wall] = ["movie:2", "gone", "tv:1"]
        let body = try json(Recap.body(.profile, material, draft: draft))
        #expect(body["title"] as? String == "Late Nights" && body["year"] == nil && body["months"] == nil && body["first"] == nil)
        #expect(body["topKind"] as? String == "recommended" && (body["top"] as? [[String: Any]])?.first?["note"] as? String == "See it")
        #expect(body["watched"] as? [String] == ["movie:2", "tv:1"], "in the order they were picked")
        #expect((body["songs"] as? [Any])?.isEmpty == true && (body["totals"] as? [String: Int])?["songs"] == nil, "a hidden section isn't counted either")
        draft.hidden = Set(Recap.Section.allCases)
        #expect(Recap.body(.profile, material, draft: draft).isEmpty)
        #expect(try JSONDecoder().decode(Recap.Draft.self, from: JSONEncoder().encode(draft)) == draft)
    }

    @Test func theAccountAddsWhatTheDeviceMissed() async throws {
        var material = await material([logs()[1]])
        func item(_ work: String, _ progress: Double, _ date: Date, episode: Int? = nil) throws -> Audience.Profile.Watched {
            try JSONDecoder().decode(Audience.Profile.Watched.self, from: JSONSerialization.data(withJSONObject:
                ["work": work, "last": date.timeIntervalSince1970, "progress": progress, "episode": episode as Any? ?? NSNull()]))
        }
        let watched = try [item("tv:1", 100, day(12, 1), episode: 9), item("tv:3", 100, day(12, 20), episode: 1), item("movie:4", 17, day(12, 21)),
                           item("tv:5", 5, day(12, 2), episode: 4), item("movie:6", 90, day(12, 3, year: 2025)), item("movie:7", 90, day(12, 4))]
        await Recap.add(watched, years: 2026...2026, to: &material, calendar: calendar) { $0.work == "movie:7" ? nil : Recap.Title(work: $0.work, name: $0.work, poster: URL(string: "https://image.tmdb.org/\($0.work).jpg")) }
        #expect(material.titles.map(\.work) == ["tv:1", "tv:3", "tv:5", "movie:2", "movie:4"], "last year's and unknown ones stay out, a barely started one is last")
        #expect(material.titles[0].episodes == 3 && material.titles[1].episodes == 0, "the device's own count stays")
        #expect(material.shows == 3 && material.movies == 2 && material.months[11] == 2)
        #expect(!Recap.titles(.wall, of: material, draft: Recap.Draft()).contains { $0.work == "movie:4" }, "never picked by itself")
        var draft = Recap.Draft(); draft[picked: .top] = ["movie:4"]
        #expect(Recap.titles(.top, of: material, draft: draft).map(\.work) == ["movie:4"])
    }

    @Test func aSearchTakesOnlyTheOneClearAnswer() {
        func result(_ id: Int, _ name: String, _ year: Int?) -> TMDBMatch.SearchResult {
            TMDBMatch.SearchResult(mediaType: .movie, id: id, name: name, originalName: nil, year: year, poster: nil, backdrop: nil, overview: nil, sources: 0)
        }
        let results = [result(1, "Dune", 2021), result(2, "Dune", 1984), result(3, "Dune World", 2021)]
        #expect(RecapTitles.only(results, named: "Dune", year: 2021)?.id == 1)
        #expect(RecapTitles.only(results, named: "Dune", year: nil) == nil, "two films have the name")
        #expect(RecapTitles.only(results, named: "Dune", year: 2010) == nil)
        #expect(RecapTitles.only(results, named: "dune world", year: nil)?.id == 3)
    }

    @Test func aLogFromBeforeStillReads() throws {
        let old = #"{"year":2026,"items":{"v:a":{"kind":"video","title":"A","first":0,"last":0,"months":{"1":1},"parts":["1"]}}}"#
        #expect(try JSONDecoder().decode(YearLog.self, from: Data(old.utf8)).items["v:a"]?.match == nil)
    }
}
