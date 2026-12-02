import Foundation
import Testing
@testable import TVCore

/// Plex media servers in Cloud Files, against a stub that answers as a Plex server does: JSON media
/// containers, and nothing without the token but an error. The stub's part addresses answer whole
/// (200), never by ranges, so a file that would stream by ranges plays from its direct address here.
@Suite(.serialized) struct PlexTests {
    let server = AListServer(id: "p", name: "Plex", address: "http://plex.test:32400", password: "tok-1", kind: .plex)

    @Test func aServerIsFoundByTheAddressItsWebAppOpensAt() async throws {
        PlexStub.reset()
        let found = try #require(await Plex.probe(URL(string: "http://plex.test:32400/web/index.html#!/home")!, session: PlexStub.session))
        #expect(found.isPlex && found.address == "http://plex.test:32400" && found.root == "/" && found.name == "plex.test")
        #expect(PlexStub.calls == ["GET /identity -"])
        #expect(await Plex.probe(URL(string: "http://other.test/")!, session: PlexStub.session) == nil)
        #expect(try JSONDecoder().decode(AListServer.self, from: JSONEncoder().encode(found)).isPlex)
        #expect(CloudFilesDrive.alist(found).searches)
    }

    @Test func librariesSeriesAndSeasonsListAsFolders() async throws {
        PlexStub.reset()
        let client = Plex(session: PlexStub.session)
        try await client.check(server)
        #expect(PlexStub.calls == ["GET /library/sections tok-1"])

        // The root lists the film and series libraries; the music library isn't a folder here.
        let libraries = try await client.list(server, id: server.root)
        #expect(libraries.map(\.name) == ["Movies", "Shows"] && libraries.allSatisfy(\.isFolder))
        #expect(libraries.map(\.id) == ["section:1", "section:2"])

        // A film library's films, with their years and the extensions of the files the server keeps.
        let films = try await client.list(server, id: "section:1")
        #expect(films.map(\.name) == ["Arrival (2016).mkv", "Dune (2021).mp4"] && films.allSatisfy { !$0.isFolder })
        #expect(films[0].size == 2_000_000 && films[0].title == "Arrival")
        // No token in the poster's address: the poster loader sends it as a header (MediaServerArtwork).
        #expect(films[0].artwork?.absoluteString == "http://plex.test:32400/library/metadata/11/thumb/1700000000")
        #expect(films[1].artwork == nil)

        // A series library's series; a series' seasons; a season's episodes in order, led by their
        // numbers, with the series as their history title.
        let shows = try await client.list(server, id: "section:2")
        #expect(shows.map(\.name) == ["Breaking Bad"] && shows[0].id == "21" && shows[0].isFolder)
        let seasons = try await client.list(server, id: "21")
        #expect(seasons.map(\.name) == ["Season 1"] && seasons[0].id == "22")
        let episodes = CloudFile.arranged(try await client.list(server, id: "22"))
        #expect(episodes.map(\.name) == ["2. Cat in the Bag.mp4", "10. Seven Thirty-Seven.mkv"])
        #expect(episodes.allSatisfy { CloudFilesDrive.alist(server).plays($0) })
        #expect(episodes[0].title == "Breaking Bad" && episodes[0].size == 800_000)
        #expect(PlexStub.calls.allSatisfy { $0.hasSuffix("tok-1") })
    }

    @Test func aLibraryPagesAndOtherFoldersDont() async throws {
        PlexStub.reset()
        let client = Plex(session: PlexStub.session)
        let second = try await client.page(server, id: "section:1", page: 2, size: 1)
        #expect(second.files.map(\.name) == ["Dune (2021).mp4"] && second.pages == 2)
        #expect(PlexStub.calls.last == "GET /library/sections/1/all tok-1")
        let season = try await client.page(server, id: "22", page: 2, size: 1)
        #expect(season.files.isEmpty && season.pages == 1)
    }

    @Test func searchFindsFilmsAndSeriesOnce() async throws {
        PlexStub.reset()
        let client = Plex(session: PlexStub.session)
        // The same film sits in two of the search's hubs; it lists once.
        let found = try await client.search(server, "a", page: 1, size: 50)
        #expect(found.files.map(\.name) == ["Arrival (2016).mkv", "Breaking Bad"] && found.total == 2)
        #expect(PlexStub.calls.last == "GET /hubs/search?query=a tok-1")
        #expect(try await client.search(server, "a", page: 2, size: 50).files.isEmpty)
    }

    /// The file plays as the server stores it, from its part's own address. The stub's parts don't
    /// answer ranges, so the playable address is the direct one, with the token in it for AVPlayer.
    @Test func aFilePlaysAsTheServerStoresIt() async throws {
        PlexStub.reset()
        let client = Plex(session: PlexStub.session)
        let source = try await client.source(server, id: "23", name: "2. Cat in the Bag.mp4")
        #expect(source.url.absoluteString == "http://plex.test:32400/library/parts/123/file.mp4")
        #expect(source.length == 800_000 && source.headers["X-Plex-Token"] == "tok-1")
        let url = try await client.stream(server, id: "23", name: "2. Cat in the Bag.mp4")
        #expect(url.absoluteString == "http://plex.test:32400/library/parts/123/file.mp4?X-Plex-Token=tok-1")
        // Its history entry goes back to the server.
        let channel = CloudFiles.channel(CloudFile(id: "23", name: "2. Cat in the Bag.mp4", isFolder: false), in: .alist(server),
                                         folder: "22", folderName: "Season 1")
        #expect(channel.historyContext?.episodeFlag == "alist.p" && channel.historyContext?.videoID == "22")
    }

