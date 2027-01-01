import Foundation
import Testing
@testable import TVCore

@MainActor @Suite struct YearLogTests {
    private var calendar: Calendar { var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!; return calendar }
    private func day(_ month: Int, _ day: Int, year: Int = 2026) -> Date { calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))! }
    private func store() -> YearLogStore {
        YearLogStore(folder: FileManager.default.temporaryDirectory.appending(path: "year-\(UUID().uuidString)"), calendar: calendar)
    }
    private func entry(_ title: String, _ episode: String, at date: Date, progress: Double = 0.9, source: String = "s", poster: String? = nil) -> PlaybackHistoryEntry {
        let context = PlaybackHistoryContext(origin: URL(string: "https://a.example")!, sourceKey: source, sourceName: source, videoID: title, videoName: title,
                                             poster: poster.flatMap(URL.init(string:)), episodeID: episode, episodeName: episode, episodeFlag: "line")
        return PlaybackHistoryEntry(context: context, position: 1000 * progress, duration: 1000, updatedAt: date)
    }
    private func track(_ title: String, _ platform: MusicPlatform = .qq, artwork: String = "https://y.gtimg.cn/x.jpg") -> MusicTrack {
        MusicTrack(platform: platform, songID: title, title: title, artists: ["A", "B"], album: nil, duration: 200, artwork: URL(string: artwork))
    }

    @Test func episodesCountOnceInTheirMonth() {
        let year = store()
        year.watched(entry("Show", "第1集", at: day(1, 5)))
        year.watched(entry("Show", "第01集", at: day(1, 6), source: "other"))
        year.watched(entry("Show", "第2集", at: day(2, 1), progress: 0.2))
        year.watched(entry("Show", "第2集", at: day(2, 1)))
        year.watched(entry("Film", "HD", at: day(2, 3)))
        let summary = year.log(2026).summary
        #expect(summary.videos.map(\.title) == ["Show", "Film"])
        #expect(summary.videos[0].months == [1: 1, 2: 1] && summary.episodes == 2, "one episode from two sources counts once; a fifth of one doesn't")
        #expect(summary.months == [1, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(summary.first?.title == "Show" && summary.last?.title == "Film")
    }

    @Test func removingForgetsAndFilesKeepTheYear() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "year-\(UUID().uuidString)")
        let year = YearLogStore(folder: folder, calendar: calendar)
        let kept = entry("Kept", "第1集", at: day(1, 5)), gone = entry("Gone", "第1集", at: day(1, 5))
        year.watched(kept); year.watched(gone); year.played(track("晴天"), at: day(1, 6))
        year.forgetVideos([gone.context]); year.forgetAll(.song)
        year.save(); await year.written()
        let read = YearLogStore(folder: folder, calendar: calendar)
        #expect(read.years == [2026] && read.log(2026) == year.log(2026) && read.log(2026).items.count == 1)
        read.records = { false }
        read.watched(gone)
        #expect(read.log(2026).items.count == 1, "another profile's year isn't kept")
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func aDamagedYearIsKeptBeforeSaving() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "year-\(UUID().uuidString)")
        let target = folder.appending(path: "2026.json")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = YearLogStore(folder: folder, calendar: calendar)
        first.watched(entry("Show", "第1集", at: day(1, 5)))
        first.save(); await first.written()
        let bytes = try! Data(contentsOf: target)
        let broken = Data(bytes.prefix(bytes.count / 2))
        try! broken.write(to: target, options: .atomic)

        let read = YearLogStore(folder: folder, calendar: calendar)
        #expect(read.log(2026).items.isEmpty)
        #expect(DamagedFile.exists(beside: target))
        let kept = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).first { $0.hasPrefix("2026.json.corrupt-") }
        #expect(kept != nil && (try? Data(contentsOf: folder.appending(path: kept!))) == broken)
        #expect(read.years == [2026], "the recovery copy isn't listed as another year")

        read.watched(entry("New", "第1集", at: day(2, 5)))
        read.save(); await read.written()
        let reread = YearLogStore(folder: folder, calendar: calendar)
        #expect(reread.log(2026).items.values.map(\.title) == ["New"])
        #expect(DamagedFile.exists(beside: target), "the damaged bytes stay recoverable")
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func onlyPublicBooksAreSent() {
        func novel(_ key: String, cover: String = "") -> ReadingCommunity.Book { .init(NovelBook(sourceKey: key, url: "/1", name: "三体", author: "刘慈欣 著", cover: cover)) }
        func comic(_ key: String, cover: String = "https://img.example/a.jpg") -> ReadingCommunity.Book { .init(MangaComic(id: "1", sourceKey: key, title: "Vagabond", cover: cover)) }
        #expect(novel("https://books.example").isPublic && comic("source").isPublic)
        #expect(!novel(NovelLibrary.localSourceKey).isPublic && !novel("http://192.168.1.5:8080").isPublic && !novel("http://nas.local").isPublic)
        #expect(!comic(ComicFiles.sourceKey).isPublic && !comic("komga-0123456789ab").isPublic && !comic("s", cover: "http://10.0.0.2/a.jpg").isPublic)
        #expect(comic("s", cover: "https://img.example/a.jpg?token=1").cover == nil && comic("s", cover: "http://img.example/a.jpg").cover == nil)
        #expect(comic("s").cover != nil && comic("a").key == comic("b").key && comic("a").key.hasPrefix("c:") && comic("a").key.count == 18)
        #expect(novel("https://a.example").key == novel("https://b.example").key && novel("https://a.example").key.hasPrefix("n:"))
    }

    @Test func recapSearchDropsTheSeasonASourceListed() {
        // A logged title keeps the source's season suffix; TMDB knows the work without it (#11646).
        let fifth = RecapTitles.searchName("JOJO的奇妙冒险 第五季")
        #expect(fifth.name == "JOJO的奇妙冒险" && fifth.later)
        #expect(RecapTitles.searchName("蜘蛛侠：英雄无归").name == "蜘蛛侠：英雄无归")
        func result(_ id: Int, _ name: String, _ year: Int?) -> TMDBMatch.SearchResult {
            TMDBMatch.SearchResult(mediaType: .tv, id: id, name: name, originalName: nil, year: year,
                                   poster: nil, backdrop: nil, overview: nil, sources: 0)
        }
        let found = [result(1, "JOJO的奇妙冒险", 2012), result(2, "JOJO的奇妙冒险", 2024)]
        #expect(RecapTitles.only(found, named: "JOJO的奇妙冒险", year: 2018, later: true)?.id == 1, "the fifth season is from 2018, the show from 2012")
        #expect(RecapTitles.only(found, named: "JOJO的奇妙冒险", year: nil) == nil, "two of the name, no year: still not guessed")
    }

}
