import Foundation
import Testing
@testable import TVCore

private let packA = "https://a.example/gold.json", packB = "https://b.example/neon.json"
private let libraryPack = Data(#"""
{"filters":[
{"id":"1","pattern":"2160p","imageURL":"https://img.example/4k.png"},
{"id":"2","pattern":"4K","imageURL":"https://img.example/4k.png"},
{"id":"3","pattern":"HDR","imageURL":"https://img.example/hdr.png"}]}
"""#.utf8)

@Test func badgePacksAreKeptOnceWithTheirNames() {
    var library = BadgePackLibrary("")
    library.add(packA); library.add(packA + " "); library.add("not an address"); library.add(packB)
    #expect(library.packs.map(\.address) == [packA, packB])
    #expect(library.pack(packA)?.title == "gold · a.example")
    library.rename(packA, to: "Gold")
    #expect(BadgePackLibrary(library.text) == library && library.pack(packA)?.title == "Gold")
    #expect(library.remove(packA) == packB)
    #expect(library.remove(packB) == BadgePack.defaultAddress)
    #expect(library.text.isEmpty)
}

@Test func aDownloadedBadgePackKeepsItsPicturesUntilRemoved() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "badge-downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let pack = try #require(URL(string: packA))
    let picture = try #require(URL(string: "https://img.example/4k.png"))
    #expect(BadgePackDownloads.status(pack, in: root) == nil)

    let partial = await BadgePackDownloads.download(libraryPack, of: pack, in: root, fresh: false,
                                                    fetch: { $0 == picture ? Data([1]) : nil }, progress: { _ in })
    #expect(partial == BadgePackDownloads.Status(done: 1, total: 2))
    #expect(BadgePackDownloads.picture(picture, in: root) == Data([1]) && BadgePackDownloads.packData(pack, in: root) == libraryPack)

    // Only what is missing is asked for again.
    let full = await BadgePackDownloads.download(libraryPack, of: pack, in: root, fresh: false,
                                                 fetch: { $0 == picture ? nil : Data([2]) }, progress: { _ in })
    #expect(full?.complete == true)

    // A refresh that fails keeps what was there.
    let refreshed = await BadgePackDownloads.download(libraryPack, of: pack, in: root, fresh: true, fetch: { _ in nil }, progress: { _ in })
    #expect(refreshed?.complete == true)

    #expect(BadgePackDownloads.remove(pack, in: root).count == 2)
    #expect(BadgePackDownloads.status(pack, in: root) == nil && BadgePackDownloads.picture(picture, in: root) == nil)
}