    @Test func aServerWithoutATokenOrWithAWrongOneIsTold() async throws {
        PlexStub.reset()
        await #expect(throws: CloudFilesError.signInRequired("Plex")) {
            try await Plex(session: PlexStub.session).check(AListServer(name: "Plex", address: "http://plex.test:32400", kind: .plex))
        }
        await #expect(throws: TVError.self) {
            try await Plex(session: PlexStub.session).check(AListServer(name: "Plex", address: "http://plex.test:32400",
                                                                        password: "no", kind: .plex))
        }
    }
}

final class PlexStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    static var calls: [String] { lock.withLock { log } }
    static func reset() { lock.withLock { log = [] } }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlexStub.self]
        return URLSession(configuration: configuration)
    }()

    override class func canInit(with request: URLRequest) -> Bool { ["plex.test", "other.test"].contains(request.url?.host() ?? "") }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let client else { return }
        let token = request.value(forHTTPHeaderField: "X-Plex-Token")
        let (status, answer): (Int, Any) = Self.lock.withLock {
            Self.log.append("\(request.httpMethod ?? "-") \(url.path)\(url.query.map { "?" + $0 } ?? "") \(token ?? "-")")
            if url.host() == "other.test" { return (200, "<html></html>") }
            if url.path == "/identity" {
                return (200, ["MediaContainer": ["machineIdentifier": "server-1", "version": "1.41.0"]])
            }
            guard token == "tok-1" else { return (401, ["error": "Unauthorized"]) }
            func container(_ fields: [String: Any]) -> (Int, Any) { (200, ["MediaContainer": fields]) }
            func part(_ key: String, _ file: String, _ size: Int) -> [String: Any] { ["key": key, "file": file, "size": size] }
            let arrival: [String: Any] = ["ratingKey": "11", "type": "movie", "title": "Arrival", "year": 2016,
                                          "thumb": "/library/metadata/11/thumb/1700000000",
                                          "Media": [["container": "mkv", "Part": [part("/library/parts/111/file.mkv", "/media/movies/Arrival (2016).mkv", 2_000_000)]]]]
            let dune: [String: Any] = ["ratingKey": "12", "type": "movie", "title": "Dune", "year": 2021,
                                       "Media": [["container": "mp4", "Part": [part("/library/parts/112/file.mp4", "/media/movies/Dune (2021).mp4", 3_000_000)]]]]
            let breakingBad: [String: Any] = ["ratingKey": "21", "type": "show", "title": "Breaking Bad",
                                              "thumb": "/library/metadata/21/thumb/1700000000"]
            switch url.path {
            case "/library/sections":
                return container(["size": 3, "Directory": [["key": "1", "type": "movie", "title": "Movies"],
                                                            ["key": "2", "type": "show", "title": "Shows"],
                                                            ["key": "3", "type": "artist", "title": "Music"]]])
            case "/library/sections/1/all":
                var films = [arrival, dune]
                if let start = request.value(forHTTPHeaderField: "X-Plex-Container-Start").flatMap(Int.init),
                   let size = request.value(forHTTPHeaderField: "X-Plex-Container-Size").flatMap(Int.init) {
                    films = Array(films.dropFirst(start).prefix(size))
                }
                return container(["size": films.count, "totalSize": 2, "Metadata": films])
            case "/library/sections/2/all":
                return container(["size": 1, "totalSize": 1, "Metadata": [breakingBad]])
            case "/library/metadata/21/children":
                return container(["size": 1, "Metadata": [["ratingKey": "22", "type": "season", "title": "Season 1", "index": 1]]])
            case "/library/metadata/22/children":
                return container(["size": 2, "Metadata": [
                    ["ratingKey": "24", "type": "episode", "title": "Seven Thirty-Seven", "index": 10, "grandparentTitle": "Breaking Bad",
                     "Media": [["container": "mkv", "Part": [part("/library/parts/124/file.mkv", "/media/tv/Breaking Bad/Season 1/S01E10.mkv", 900_000)]]]],
                    ["ratingKey": "23", "type": "episode", "title": "Cat in the Bag", "index": 2, "grandparentTitle": "Breaking Bad",
                     "Media": [["container": "mp4", "Part": [part("/library/parts/123/file.mp4", "/media/tv/Breaking Bad/Season 1/S01E02.mp4", 800_000)]]]]]])
            case "/library/metadata/23":
                return container(["size": 1, "Metadata": [
                    ["ratingKey": "23", "type": "episode", "title": "Cat in the Bag", "index": 2, "grandparentTitle": "Breaking Bad",
                     "Media": [["container": "mp4", "Part": [part("/library/parts/123/file.mp4", "/media/tv/Breaking Bad/Season 1/S01E02.mp4", 800_000)]]]]]])
            case "/hubs/search":
                return container(["size": 3, "Hub": [["type": "movie", "Metadata": [arrival]],
                                                     ["type": "show", "Metadata": [breakingBad]],
                                                     ["type": "movie", "Metadata": [arrival]]]])
            case "/library/parts/123/file.mp4":
                return (200, Data([1, 2, 3, 4]))
            default: return (404, ["error": "Not found"])
            }
        }
        let data = (answer as? String).map { Data($0.utf8) } ?? (answer as? Data) ?? (try? JSONSerialization.data(withJSONObject: answer)) ?? Data()
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!,
                           cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: data)
        client.urlProtocolDidFinishLoading(self)
    }
}
