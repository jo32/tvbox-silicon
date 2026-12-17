import Foundation
import Testing
@testable import TVCore

/// The artist page's albums and All Songs order (#7269).
struct MusicDiscographyTests {
    private func album(_ title: String, by artist: String?, songs: Int?, year: String?, id: String? = nil) -> MusicCollection {
        MusicCollection(kind: .album, platform: .qq, collectionID: id ?? title, title: title, subtitle: artist, trackCount: songs, year: year)
    }

    @Test func keepsTheArtistsOwnReleasesNewestFirstAndSplitsOffSingles() {
        let found = [
            album("H.E.R.", by: "H.E.R.", songs: 21, year: "2017"),
            album("Back of My Mind (Explicit)", by: "H.E.R.", songs: 21, year: "2021"),
            album("Back of My Mind", by: "H.E.R.", songs: 21, year: "2021", id: "clean"),
            album("Hard Place", by: "H.E.R.", songs: 8, year: "2018"),
            album("Hard Place (Single Version)", by: "H.E.R.", songs: 1, year: "2019"),
            album("Come Through (Explicit)", by: "H.E.R. / Chris Brown", songs: 1, year: "2021"),
            album("Closer (feat. H.E.R.)", by: "Saweetie / H.E.R.", songs: 1, year: "2022"),
            // Someone else's, and one that only mentions her in its title.
            album("Her", by: "Someone Else", songs: 10, year: "2024"),
            album("For H.E.R.", by: "Tribute Band", songs: 12, year: "2023"),
            // Volume 1 has no year: after the dated ones.
            album("H.E.R. Volume 1", by: "H.E.R.", songs: 7, year: nil),
            MusicCollection(kind: .playlist, platform: .qq, collectionID: "p", title: "Best of H.E.R.", subtitle: "H.E.R."),
        ]
        let discography = MusicDiscography.of("H.E.R.", in: found)
        #expect(discography.albums.map(\.title) == ["Back of My Mind (Explicit)", "Hard Place", "H.E.R.", "H.E.R. Volume 1"])
        #expect(discography.singles.map(\.title) == ["Closer (feat. H.E.R.)", "Come Through (Explicit)", "Hard Place (Single Version)"])
        #expect(discography.count == 7)
        #expect(discography.all.first?.title == "Back of My Mind (Explicit)")
    }

    @Test func namesCompareIgnoringCaseAndWidth() {
        let found = [album("范特西", by: "周杰伦", songs: 10, year: "2001"), album("Ｊａｙ", by: "ＪＡＹ ＣＨＯＵ", songs: 10, year: "2000")]
        #expect(MusicDiscography.of("周杰伦", in: found).albums.map(\.title) == ["范特西"])
        #expect(MusicDiscography.of("Jay Chou", in: found).albums.map(\.title) == ["Ｊａｙ"])
        #expect(MusicDiscography.of("", in: found).isEmpty)
    }

    @Test func loadsFromTheFirstCatalogThatListsTheArtist() async {
        let qq = StubAlbums(platform: .qq, pages: [[album("Nothing Here", by: "Other", songs: 9, year: "2020")]])
        let netease = StubAlbums(platform: .netease, pages: [[album("七里香", by: "周杰伦", songs: 10, year: "2004")],
                                                               [album("Mojito", by: "周杰伦", songs: 1, year: "2020")]])
        let discography = await MusicDiscography.load("周杰伦", from: [qq, netease])
        #expect(discography.albums.map(\.title) == ["七里香"])
        #expect(discography.singles.map(\.title) == ["Mojito"])
        #expect(qq.asked == [1, 2])
        #expect(netease.asked == [1, 2])
    }

    @Test func latestPutsNewestFirstAndUndatedLast() {
        func song(_ id: String, _ year: Int?) -> MusicTrack {
            var track = MusicTrack(platform: .qq, songID: id, title: id, artists: ["A"])
            track.year = year
            return track
        }
        let popular = [song("a", 2001), song("b", nil), song("c", 2020), song("d", 2001), song("e", 2024)]
        #expect(MusicArtistSongOrder.popular.sorted(popular).map(\.title) == ["a", "b", "c", "d", "e"])
        #expect(MusicArtistSongOrder.latest.sorted(popular).map(\.title) == ["e", "c", "a", "d", "b"])
    }

    @Test func latestDatesASongByItsAlbumWhenItsCatalogDidNot() {
        func song(_ id: String, album: String?, year: Int? = nil) -> MusicTrack {
            var track = MusicTrack(platform: .netease, songID: id, title: id, artists: ["周杰伦"], album: album)
            track.year = year
            return track
        }
        let releases = MusicDiscography.of("周杰伦", in: [album("范特西", by: "周杰伦", songs: 10, year: "2001"),
                                                     album("叶惠美", by: "周杰伦", songs: 11, year: "2003"),
                                                     album("Mojito", by: "周杰伦", songs: 1, year: "2020")])
        let popular = [song("晴天", album: "叶惠美"), song("简单爱", album: "范特西"), song("未知", album: nil),
                       song("Mojito", album: "Mojito (Live)"), song("说好不哭", album: "单曲", year: 2019)]
        #expect(MusicArtistSongOrder.latest.sorted(popular, releases: releases).map(\.title) == ["Mojito", "说好不哭", "晴天", "简单爱", "未知"])
        #expect(MusicArtistSongOrder.canDate(popular, releases: nil))
        #expect(!MusicArtistSongOrder.canDate([song("晴天", album: "叶惠美")], releases: nil))
        #expect(MusicArtistSongOrder.canDate([song("晴天", album: "叶惠美")], releases: releases))
    }
}

private final class StubAlbums: MusicCollectionSource, @unchecked Sendable {
    let platform: MusicPlatform
    let pages: [[MusicCollection]]
    private let lock = NSLock()
    private var _asked: [Int] = []
    var asked: [Int] { lock.withLock { _asked } }
    init(platform: MusicPlatform, pages: [[MusicCollection]]) { self.platform = platform; self.pages = pages }
    func searchCollections(_ query: String, kind: MusicCollection.Kind, page: Int) async throws -> [MusicCollection] {
        lock.withLock { _asked.append(page) }
        return page <= pages.count ? pages[page - 1] : []
    }
    func tracks(of collection: MusicCollection) async throws -> [MusicTrack] { [] }
}
