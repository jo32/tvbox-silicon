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

/// A group made by name before it has any source (Sources › New Group, or New Group… in Add a Source), then chosen
/// for what a link brings: every source of that subscription goes in at once.
@Test @MainActor func anEmptyGroupIsMadeByNameAndTakesASubscriptionsSources() throws {
    let (store, suite) = try defaults()
    defer { store.removePersistentDomain(forName: suite) }
    let origin = URL(string: "https://one.example/a.json")!
    let added = try document(origin.absoluteString, keys: ["a", "b", "c"])
    let folders = SourceFolders(defaults: store)
    let id = try #require(folders.create(named: "Anime", origin: origin))
    #expect(folders.folder(id: id)?.keys == [])
    #expect(SourceFolders(defaults: store).folder(id: id)?.name == "Anime")
    folders.move(added.sites, origin: added.origin, to: id)
    #expect(folders.folder(id: id)?.keys == added.sites.map { SourceFolders.key($0, origin: added.origin) })
    // Filed through the merged subscription, the same sources are found in the group.
    let merged = try #require(Subscription.merge([added]))
    #expect(merged.sites.allSatisfy { folders.folder(containing: $0, origin: merged.origin)?.id == id })
    // Making another group by name moves nothing out of this one.
    let other = try #require(folders.create(named: "Movies", origin: origin))
    #expect(folders.folder(id: id)?.keys.count == 3 && folders.folder(id: other)?.keys == [])
}

@Test @MainActor func sourceFoldersMoveManyInOneChange() throws {
    let (store, suite) = try defaults()
    defer { store.removePersistentDomain(forName: suite) }
    let origin = URL(string: "https://one.example/a.json")!
    let sites = try document(origin.absoluteString, keys: ["a", "b", "c", "d"]).sites
    let folders = SourceFolders(defaults: store)
    let target = try #require(folders.create(named: "Target", with: [sites[0]], origin: origin))
    let other = try #require(folders.create(named: "Other", with: [sites[1], sites[2]], origin: origin))
    var changes = 0
    folders.onChange = { changes += 1 }

    folders.move([sites[2], sites[1], sites[2], sites[3]], origin: origin, to: target)
    #expect(folders.folder(id: target)?.keys == [sites[0], sites[2], sites[1], sites[3]].map { SourceFolders.key($0, origin: origin) })
    // Emptied, the other group stays until it is deleted.
    #expect(folders.folder(id: other)?.keys == [])
    #expect(changes == 1)
    #expect(SourceFolders(defaults: store).folders == folders.folders)

    folders.move([], origin: origin, to: target)
    folders.move([sites[0]], origin: origin, to: "missing")
    folders.move([sites[0]], origin: origin, to: target)
    #expect(changes == 1)
}

