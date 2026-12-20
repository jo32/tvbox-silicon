import Foundation
import Testing
@testable import TVCore

/// A saved film whose source left the subscription: what to search for, and other sources' copies (#8305).
struct FavoriteSourceRecoveryTests {
    private let address = URL(string: "https://one.example/a.json")!
    private let otherAddress = URL(string: "https://two.example/b.json")!

    private func favorite(_ name: String, year: String? = nil, sourceKey: String = "src", origin: URL? = nil) -> FavoriteVideo {
        FavoriteVideo(origin: origin ?? address, sourceKey: sourceKey, sourceName: "Source", videoID: "v1", videoName: name,
                      poster: nil, posterHeaders: [:], year: year)
    }

    private func site(_ key: String, _ name: String, origin: URL? = nil) -> Site {
        Site(key: key, name: name, type: 1, api: "https://api.example/" + key, raw: ["key": .string(key)],
             provenance: SourceProvenance(origin: origin ?? address, spider: nil))
    }

    private func video(_ id: String, _ name: String, year: String? = nil) -> Video {
        var fields: [String: JSONValue] = ["vod_id": .string(id), "vod_name": .string(name)]
        if let year { fields["vod_year"] = .string(year) }
        return Video(json: fields, origin: address)!
    }

    @Test func theSearchQueryIsTheSavedTitleTrimmed() {
        #expect(FavoriteSourceRecovery.query(for: "  悲伤热带 \n") == "悲伤热带")
        #expect(FavoriteSourceRecovery.query(for: favorite(" 悲伤热带 ")) == "悲伤热带")
        #expect(FavoriteSourceRecovery.query(for: favorite("   ")).isEmpty)
        #expect(FavoriteSourceRecovery.query(for: "") == "")
    }

    @Test func wantedNamesTheTitleItsSeasonAndItsYear() {
        let film = FavoriteSourceRecovery.wanted(for: favorite("悲伤热带", year: "2026-11-25"))
        #expect(film.names.contains(TitleMatch.normalize("悲伤热带")))
        #expect(film.year == 2026)
        // A season title also matches the work itself, so another source's listing of the first season is found.
        let series = FavoriteSourceRecovery.wanted(for: favorite("种地吧 第二季", year: "2024"))
        #expect(series.names.contains(TitleMatch.normalize("种地吧 第二季")))
        #expect(series.names.contains(TitleMatch.normalize("种地吧")))
        #expect(series.year == 2024)
        // A year that isn't a year is no year.
        #expect(FavoriteSourceRecovery.wanted(for: favorite("悲伤热带", year: "即将上映")).year == nil)
        #expect(FavoriteSourceRecovery.wanted(for: favorite("悲伤热带")).year == nil)
    }

    @Test func theOriginalSourceIsTheSameAddressAndKey() {
        let saved = favorite("悲伤热带", sourceKey: "src", origin: address)
        #expect(FavoriteSourceRecovery.isOriginalSource(site("src", "Source"), of: saved))
        #expect(!FavoriteSourceRecovery.isOriginalSource(site("src", "Source", origin: otherAddress), of: saved))
        #expect(!FavoriteSourceRecovery.isOriginalSource(site("other", "Other"), of: saved))
        // A source with no provenance resolves against the favorite's own subscription address.
        let bare = Site(key: "src", name: "Source", type: 1, api: "https://api.example/src", raw: ["key": .string("src")])
        #expect(FavoriteSourceRecovery.isOriginalSource(bare, of: saved))
    }

    @Test func otherSourcesCopiesAreFoundAndRankedWithoutTheOriginal() {
        let saved = favorite("悲伤热带", year: "2026", sourceKey: "src")
        let results = [
            // The source the favorite was saved from is never listed, even if it answers.
            FavoriteSourceRecovery.Results(site: site("src", "Source"), videos: [video("o", "悲伤热带", year: "2026")]),
            FavoriteSourceRecovery.Results(site: site("aaa", "Old"), videos: [video("a", "悲伤热带", year: "2019")]),
            FavoriteSourceRecovery.Results(site: site("bbb", "New"), videos: [video("b1", "别的片", year: "2026"), video("b2", "悲傷熱帶", year: "2026")]),
            FavoriteSourceRecovery.Results(site: site("ccc", "Season"), videos: [video("c", "悲伤热带 第二季", year: "2026")]),
            FavoriteSourceRecovery.Results(site: site("ddd", "Other"), videos: [video("d", "无关的剧", year: "2026")]),
        ]
        let ranked = FavoriteSourceRecovery.candidates(in: results, for: saved, sourceOrder: ["aaa": 0, "bbb": 1, "ccc": 2])
        // The work itself in its year first (in Traditional characters, normalized), then another year, then a later
        // season; the unrelated title is left out.
        #expect(ranked.map(\.video.id) == ["b2", "a", "c"])
        #expect(ranked.map(\.site.key) == ["bbb", "aaa", "ccc"])
        // Nothing found: no copies rather than a crash.
        #expect(FavoriteSourceRecovery.candidates(in: [], for: saved).isEmpty)
        #expect(FavoriteSourceRecovery.candidates(in: [results[0]], for: saved).isEmpty)
        // Without a source order, the source key orders the copies.
        let tied = FavoriteSourceRecovery.candidates(in: [results[1], results[2]], for: saved)
        #expect(tied.map(\.site.key) == ["bbb", "aaa"])
    }
}
