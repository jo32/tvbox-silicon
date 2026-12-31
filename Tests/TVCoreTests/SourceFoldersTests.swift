import Foundation
import Testing
@testable import TVCore

private func document(_ origin: String, keys: [String]) throws -> Subscription {
    let sites = keys.map { #"{"key":"\#($0)","name":"\#($0)","type":1,"api":"https://api.example/\#($0)"}"# }.joined(separator: ",")
    return try Subscription.parse(Data(#"{"sites":[\#(sites)]}"#.utf8), origin: URL(string: origin)!)
}

private func defaults() throws -> (UserDefaults, String) {
    let suite = "folders." + UUID().uuidString
    return (try #require(UserDefaults(suiteName: suite)), suite)
}

@Test @MainActor func sourceFoldersPersistMoveAndStayUntilDeleted() throws {
    let (store, suite) = try defaults()
    defer { store.removePersistentDomain(forName: suite) }
    let origin = URL(string: "https://one.example/a.json")!
    let one = try document(origin.absoluteString, keys: ["a", "b", "c"])
    let (a, b, c) = (one.sites[0], one.sites[1], one.sites[2])
    let folders = SourceFolders(defaults: store)
    var changes = 0
    folders.onChange = { changes += 1 }
    #expect(folders.create(named: "   ", with: [a], origin: origin) == nil)
    let id = try #require(folders.create(named: "  Singles ", with: [a, a, b], origin: origin))
    #expect(folders.folder(id: id)?.name == "Singles")
    #expect(folders.folder(containing: a, origin: origin)?.id == id)
    #expect(folders.folder(containing: c, origin: origin) == nil)
    #expect(folders.folders[0].keys.count == 2)
    // Saved with the library: a new instance reads it back.
    #expect(SourceFolders(defaults: store).folders == folders.folders)

    // A source is in one group at a time.
    let other = try #require(folders.create(named: "Other", with: [b], origin: origin))
    #expect(folders.folder(containing: b, origin: origin)?.id == other)
    folders.move(c, origin: origin, to: other)
    #expect(folders.folder(id: other)?.keys.count == 2)
    folders.rename(other, to: "Movies")
    #expect(folders.folder(id: other)?.name == "Movies")
    #expect(folders.unusedName("Movies") == "Movies 2")

    // A group is the viewer's own tag: the last source out leaves it empty, not gone. Deleting a group frees its sources.
    folders.move(a, origin: origin, to: nil)
    #expect(folders.folder(id: id)?.keys == [])
    #expect(SourceFolders(defaults: store).folder(id: id)?.name == "Singles")
    folders.delete(other)
    folders.delete(id)
    #expect(folders.isEmpty)
    #expect(changes == 7)
    #expect(SourceFolders(defaults: store).isEmpty)
}

@Test @MainActor func sourceFoldersFollowAMovedSubscriptionAndAdoptSyncedGroupsInOrder() throws {
    let (store, suite) = try defaults()
    defer { store.removePersistentDomain(forName: suite) }
    let old = URL(string: "https://old.example/a.json")!, new = URL(string: "https://new.example/a.json")!
    let site = try document(old.absoluteString, keys: ["a"]).sites[0]
    let folders = SourceFolders(defaults: store)
    folders.create(named: "G", with: [site], origin: old)
    folders.moveOrigin(from: old, to: new)
    #expect(folders.folder(containing: site, origin: new) != nil)
    #expect(folders.folder(containing: site, origin: old) == nil)

    var changes = 0
    folders.onChange = { changes += 1 }
    let later = SourceFolder(id: "b", name: "Later", created: Date(timeIntervalSince1970: 200), keys: ["x"])
    let earlier = SourceFolder(id: "a", name: "Earlier", created: Date(timeIntervalSince1970: 100), keys: ["y"])
    folders.adopt([later, earlier])
    #expect(folders.folders.map(\.name) == ["Earlier", "Later"])
    #expect(folders.syncValues.keys.sorted() == ["a", "b"])
    #expect(changes == 0)
}

@Test func sourceFolderCountsDropDeletedSubscriptionsAndRemovedSites() throws {
    let original = try document("https://one.example/a", keys: ["same", "gone"])
    let updated = try document(original.origin.absoluteString, keys: ["same"])
    let removed = try document("https://two.example/b", keys: ["same"])
    let kept = SourceFolders.key(original.sites[0], origin: original.origin)
    let gone = SourceFolders.key(original.sites[1], origin: original.origin)
    let deleted = SourceFolders.key(removed.sites[0], origin: removed.origin)
    let folder = SourceFolder(name: "Mine", keys: [kept, gone, deleted])
    let entry = SubscriptionEntry(address: updated.origin.absoluteString, enabled: true)
    let members = SourceFolders.memberKeys(in: [folder], merged: Subscription.merge([updated]), entries: [entry],
                                           documents: [entry.address: updated])
    #expect(members[folder.id] == [kept])
    let empty = SourceFolders.memberKeys(in: [folder], merged: nil, entries: [], documents: [:])
    #expect(empty[folder.id] == [])
}

/// iCloud merges each group's newest change. Once every group has a place a move changes only the moved group, so two
/// devices moving different groups at once both keep their move, and no group is ever lost.
@Test @MainActor func sourceGroupMovesFromTwoDevicesMergeWithoutLosingAGroup() throws {
    let (one, oneSuite) = try defaults(), (two, twoSuite) = try defaults()
    defer { one.removePersistentDomain(forName: oneSuite); two.removePersistentDomain(forName: twoSuite) }
    let start = ["a", "b", "c", "d"].enumerated().map { index, id in
        SourceFolder(id: id, name: id.uppercased(), created: Date(timeIntervalSince1970: Double(100 + index)), position: Double(index))
    }
    let first = SourceFolders(defaults: one), second = SourceFolders(defaults: two)
    first.adopt(start)
    second.adopt(start)

    first.move("d", by: -Int.max)
    second.move("a", by: Int.max)
    #expect(first.syncValues.filter { entry in entry.value != start.first { $0.id == entry.key } }.keys.sorted() == ["d"])
    #expect(second.syncValues.filter { entry in entry.value != start.first { $0.id == entry.key } }.keys.sorted() == ["a"])

    // Each group's newest value: d from the first device, a from the second, the rest as they were.
    var merged = first.syncValues
    merged["a"] = second.syncValues["a"]
    first.adopt(Array(merged.values))
    second.adopt(Array(merged.values))
    #expect(first.folders.map(\.id) == ["d", "b", "c", "a"])
    #expect(second.folders == first.folders)

    // Two devices can leave two groups at one place: every group still shows, the older first, and a move into the
    // tie gives each group its own place again.
    let tied = [SourceFolder(id: "x", name: "X", created: Date(timeIntervalSince1970: 300), position: 1),
                SourceFolder(id: "y", name: "Y", created: Date(timeIntervalSince1970: 200), position: 1),
                SourceFolder(id: "z", name: "Z", created: Date(timeIntervalSince1970: 100), position: 0)]
    first.adopt(tied)
    #expect(first.folders.map(\.id) == ["z", "y", "x"])
    let revision = first.revision
    first.adopt(tied.reversed())
    #expect(first.revision == revision)
    first.move("z", by: 1)
    #expect(first.folders.map(\.id) == ["y", "z", "x"])
    #expect(Set(first.folders.compactMap(\.position)).count == 3)
}

@Test @MainActor func groupableSitesMovesWholeSubscriptionIntoFolder() throws {
    let (store, suite) = try defaults()
    defer { store.removePersistentDomain(forName: suite) }
    let origin = URL(string: "https://sub.example/list.json")!
    let doc = try document(origin.absoluteString, keys: ["alpha", "beta"])
    let folders = SourceFolders(defaults: store)
    let id = try #require(folders.create(named: "Favorites", with: [], origin: origin))

    let sites = SourceFolders.groupableSites(in: doc)
    #expect(sites.map(\.key) == ["alpha", "beta"])
    #expect(sites.allSatisfy { $0.provenance?.origin == origin })

    folders.move(sites, origin: doc.origin, to: id)
    #expect(folders.folder(id: id)?.keys == sites.map { SourceFolders.key($0, origin: doc.origin) })
}