@Test @MainActor func sourceFoldersKeepSameNamedKeysFromDifferentSubscriptions() throws {
    let (store, suite) = try defaults()
    defer { store.removePersistentDomain(forName: suite) }
    let first = URL(string: "https://one.example/a.json")!
    let second = URL(string: "https://two.example/b.json")!
    var firstSite = try document(first.absoluteString, keys: ["same"]).sites[0]
    var secondSite = try document(second.absoluteString, keys: ["same"]).sites[0]
    firstSite.provenance = SourceProvenance(origin: first, spider: nil)
    secondSite.provenance = SourceProvenance(origin: second, spider: nil)
    let folders = SourceFolders(defaults: store)
    let target = try #require(folders.create(named: "Target", with: [firstSite], origin: first))
    folders.move([firstSite, secondSite], origin: first, to: target)
    #expect(folders.folder(id: target)?.keys == [SourceFolders.key(firstSite, origin: first), SourceFolders.key(secondSite, origin: first)])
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

@Test func singleSourceSubscriptionKeysUseTheWholeEnabledSubscription() throws {
    let first = try document("https://one.example/a.json", keys: ["same"])
    let second = try document("https://two.example/b.json", keys: ["same", "other"])
    let third = try document("https://three.example/c.json", keys: ["disabled"])
    let entries = [
        SubscriptionEntry(address: first.origin.absoluteString, name: "Single", enabled: true),
        SubscriptionEntry(address: second.origin.absoluteString, name: "Several", enabled: true),
        SubscriptionEntry(address: third.origin.absoluteString, name: "Off", enabled: false),
        SubscriptionEntry(address: "https://missing.example/", name: "Not loaded", enabled: true),
    ]
    let documents = [first.origin.absoluteString: first, second.origin.absoluteString: second, third.origin.absoluteString: third]
    let keys = SubscriptionFiling.singleSourceKeys(entries: entries, documents: documents)
    #expect(keys == [SourceFolders.key(first.sites[0], origin: first.origin)])
    #expect(!keys.contains(SourceFolders.key(second.sites[0], origin: second.origin)))
}

@Test func groupsOfTheViewersOwnListSourcesThatStayInTheirSubscriptions() throws {
    let first = try document("https://one.example/a.json", keys: ["single"])
    let second = try document("https://two.example/b.json", keys: ["keep", "filed", "pinned"])
    let merged = try #require(Subscription.merge([first, second]))
    let entries = [
        SubscriptionEntry(address: "https://one.example/a.json", name: "One", enabled: true),
        SubscriptionEntry(address: "https://two.example/b.json", name: "Two", enabled: true),
    ]
    let documents = ["https://one.example/a.json": first, "https://two.example/b.json": second]
    let site = { (key: String) in merged.sites.first { $0.sourceKey == key }! }
    let key = { (site: Site) in SourceFolders.key(site, origin: merged.origin) }
    // Added in this order. Like a playlist: each source stays where it was too (Pinned, its subscription).
    let folder = SourceFolder(id: "g", name: "Mine", keys: [key(site("filed")), key(site("single")), key(site("pinned"))])
    let groups = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: merged.origin, mergedSites: merged.sites,
                                   pinOrder: [site("pinned")], userHidden: { _ in false }, includeHidden: false, jarURL: nil,
                                   folders: [folder], folderKey: key)
    #expect(groups.map(\.id) == ["pinned", SourceGroup.folderID("g"), "https://one.example/a.json", "https://two.example/b.json"])
    #expect(groups[0].sites.map(\.sourceKey) == ["pinned"])
    #expect(groups[1].title == "Mine")
    #expect(groups[1].folderID == "g")
    #expect(groups[1].sites.map(\.sourceKey) == ["filed", "single", "pinned"])
    #expect(groups[2].sites.map(\.sourceKey) == ["single"])
    #expect(Set(groups[3].sites.map(\.sourceKey)) == ["keep", "filed"])
    // Watch Now's row takes each source once.
    let row = SourceGroups.homeRow(pinned: [site("pinned")], builtIn: [], groups: groups)
    #expect(row.count == Set(row.map(\.id)).count)
    #expect(Set(row.map(\.sourceKey)) == ["pinned", "filed", "single", "keep"])
    let includingHidden = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: merged.origin,
                                            mergedSites: merged.sites, pinOrder: [site("pinned")], userHidden: { _ in false },
                                            includeHidden: true, jarURL: nil, folders: [folder], folderKey: key)
    #expect(includingHidden.contains { $0.id == "https://one.example/a.json" })

    // A hidden source leaves the group for Hidden, like any other.
    let hiding = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: merged.origin, mergedSites: merged.sites,
                                   pinOrder: [], userHidden: { $0.sourceKey == "single" }, includeHidden: false, jarURL: nil,
                                   folders: [folder], folderKey: key)
    #expect(hiding.first { $0.folderID == "g" }?.sites.map(\.sourceKey) == ["filed", "pinned"])
    #expect(hiding.last?.kind == .hidden)

    // A group whose sources are all gone (their subscription removed) has no source group of its own; the library shows
    // it as an empty group card instead.
    let removed = SourceGroups.make(entries: [], documents: [:], builtIns: [], builtInOrigin: merged.origin, mergedSites: [],
                                    pinOrder: [], userHidden: { _ in false }, includeHidden: false, jarURL: nil,
                                    folders: [folder], folderKey: key)
    #expect(!removed.contains { $0.folderID == "g" })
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

@Test func sourceFolderCountsIncludeOffAndHiddenMembersOnce() throws {
    let on = try document("https://one.example/a", keys: ["visible", "hidden"])
    let off = try document("https://two.example/b", keys: ["same", "available"])
    let entries = [SubscriptionEntry(address: on.origin.absoluteString, enabled: true),
                   SubscriptionEntry(address: off.origin.absoluteString, enabled: false)]
    let documents = [entries[0].address: on, entries[1].address: off]
    let key = { (site: Site) in SourceFolders.key(site, origin: on.origin) }
    let filedOff = SourceFolders.key(off.sites[0], origin: off.origin)
    let folder = SourceFolder(name: "Mine", keys: on.sites.map(key) + [filedOff])
    let other = SourceFolder(name: "Other", keys: [filedOff])
    let merged = try #require(Subscription.merge([on]))
    let groups = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: merged.origin,
                                   mergedSites: merged.sites, pinOrder: [], userHidden: { $0.key == "hidden" },
                                   includeHidden: false, jarURL: nil, folders: [folder], folderKey: key)
    #expect(groups.first { $0.folderID == folder.id }?.sites.map(\.key) == ["visible"])
    let members = SourceFolders.memberKeys(in: [folder, other], merged: merged, entries: entries, documents: documents)
    #expect(members[folder.id] == Set(folder.keys))
    #expect(members[other.id] == [])
    let allOff = SourceFolders.memberKeys(in: [folder], merged: nil, entries: [entries[1]], documents: documents)
    #expect(allOff[folder.id] == [filedOff])
    let available = off.sites.filter { !(allOff[folder.id] ?? []).contains(SourceFolders.key($0, origin: off.origin)) }
    #expect(available.map(\.key) == ["available"])
}
