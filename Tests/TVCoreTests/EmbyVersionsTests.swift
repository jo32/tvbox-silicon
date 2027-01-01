import Foundation
import Testing
@testable import TVCore

/// An Emby or Jellyfin item kept in several versions lists each by its picture (#3930).
struct EmbyVersionsTests {
    let server = AListServer(id: "e", name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)

    func source(_ id: String, width: Int, height: Int, range: String = "SDR", name: String = "", size: Int64 = 1_000) -> [String: Any] {
        ["Id": id, "Name": name, "Path": "/media/\(id).mkv", "Container": "mkv", "Size": NSNumber(value: size), "Protocol": "File",
         "MediaStreams": [["Type": "Audio"], ["Type": "Video", "Width": width, "Height": height, "VideoRange": range]]]
    }

    @Test func aFilmInTwoVersionsListsBothByTheirPicture() {
        let item: [String: Any] = ["Id": "m1", "Name": "Heat", "Type": "Movie", "ProductionYear": 1995, "IsFolder": false,
                                   "MediaSources": [source("m1", width: 3840, height: 1600, range: "HDR10", size: 20_000), source("s2", width: 1920, height: 800)]]
        let files = Emby.files(item, server: server)
        #expect(files.map(\.name) == ["Heat (1995) · 4K HDR.mkv", "Heat (1995) · 1080P.mkv"])
        #expect(files.map(\.id) == ["m1@m1", "m1@s2"] && files[0].size == 20_000)
        #expect(Emby.split(files[1].id) == ("m1", "s2") && Emby.split("m1") == ("m1", nil))
        // On the film's page each is an episode by its label alone.
        #expect(CloudFilesSource.versionEpisode(files[1]).hasPrefix("1080P$f|m1%40s2|"))
        // With the file's size, once it has a real one (#10533); what was watched under the plain name still resumes.
        let sized = Emby.files(["Id": "m1", "Name": "Heat", "Type": "Movie", "IsFolder": false,
                                "MediaSources": [source("m1", width: 3840, height: 1600, size: 21_460_000_000), source("s2", width: 1920, height: 800, size: 850_000_000)]], server: server)
        #expect(CloudFilesSource.versionEpisode(sized[0]).hasPrefix("4K [21.5 GB]$") && CloudFilesSource.versionEpisode(sized[1]).hasPrefix("1080P [850 MB]$"))
        #expect(EpisodeFileInfo.size("4K [21.5 GB]") == "21.5G")
    }

    /// A version the server hasn't looked into joins the line its name gives, not one called Other (#10946).
    @Test func aVersionWithoutStreamsGoesByItsName() {
        func episode(_ id: String, _ sources: [[String: Any]]) -> [String: Any] { ["Id": id, "Name": id, "Type": "Episode", "IsFolder": false, "MediaSources": sources] }
        let bare: [[String: Any]] = [["Id": "a", "Name": "4K / 5.7 Mbps, HEVC"], ["Id": "b", "Name": "1080p / 1.7 Mbps, HEVC"]]
        let lines = Emby.folder([episode("e1", [source("c", width: 3840, height: 2160), source("d", width: 1920, height: 1080)]), episode("e2", bare)], server: server).versions
        #expect(lines.map(\.label) == ["4K", "1080P"])
    }

    /// A Blu-ray kept as its folder comes as the disc's main title, an M2TS.
    @Test func aBlurayFolderPlaysAsItsStream() {
        let drive = CloudFilesDrive.alist(server)
        for path in ["/m/Steel Girl (2012)", "/m/Concert.2024"] {
            let file = Emby.file(["Id": "b", "Name": "Concert", "Type": "Movie", "IsFolder": false, "MediaSources": [["Id": "b", "Path": path, "Container": "bluray"]]], server: server)
            #expect(file?.name == "Concert.m2ts" && file.map { drive.plays($0) } == true)
        }
        #expect(Emby.type(path: "/m/Disc.ISO", container: "bluray") == "iso")
    }

