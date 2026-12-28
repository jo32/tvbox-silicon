import Foundation
import Testing
@testable import TVCore

/// #3686: Apple TV's Top Shelf reads what the app writes into the App Group container.
struct TopShelfSnapshotTests {
    @Test func linksRoundTripInTheWidgetsForm() throws {
        let watch = TopShelfLink.watch(id: "https://a.example/sub.json|site|42", profile: "kids")
        #expect(watch.url.absoluteString.hasPrefix("yingxia://widget/watch?id="))
        #expect(TopShelfLink(url: watch.url) == watch)
        // A subscription address with a query, and a name with spaces and CJK, come back as they went.
        let favorite = TopShelfLink.favorite(id: "video|https://a.example/s.json?a=1&b=2#x|site|影 片+1", profile: nil)
        #expect(TopShelfLink(url: favorite.url) == favorite)
        #expect(favorite.profile == nil)
        // Other links of the app's scheme, and links missing an id, are not the Top Shelf's.
        #expect(TopShelfLink(url: try #require(URL(string: "yingxia://import?url=https://a.example"))) == nil)
        #expect(TopShelfLink(url: try #require(URL(string: "yingxia://widget/watch?profile=main"))) == nil)
        #expect(TopShelfLink(url: try #require(URL(string: "yingxia://widget/channel?id=1"))) == nil)
    }

    @Test func snapshotRoundTripsAndDropsEmptyRows() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("topshelf-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = TopShelfStorage(root: folder)
        #expect(storage.read() == nil)
        let item = TopShelfItem(id: "a", title: "Title", subtitle: "第1集", progress: 1.4, image: "poster", link: .watch(id: "a", profile: "main"))
        // Progress is kept within 0...1, and a row with nothing in it is left out.
        #expect(item.progress == 1)
        let snapshot = TopShelfSnapshot(profile: "main", sections: [TopShelfSection(id: "watching", title: "Continue Watching", items: [item]),
                                                                   TopShelfSection(id: "favorites", title: "Favorites", items: [])],
                                        updated: Date(timeIntervalSince1970: 1_000))
        #expect(snapshot.sections.map(\.id) == ["watching"])
        try storage.write(snapshot)
        #expect(storage.read() == snapshot)
        // Written again a moment later, nothing would change.
        var later = snapshot
        later.updated = Date(timeIntervalSince1970: 2_000)
        #expect(later.sameContent(as: storage.read()))
        #expect(!later.sameContent(as: nil))
    }

    @Test func clearingHistoryReplacesTheWatchingRow() throws {
        // #10455: after the history is cleared the next write holds no watching row, so the extension stops
        // showing the deleted titles; a favorite row written alongside stays.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("topshelf-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = TopShelfStorage(root: folder)
        let watched = TopShelfItem(id: "a", title: "Title", link: .watch(id: "a", profile: "main"))
        let favorite = TopShelfItem(id: "b", title: "Favorite", link: .favorite(id: "b", profile: "main"))
        try storage.write(TopShelfSnapshot(profile: "main", sections: [
            TopShelfSection(id: "watching", title: "Continue Watching", items: [watched]),
            TopShelfSection(id: "favorites", title: "Favorites", items: [favorite]),
        ]))
        let cleared = TopShelfSnapshot(profile: "main", sections: [
            TopShelfSection(id: "watching", title: "Continue Watching", items: []),
            TopShelfSection(id: "favorites", title: "Favorites", items: [favorite]),
        ])
        #expect(!cleared.sameContent(as: storage.read()))
        try storage.write(cleared)
        #expect(storage.read()?.sections.map(\.id) == ["favorites"])
    }

    @Test func rowsLiveInTheContainersCaches() throws {
        // An Apple TV refuses a folder at the App Group container's top level (NSCocoaErrorDomain 513); Caches is writable.
        let container = URL(fileURLWithPath: "/private/var/mobile/Containers/Shared/AppGroup/ABC", isDirectory: true)
        let storage = TopShelfStorage(container: container)
        #expect(storage.root.path == "/private/var/mobile/Containers/Shared/AppGroup/ABC/Library/Caches/TopShelf")
        #expect(storage.snapshotFile.path.hasSuffix("/Library/Caches/TopShelf/snapshot.json"))
        // The folders are made on the first write.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("topshelf-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fresh = TopShelfStorage(container: folder)
        try fresh.write(TopShelfSnapshot(profile: "main", sections: []))
        try fresh.saveImage(Data([1]), name: "poster")
        #expect(fresh.read()?.profile == "main")
        #expect(fresh.hasImage("poster"))
    }

    @Test func onlyNamedPostersStay() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("topshelf-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = TopShelfStorage(root: folder)
        try storage.saveImage(Data([1]), name: "kept")
        try storage.saveImage(Data([2]), name: "gone")
        let snapshot = TopShelfSnapshot(profile: "main", sections: [TopShelfSection(id: "favorites", title: "Favorites", items: [
            TopShelfItem(id: "a", title: "A", image: "kept"), TopShelfItem(id: "b", title: "B"),
        ])])
        storage.removeImages(keeping: snapshot.images)
        #expect(storage.hasImage("kept"))
        #expect(!storage.hasImage("gone"))
    }

    @Test func privacyDecidesWhatIsWritten() {
        // Incognito remembers nothing new, so the rows written before stay as they were.
        #expect(TopShelfSnapshot.write(incognito: true, locked: false, gated: false) == .nothing)
        #expect(TopShelfSnapshot.write(incognito: true, locked: true, gated: true) == .nothing)
        // A locked profile (or App Lock) and an App Store build before a subscription show no titles.
        #expect(TopShelfSnapshot.write(incognito: false, locked: true, gated: false) == .empty)
        #expect(TopShelfSnapshot.write(incognito: false, locked: false, gated: true) == .empty)
        #expect(TopShelfSnapshot.write(incognito: false, locked: false, gated: false) == .rows)
    }
}
