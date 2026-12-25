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

    @Test func songsAddUpAndChaptersDoNot() {
        let year = store()
        for _ in 0..<3 { year.played(track("晴天"), at: day(3, 1)) }
        year.played(track("Mine", .server, artwork: "https://music.example/cover"), at: day(3, 2))
        let book = ReadingCommunity.Book(NovelBook(sourceKey: "https://books.example", url: "/1", name: "三体", author: "刘慈欣"))
        for part in ["0", "1", "1", "0"] { year.read(book, part: part, at: day(4, 1)) }
        let summary = year.log(2026).summary
        #expect(summary.plays == 4 && summary.songs.first?.title == "晴天" && summary.songs.first?.detail == "A / B")
        #expect(summary.songs.last?.artwork == nil, "the listener's own server isn't named")
        #expect(summary.chapters == 2 && summary.novels.first?.detail == "刘慈欣")
    }

    @Test func seedingAgainChangesNothing() {
        let year = store()
        var seen = entry("Show", "第3集", at: day(5, 1))
        seen.watchedEpisodes = ["line\u{1F}第1集", "line\u{1F}第2集"]
        var book = NovelLibrary.ShelfBook(book: NovelBook(sourceKey: "https://books.example", url: "/1", name: "三体"), added: day(5, 1), chapterIndex: 9, chapterTitle: "十", updated: day(5, 9))
        let comic = MangaLibrary.Progress(comic: MangaComic(id: "1", sourceKey: "c", title: "Vagabond"), chapterID: "c3", chapterTitle: "3", chapterIndex: 2,
                                          chapterCount: 9, page: 0, pageCount: 9, updated: day(6, 1))
        var read = MangaLibrary.ReadChapters()
        read.mark("c1", of: comic.id); read.mark("c2", of: comic.id)
        func seed() {
            year.seed(history: [seen, entry("Old", "HD", at: day(5, 1, year: 2025))], songs: [MusicHistoryEntry(track: track("晴天"), playedAt: day(5, 2))],
                      novels: [book], comics: [comic], readChapters: read)
        }
        seed()
        let first = year.log(2026)
        #expect(first.summary.episodes == 3 && first.summary.plays == 1 && first.summary.novels.first?.count == 10 && first.summary.comics.first?.count == 3)
        #expect(!first.items.values.contains { $0.title == "Old" } && year.log(2025).summary.videos.map(\.title) == ["Old"])
        seed()
        #expect(year.log(2026) == first)
        // Skipping ahead in a book the log knows counts the chapter reached, not those jumped over.
        book.chapterIndex = 500; book.updated = day(7, 1)
        seed()
        #expect(year.log(2026).summary.novels.first?.count == 11)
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

    @Test func aProfileWithSongsAndBooksDecodes() throws {
        let json = #"{"id":"a","name":"Mei","avatar":null,"tier":"pro","providers":[],"points":{"total":1,"days":1,"sent":0,"fixed":0,"adopted":0,"pullRequests":0},"history":true,"watched":{"count":0,"items":[]},"listened":{"count":1,"items":[{"key":"s:1","last":1,"plays":3,"info":{"title":"晴天","artists":["周杰伦"],"ids":{"qq":"1"}}}]},"read":{"count":1,"items":[{"key":"n:1","kind":"novel","title":"三体","author":null,"cover":null,"last":1,"chapter":3,"chapters":36}]}}"#
        let profile = try JSONDecoder().decode(Audience.Profile.self, from: Data(json.utf8))
        #expect(profile.listened?.items.first?.info.track != nil && profile.read?.items.first?.isNovel == true && profile.read?.items.first?.chapters == 36)
    }
}
