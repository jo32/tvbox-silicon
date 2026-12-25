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
    }

    @Test func oneItemIsAskedWithItsMediaSources() {
        // The film's page and its stream read the item on its own; without Fields a third-party
        // server answers with no MediaSources and the page offers no version to pick (#9643).
        #expect(Emby.itemFields.split(separator: ",").contains("MediaSources"))
        #expect(Emby.itemFields.split(separator: ",").contains("Container"))
    }

    @Test func oneVersionStaysOneFile() {
        let item: [String: Any] = ["Id": "m1", "Name": "Heat", "Type": "Movie", "IsFolder": false, "MediaSources": [source("m1", width: 3840, height: 2160)]]
        #expect(Emby.files(item, server: server).map(\.id) == ["m1"])
        let series: [String: Any] = ["Id": "s", "Name": "Show", "Type": "Series", "IsFolder": true]
        #expect(Emby.files(series, server: server).map(\.id) == ["s"])
    }

    @Test func versionsThatReadTheSameAddTheirNames() {
        let labels = Emby.versionLabels([source("a", width: 1920, height: 1080, name: "Director's Cut"), source("b", width: 1920, height: 1080, name: "Theatrical"),
                                         source("c", width: 0, height: 0, name: "Remux"), source("d", width: 0, height: 0)])
        #expect(labels == ["1080P Director's Cut", "1080P Theatrical", "Remux", "4"])
    }

    @Test func aVersionReportsItsItemAndMediaSource() throws {
        let (path, body) = Emby.request(id: "m1@s2", MediaServerReport(event: .stop, position: 10, duration: 100))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(path == "/Sessions/Playing/Stopped" && json["ItemId"] as? String == "m1" && json["MediaSourceId"] as? String == "s2")
        let plain = try #require(JSONSerialization.jsonObject(with: Emby.request(id: "m1", MediaServerReport(event: .stop, position: 10, duration: 100)).1) as? [String: Any])
        #expect(plain["ItemId"] as? String == "m1" && plain["MediaSourceId"] == nil)
    }
}
