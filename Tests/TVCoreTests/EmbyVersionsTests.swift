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

    /// A season's episodes, each in several files (#9643): a line per version, every line with every episode.
    @Test func aSeasonsVersionsAreLinesThatKeepEveryEpisode() {
        func episode(_ number: Int, _ sources: [[String: Any]]) -> [String: Any] {
            ["Id": "e\(number)", "Name": "Part", "Type": "Episode", "IndexNumber": number, "SeriesName": "Show", "IsFolder": false, "MediaSources": sources]
        }
        let items = [episode(1, [source("a", width: 3840, height: 2160, range: "HDR10", name: "Show.S01E01.DV"), source("b", width: 3840, height: 2160, range: "HDR10", name: "Show.S01E01.HDR"),
                                 source("c", width: 1920, height: 1080)]),
                     episode(2, [source("d", width: 1920, height: 1080)]),
                     episode(3, [source("e", width: 3840, height: 2160, range: "HDR10"), source("f", width: 1920, height: 1080)])]
        let folder = Emby.folder(items, server: server)
        // The folder's own line is as it was, so what was watched on it resumes.
        #expect(folder.files.map(\.id) == ["e1", "e2", "e3"] && folder.files.map(\.name) == ["1. Part.mkv", "2. Part.mkv", "3. Part.mkv"])
        #expect(folder.versions.map(\.label) == ["4K HDR", "4K HDR (2)", "1080P"])
        #expect(folder.versions.map { $0.files.map(\.id) } == [["e1@a", "e2", "e3@e"], ["e1@b", "e2", "e3"], ["e1@c", "e2", "e3@f"]])
        #expect(folder.versions.allSatisfy { $0.files.map(\.name) == folder.files.map(\.name) })
        #expect(Emby.folder([items[1]], server: server).versions.isEmpty)
        // Each version line's episodes say their file's size (#10533), though their names carry no " · ";
        // the folder's own line keeps its names, so what was watched on it resumes.
        let sized = Emby.folder([episode(1, [source("a", width: 3840, height: 2160, size: 2_100_000_000),
                                             source("c", width: 1920, height: 1080, size: 850_000_000)])], server: server)
        #expect(CloudFilesSource.episode(sized.versions[0].files[0]).hasPrefix("1. Part [2.1 GB]$"))
        #expect(CloudFilesSource.episode(sized.versions[1].files[0]).hasPrefix("1. Part [850 MB]$"))
        #expect(CloudFilesSource.episode(sized.files[0]).hasPrefix("1. Part$"))
    }

    /// A server that lists one version an episode and names the others on the episode's own page (#10243).
    @Test func versionsOnlyOnAnEpisodesPageAreFound() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OneVersionLists.self]
        let folder = try await Emby(session: URLSession(configuration: configuration)).folder(server, id: "season")
        #expect(folder.files.map(\.id) == ["e1", "e2", "e3"] && folder.versions.map(\.label) == ["1080P", "4K"])
        #expect(folder.versions.last?.files.map(\.id) == ["e1@e1-4k", "e2@e2-4k", "e3@e3-4k"])
    }

    /// A server that answers a series with all its episodes: its seasons are asked for by name (#10373).
    @Test func aSeriesGivenFlatListsItsSeasons() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FlatSeries.self]
        let emby = Emby(session: URLSession(configuration: configuration))
        let series = try await emby.folder(server, id: "series")
        #expect(series.files.map(\.name) == ["Season 1", "Season 2"] && series.files.allSatisfy(\.isFolder) && series.versions.isEmpty)
        #expect(try await emby.folder(server, id: "s2").files.map(\.id) == ["s2e1", "s2e2"])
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

    /// Emby 4.11 says a search found 0 beside what it found: the next page was never asked for.
    @Test func aSearchWhoseTotalIsMissingGoesOn() {
        let zero: [String: Any] = ["TotalRecordCount": 0]
        #expect(Emby.total(zero, start: 0, limit: 60, count: 60) == 61 && Emby.total(zero, start: 60, limit: 60, count: 60) == 121)
        // A page that isn't full is the last one, and so is an empty one.
        #expect(Emby.total(zero, start: 60, limit: 60, count: 7) == 67 && Emby.total(zero, start: 60, limit: 60, count: 0) == 0)
        #expect(Emby.total(nil, start: 0, limit: nil, count: 5) == 5)
        // A total that holds is kept, a full last page's too.
        #expect(Emby.total(["TotalRecordCount": 60], start: 0, limit: 60, count: 60) == 60 && Emby.total(["TotalRecordCount": 261], start: 0, limit: 60, count: 60) == 261)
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

private final class OneVersionLists: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        func source(_ id: String, _ width: Int, _ height: Int) -> [String: Any] {
            ["Id": id, "Path": "/m/\(id).mkv", "Container": "mkv", "MediaStreams": [["Type": "Video", "Width": width, "Height": height]]]
        }
        func episode(_ number: Int, all: Bool) -> [String: Any] {
            ["Id": "e\(number)", "Name": "Part", "Type": "Episode", "IndexNumber": number, "IsFolder": false,
             "MediaSources": [source("e\(number)", 1920, 1080)] + (all ? [source("e\(number)-4k", 3840, 2160)] : [])]
        }
        let path = request.url!.path
        let answer: [String: Any] = if path.hasSuffix("AuthenticateByName") { ["AccessToken": "t", "User": ["Id": "u"]] }
            else if path.hasSuffix("/Views") { ["Items": []] }
            else if path.hasSuffix("/Items") { ["Items": (1...3).map { episode($0, all: false) }, "TotalRecordCount": 3] }
            else { episode(Int(path.suffix(1)) ?? 1, all: true) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: answer))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class FlatSeries: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        func episodes(_ season: Int) -> [[String: Any]] {
            (1...2).map { ["Id": "s\(season)e\($0)", "Name": "Part", "Type": "Episode", "IndexNumber": $0, "ParentIndexNumber": season, "IsFolder": false, "Container": "mkv"] }
        }
        let path = request.url!.path, query = request.url!.query() ?? ""
        let answer: [String: Any] = if path.hasSuffix("AuthenticateByName") { ["AccessToken": "t", "User": ["Id": "u"]] }
            else if path.hasSuffix("/Views") { ["Items": []] }
            else if path.hasSuffix("/Shows/series/Seasons") { ["Items": (1...2).map { ["Id": "s\($0)", "Name": "Season \($0)", "Type": "Season"] }] }
            else if query.contains("ParentId=series") { ["Items": episodes(2) + episodes(1)] }
            else if query.contains("ParentId=s1") { ["Items": episodes(1)] }
            else if query.contains("ParentId=s2") { ["Items": episodes(2)] }
            else { [:] }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: answer))
        client?.urlProtocolDidFinishLoading(self)
    }
}
