import Foundation
import Testing
@testable import TVCore

@Suite struct MusicCommunityTests {
    private func track(_ platform: MusicPlatform = .qq, id: String = "001", title: String = "晴天", artists: [String] = ["周杰伦"],
                       album: String? = "叶惠美", albumID: String? = "alb") -> MusicTrack {
        var track = MusicTrack(platform: platform, songID: id, title: title, artists: artists, album: album, duration: 269,
                               artwork: URL(string: "https://y.gtimg.cn/x.jpg"))
        if let albumID { track.albumIDs = [platform: albumID] }
        return track
    }

    @Test func oneSongFromTwoCatalogsHasOneKey() {
        let qq = track(.qq, id: "001", title: "晴天", artists: ["周杰伦"])
        let netease = track(.netease, id: "186016", title: "晴天 ", artists: ["周杰伦", "Guest"])
        #expect(MusicCommunity.songKey(qq) == MusicCommunity.songKey(netease))
        #expect(MusicCommunity.songKey(qq).hasPrefix("s:") && MusicCommunity.songKey(qq).count == 18)
        #expect(MusicCommunity.songKey(qq) != MusicCommunity.songKey(track(title: "晴天 (Live)")))
        #expect(MusicCommunity.albumKey(qq)?.hasPrefix("a:") == true)
        #expect(MusicCommunity.albumKey(track(albumID: nil)) == nil, "an album no catalog opens isn't counted")
    }

    @Test func onlyCatalogSongsCount() {
        #expect(MusicCommunity.counts(track(.qq)))
        #expect(!MusicCommunity.counts(track(.server)))
        #expect(!MusicCommunity.counts(track(.local)))
        #expect(!MusicCommunity.counts(track(.spider)))
    }

    @Test func infoKeepsWhatPlaysTheSong() throws {
        var song = track(.qq, id: "001")
        song.ids[.netease] = "186016"
        song.ids[.server] = "private"
        let info = MusicCommunity.Info(song)
        #expect(info.ids == ["qq": "001", "netease": "186016"], "the listener's own server's ID never goes out")
        let back = try #require(info.track)
        #expect(back.id == "qq:001" && back.ids[.netease] == "186016" && back.albumIDs?[.qq] == "alb" && back.title == "晴天")
        let decoded = try JSONDecoder().decode(MusicCommunity.Info.self, from: JSONEncoder().encode(info))
        #expect(decoded == info)
        let insecure = MusicCommunity.Info(MusicTrack(platform: .kuwo, songID: "1", title: "a", artists: [], artwork: URL(string: "http://x/y.jpg")))
        #expect(insecure.artwork == nil)
    }

    @Test func chartAnswerDecodes() throws {
        let json = """
        {"days":7,"songs":[{"key":"s:00000000000000aa","count":3,"info":{"title":"晴天","artists":["周杰伦"],"album":"叶惠美","duration":269,
          "artwork":"https://y.gtimg.cn/x.jpg","ids":{"qq":"001"},"albumIDs":{"qq":"alb"}},
          "people":[{"id":"0123456789abcdef01234567","name":"Mei","avatar":null,"tier":"pro"}]}],
         "albums":[{"key":"a:00000000000000bb","count":2,"info":{"title":"叶惠美","artist":"周杰伦","ids":{"netease":"18"}},"people":[]}]}
        """
        let popular = try JSONDecoder().decode(MusicCommunity.Popular.self, from: Data(json.utf8))
        #expect(popular.songs.first?.info.track?.id == "qq:001")
        #expect(popular.songs.first?.summary.people.first?.isPro == true)
        let album = try #require(popular.albums.first?.info.collection)
        #expect(album.platform == .netease && album.collectionID == "18" && album.kind == .album && album.subtitle == "周杰伦")
    }

    @Test func sharedPlaylistLinks() throws {
        let url = MusicCommunity.shareURL(playlist: "Ab3dE6gH9k")
        #expect(url.absoluteString == "https://yingxia.getmegaportal.com/p/Ab3dE6gH9k")
        #expect(MusicCommunity.playlistID(in: url) == "Ab3dE6gH9k")
        #expect(MusicCommunity.playlistID(in: URL(string: "https://yingxia.getmegaportal.com/r/Ab3dE6gH9k")!) == nil)
        #expect(MusicCommunity.playlistID(in: URL(string: "https://example.com/p/Ab3dE6gH9k")!) == nil)
        let link = try #require(MusicPlaylistLinks.find(in: "听听这个歌单 https://yingxia.getmegaportal.com/p/Ab3dE6gH9k ！"))
        #expect(link.service == .yingxia && link.id == "Ab3dE6gH9k")
        #expect(MusicPlaylistLinks.find(in: "yingxia.getmegaportal.com/p/Ab3dE6gH9k")?.service == .yingxia)
    }

    @Test func sharingSendsTheFirst500CatalogSongs() {
        let tracks = (0..<520).map { track(.qq, id: "\($0)", title: "Song \($0)") }
        let playlist = MusicPlaylist(id: "8F2C-uuid/x", name: "  Night Run  ", tracks: tracks)
        let body = MusicCommunity.shareBody(playlist)
        #expect(body.tracks.count == 500 && body.tracks.first?.title == "Song 0")
        #expect(body.name == "Night Run" && body.local == "8F2C-uuidx")
    }
}
