import Foundation
import Testing
@testable import TVCore

/// #3686: Apple TV's Top Shelf reads what the app writes into the App Group container.
struct TopShelfSnapshotTests {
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

    @Test func privacyDecidesWhatIsWritten() {
        // Incognito remembers nothing new, so the rows written before stay as they were.
        #expect(TopShelfSnapshot.write(incognito: true, locked: false, gated: false) == .nothing)
        #expect(TopShelfSnapshot.write(incognito: true, locked: true, gated: true) == .nothing)
        // A locked profile (or App Lock) and an App Store build before a subscription show no titles.
        #expect(TopShelfSnapshot.write(incognito: false, locked: true, gated: false) == .empty)
        #expect(TopShelfSnapshot.write(incognito: false, locked: false, gated: true) == .empty)
        #expect(TopShelfSnapshot.write(incognito: false, locked: false, gated: false) == .rows)
    }

    @Test func carouselKeepsArtworkAndProfileAndReadsLegacyRows() throws {
        let link = TopShelfLink.discover(id: "movie:42", profile: "kids")
        #expect(TopShelfLink(url: link.url) == link)
        let slide = TopShelfItem(id: "movie:42", title: "A", image: "wide", link: link)
        let snapshot = TopShelfSnapshot(profile: "kids", sections: [], carousel: [slide])
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(TopShelfSnapshot.self, from: data)
        #expect(decoded.carousel == [slide])
        #expect(decoded.images == ["wide"])
        let old = Data(#"{"profile":"kids","sections":[],"updated":0}"#.utf8)
        let legacy = try JSONDecoder().decode(TopShelfSnapshot.self, from: old)
        #expect(legacy.carousel == nil)
        #expect(!snapshot.sameContent(as: legacy))
    }
}
