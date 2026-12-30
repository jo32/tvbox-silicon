import Foundation
import Testing
@testable import TVCore

/// #3673's review: Emby, Jellyfin and Plex posters show, but no token is kept with them.
struct MediaServerArtworkTests {
    let emby = AListServer(id: "e", name: "Emby", address: "http://nas:8096/emby", username: "me", password: "pw", kind: .emby)
    let plex = AListServer(id: "p", name: "Plex", address: "https://plex.example", password: "plex-tok", kind: .plex)
    let alist = AListServer(id: "a", name: "AList", address: "http://nas:5244", password: "pw", kind: .alist)

    @Test func tokensLeaveAddressesAndOtherQueriesStay() {
        let emby = URL(string: "http://nas:8096/emby/Items/1/Images/Primary?tag=t&maxHeight=240&api_key=secret")!
        #expect(MediaServerArtwork.stripped(emby).absoluteString == "http://nas:8096/emby/Items/1/Images/Primary?tag=t&maxHeight=240")
        let plex = URL(string: "https://plex.example/library/metadata/1/thumb/2?X-Plex-Token=secret")!
        #expect(MediaServerArtwork.stripped(plex).absoluteString == "https://plex.example/library/metadata/1/thumb/2")
        let other = URL(string: "https://img.example/p.jpg?w=400&token=keep")!
        #expect(MediaServerArtwork.stripped(other) == other)
    }

    @Test func historyNeverKeepsAToken() throws {
        let poster = URL(string: "http://nas:8096/emby/Items/1/Images/Primary?tag=t&api_key=secret")!
        let context = PlaybackHistoryContext(origin: URL(string: "yingxia-cloud://files")!, sourceKey: "cloud", sourceName: "Emby",
                                             videoID: "1", videoName: "Film", poster: poster, episodeID: "1", episodeName: "Film", episodeFlag: "")
        #expect(context.poster?.absoluteString == "http://nas:8096/emby/Items/1/Images/Primary?tag=t")
        let data = try JSONEncoder().encode(context)
        #expect(!String(decoding: data, as: UTF8.self).contains("secret"))

        // History saved before the fix: the token goes as it is read, and the rest is as saved.
        var old = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        old["poster"] = poster.absoluteString
        old["year"] = "2016"
        let read = try JSONDecoder().decode(PlaybackHistoryContext.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(read.poster == context.poster && read.year == "2016" && read.videoName == "Film" && read.id == context.id)
        #expect(PosterResource(url: poster).url == context.poster)
    }
}
