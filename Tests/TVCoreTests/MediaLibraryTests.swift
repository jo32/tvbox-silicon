import Foundation
import Testing
@testable import TVCore

/// An Emby or Jellyfin server's libraries as tiles and poster walls (#7237), in the order the viewer picks (#6014).
struct MediaLibraryTests {
    let server = AListServer(id: "e", name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)

    @Test func librariesComeWithASizedPictureAndLeaveOutLiveTV() throws {
        let movies = try #require(Emby.library(["Id": "m", "Name": "Films ", "CollectionType": "movies", "ImageTags": ["Primary": "t1"]], server: server))
        #expect(movies.name == "Films" && movies.kind == "movies" && movies.listsTitles)
        #expect(movies.artwork?.absoluteString == "http://emby.test/emby/Items/m/Images/Primary?tag=t1&maxWidth=640")
        let home = try #require(Emby.library(["Id": "h", "Name": "Trips", "CollectionType": "homevideos"], server: server))
        #expect(!home.listsTitles && home.artwork == nil)
        let mixed = try #require(Emby.library(["Id": "x", "Name": "Mixed"], server: server))
        #expect(mixed.kind.isEmpty && !mixed.listsTitles)
        #expect(Emby.library(["Id": "l", "Name": "Live", "CollectionType": "livetv"], server: server) == nil)
    }

    @Test func onlySeriesSortByTheirLatestEpisode() {
        #expect(MediaLibrary(id: "s", name: "Shows", kind: "tvshows").sorts.contains(.latestEpisode))
        #expect(!MediaLibrary(id: "m", name: "Films", kind: "movies").sorts.contains(.latestEpisode))
    }

    @Test func aLibraryListsItsTitlesAPageAtATimeInTheChosenOrder() {
        let library = MediaLibrary(id: "m", name: "Films", kind: "movies")
        let query = Emby.titlesQuery(library: library, term: "", order: MediaLibraryOrder(sort: .dateAdded, ascending: false), start: 60, limit: 60)
        #expect(query["ParentId"] == "m" && query["Recursive"] == "true" && query["IncludeItemTypes"] == "Movie")
        #expect(query["SortBy"] == "DateCreated,SortName" && query["SortOrder"] == "Descending")
        #expect(query["StartIndex"] == "60" && query["Limit"] == "60" && query["SearchTerm"] == nil)
        #expect(query["EnableImageTypes"] == "Primary" && query["ImageTypeLimit"] == "1")
        let byName = Emby.titlesQuery(library: library, term: "", order: .standard, start: 0, limit: 60)
        #expect(byName["SortBy"] == "SortName" && byName["SortOrder"] == "Ascending")
        let series = Emby.titlesQuery(library: MediaLibrary(id: "s", name: "Shows", kind: "tvshows"), term: "",
                                      order: MediaLibraryOrder(sort: .latestEpisode, ascending: false), start: 0, limit: 60)
        #expect(series["IncludeItemTypes"] == "Series" && series["SortBy"] == "DateLastContentAdded,SortName")
    }

    @Test func theServersSearchKeepsItsOwnOrderAcrossLibraries() {
        let everywhere = Emby.titlesQuery(library: nil, term: " heat ", order: MediaLibraryOrder(sort: .year, ascending: false), start: 0, limit: 60)
        #expect(everywhere["SearchTerm"] == "heat" && everywhere["ParentId"] == nil && everywhere["SortBy"] == nil)
        #expect(everywhere["IncludeItemTypes"] == "Movie,Series,Video,MusicVideo")
        let inLibrary = Emby.titlesQuery(library: MediaLibrary(id: "m", name: "Films", kind: "movies"), term: "heat",
                                         order: MediaLibraryOrder(sort: .year, ascending: false), start: 0, limit: 60)
        #expect(inLibrary["SearchTerm"] == "heat" && inLibrary["ParentId"] == "m" && inLibrary["SortBy"] == "ProductionYear,SortName")
    }

    @Test func aTitleOnTheWallHasAPosterAtTheWallsSize() throws {
        let item: [String: Any] = ["Id": "f1", "Name": "Heat", "Type": "Movie", "IsFolder": false, "ProductionYear": 1995, "CommunityRating": 8.3,
                                   "Container": "mkv", "ImageTags": ["Primary": "p"]]
        let title = try #require(Emby.title(item, server: server))
        #expect(title.name == "Heat" && title.year == 1995 && title.rating == 8.3)
        #expect(title.file.name == "Heat (1995).mkv" && !title.file.isFolder)
        #expect(title.file.artwork?.absoluteString == "http://emby.test/emby/Items/f1/Images/Primary?tag=p&maxHeight=540")
        // Lists keep their small thumbnails.
        #expect(Emby.file(item, server: server)?.artwork?.absoluteString.hasSuffix("maxHeight=240") == true)
        let series = try #require(Emby.title(["Id": "s1", "Name": "Show", "Type": "Series", "IsFolder": true], server: server))
        #expect(series.file.isFolder && series.year == nil && series.file.artwork == nil)
    }

    @Test func eachLibraryKeepsItsOrder() throws {
        let defaults = try #require(UserDefaults(suiteName: "MediaLibraryTests-\(UUID().uuidString)"))
        #expect(MediaLibraryOrders.order(server: "e", library: "m", defaults: defaults) == .standard)
        let newest = MediaLibraryOrder(sort: .dateAdded, ascending: false)
        MediaLibraryOrders.set(newest, server: "e", library: "m", defaults: defaults)
        #expect(MediaLibraryOrders.order(server: "e", library: "m", defaults: defaults) == newest)
        #expect(MediaLibraryOrders.order(server: "e", library: "s", defaults: defaults) == .standard)
        #expect(MediaLibraryOrders.order(server: "other", library: "m", defaults: defaults) == .standard)
        // Back to the standard order keeps nothing.
        MediaLibraryOrders.set(.standard, server: "e", library: "m", defaults: defaults)
        #expect((defaults.dictionary(forKey: MediaLibraryOrders.key) ?? [:]).isEmpty)
        // A few hundred at most.
        for index in 0..<(MediaLibraryOrders.limit + 20) { MediaLibraryOrders.set(newest, server: "e", library: "l\(index)", defaults: defaults) }
        #expect((defaults.dictionary(forKey: MediaLibraryOrders.key) ?? [:]).count == MediaLibraryOrders.limit)
        #expect(MediaLibraryOrders.order(server: "e", library: "l\(MediaLibraryOrders.limit + 19)", defaults: defaults) == newest)
    }

    @Test func aKeptOrderReadsBack() {
        for sort in MediaLibrarySort.allCases {
            for ascending in [true, false] {
                let order = MediaLibraryOrder(sort: sort, ascending: ascending)
                #expect(MediaLibraryOrder(text: order.text) == order)
            }
        }
        #expect(MediaLibraryOrder(text: "bogus-asc") == nil && MediaLibraryOrder(text: "name") == nil)
    }
}