    /// #10551: a library whose server keeps only a thumb or a backdrop for it still tiles with a picture, and
    /// one with no picture at all is marked to borrow its first title's poster, a bounded few at a time.
    @Test func aLibraryTilesWithWhateverPictureTheServerKeeps() {
        func library(_ tags: [String: Any], backdrop: [String] = []) -> MediaLibrary? {
            Emby.library(["Id": "lib", "Name": "Films", "CollectionType": "movies", "ImageTags": tags, "BackdropImageTags": backdrop], server: server)
        }
        #expect(library(["Primary": "p", "Thumb": "t"])?.artwork?.absoluteString == "http://emby.test/emby/Items/lib/Images/Primary?tag=p&maxWidth=640")
        #expect(library(["Thumb": "t"])?.artwork?.absoluteString == "http://emby.test/emby/Items/lib/Images/Thumb?tag=t&maxWidth=640")
        #expect(library([:], backdrop: ["b"])?.artwork?.absoluteString == "http://emby.test/emby/Items/lib/Images/Backdrop?tag=b&maxWidth=640")
        #expect(library([:])?.artwork == nil)
        let bare = (0..<15).map { MediaLibrary(id: "l\($0)", name: "L\($0)", kind: "movies") }
        let mixed = [MediaLibrary(id: "a", name: "A", kind: "movies", artwork: URL(string: "https://example.com/a.jpg")),
                     MediaLibrary(id: "b", name: "B", kind: "homevideos")] + bare
        #expect(Emby.artworkFallbackPlaces(mixed) == Array(2..<14))
    }

    @Test func subtitleFilesBesideAVideoAreOffered() throws {
        func track(_ index: Int, _ codec: String, external: Bool = true, language: String = "chi", title: String = "", isDefault: Bool = false) -> [String: Any] {
            ["Type": "Subtitle", "Index": index, "Codec": codec, "IsExternal": external, "Language": language, "Title": title, "DisplayTitle": "Track \(index)", "IsDefault": isDefault]
        }
        let item: [String: Any] = ["Id": "m1", "MediaSources": [
            ["Id": "s1", "MediaStreams": [["Type": "Video", "Index": 0], track(1, "subrip", external: false), track(2, "srt"), track(3, "ass", title: "chs&eng", isDefault: true),
                                          track(4, "PGSSUB"), track(5, "webvtt", language: "ger")]],
            ["Id": "s2", "MediaStreams": [track(7, "ssa")]]]]
        let found = Emby.subtitles(item, id: "m1", server: server)
        #expect(found.map(\.name) == ["chs&eng", "Track 2", "Track 5"] && found.map(\.language) == ["zh", "zh", "ger"])
        func value(_ subtitle: ExternalSubtitle, _ name: String) -> String? {
            URLComponents(url: subtitle.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
        }
        #expect(value(found[0], "id") == "m1#s1#3" && value(found[0], "drive") == "alist.e" && value(found[2], "name") == "subtitle.vtt")
        // The version playing has its own.
        #expect(Emby.subtitles(item, id: "m1@s2", server: server).map { value($0, "id") } == ["m1#s2#7"])
        #expect(Emby.subtitles(["Id": "m1"], id: "m1", server: server).isEmpty)
    }
}

/// A server that sends the player to another host keeps the account's token to itself.
@Test func theTokenStaysWithTheServer() {
    var original = URLRequest(url: URL(string: "http://emby.example:8096/Videos/1/stream")!)
    original.setValue("secret", forHTTPHeaderField: "X-Emby-Token")
    var moved = original
    moved.url = URL(string: "https://cdn.example/file")
    #expect(MediaServerRedirect.request(moved, from: original).value(forHTTPHeaderField: "X-Emby-Token") == nil)
    moved.url = URL(string: "https://emby.example/Videos/1/stream")
    #expect(MediaServerRedirect.request(moved, from: original).value(forHTTPHeaderField: "X-Emby-Token") == "secret")
    // The same host stepped down from HTTPS to plain HTTP gets no token either.
    var secure = URLRequest(url: URL(string: "https://emby.example/Videos/1/stream")!)
    secure.setValue("secret", forHTTPHeaderField: "X-Emby-Token")
    var clear = secure
    clear.url = URL(string: "http://emby.example/Videos/1/stream")
    #expect(MediaServerRedirect.request(clear, from: secure).value(forHTTPHeaderField: "X-Emby-Token") == nil)
    // Stepping up to HTTPS on the same host keeps it, as a share that redirects to its secure address needs.
    #expect(MediaServerRedirect.request(secure, from: clear).value(forHTTPHeaderField: "X-Emby-Token") == "secret")
}

/// Plex's token goes the same way: kept on its own host, taken off when playback moves to another.
@Test func thePlexTokenStaysWithTheServer() {
    var original = URLRequest(url: URL(string: "http://plex.example:32400/library/parts/1/file.mp4")!)
    original.setValue("secret", forHTTPHeaderField: "X-Plex-Token")
    var moved = original
    moved.url = URL(string: "https://cdn.example/file.mp4")
    #expect(MediaServerRedirect.request(moved, from: original).value(forHTTPHeaderField: "X-Plex-Token") == nil)
    moved.url = URL(string: "https://plex.example/library/parts/1/file.mp4")
    #expect(MediaServerRedirect.request(moved, from: original).value(forHTTPHeaderField: "X-Plex-Token") == "secret")
}
