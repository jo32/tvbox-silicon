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

@Test @MainActor func sourceFoldersPersistMoveAndDisappearWhenEmptied() throws {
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

    // The last source out takes the group with it; deleting a group frees its sources.
    folders.move(a, origin: origin, to: nil)
    #expect(folders.folder(id: id) == nil)
    folders.delete(other)
    #expect(folders.isEmpty)
    #expect(changes == 6)
    #expect(SourceFolders(defaults: store).isEmpty)
}

@Test @MainActor func sourceFoldersMoveManyInOneChange() throws {
  let (store, suite) = try defaults()
  defer { store.removePersistentDomain(forName: suite) }
  let origin = URL(string: "https://one.example/a.json")!
  let sites = try document(origin.absoluteString, keys: ["a", "b", "c", "d"]).sites
  let folders = SourceFolders(defaults: store)
  let target = try #require(folders.create(named: "目標", with: [sites[0]], origin: origin))
  let other = try #require(folders.create(named: "其他", with: [sites[1], sites[2]], origin: origin))
  var changes = 0
  folders.onChange = { changes += 1 }

  folders.move([sites[2], sites[1], sites[2], sites[3]], origin: origin, to: target)
  #expect(folders.folder(id: target)?.keys == [sites[0], sites[2], sites[1], sites[3]].map { SourceFolders.key($0, origin: origin) })
  #expect(folders.folder(id: other) == nil)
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
  let target = try #require(folders.create(named: "目標", with: [firstSite], origin: first))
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
    SubscriptionEntry(address: first.origin.absoluteString, name: "單一", enabled: true),
    SubscriptionEntry(address: second.origin.absoluteString, name: "多個", enabled: true),
    SubscriptionEntry(address: third.origin.absoluteString, name: "關閉", enabled: false),
    SubscriptionEntry(address: "https://missing.example/", name: "未載入", enabled: true),
  ]
  let documents = [first.origin.absoluteString: first, second.origin.absoluteString: second, third.origin.absoluteString: third]
  let keys = SubscriptionFiling.singleSourceKeys(entries: entries, documents: documents)
  #expect(keys == [SourceFolders.key(first.sites[0], origin: first.origin)])
  #expect(!keys.contains(SourceFolders.key(second.sites[0], origin: second.origin)))
}

@Test func groupsOfTheViewersOwnTakeTheirSourcesOutOfTheirSubscriptions() throws {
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
    // Moved in in this order; the pinned source leaves Pinned for the group, pin kept (#5187).
    let folder = SourceFolder(id: "g", name: "Mine", keys: [key(site("filed")), key(site("single")), key(site("pinned"))])
    let groups = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: merged.origin, mergedSites: merged.sites,
                                   pinOrder: [site("pinned")], userHidden: { _ in false }, includeHidden: false, jarURL: nil,
                                   folders: [folder], folderKey: key)
    // One's only source went into the group, so One has no group of its own.
    #expect(groups.map(\.id) == [SourceGroup.folderID("g"), "https://two.example/b.json"])
    #expect(groups[0].title == "Mine")
    #expect(groups[0].folderID == "g")
    #expect(groups[0].sites.map(\.sourceKey) == ["filed", "single", "pinned"])
    #expect(groups[1].sites.map(\.sourceKey) == ["keep"])
    let includingHidden = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: merged.origin,
                                            mergedSites: merged.sites, pinOrder: [site("pinned")], userHidden: { _ in false },
                                            includeHidden: true, jarURL: nil, folders: [folder], folderKey: key)
    #expect(!includingHidden.contains { $0.id == first.origin.absoluteString })

    // A hidden source leaves the group for Hidden, like any other.
    let hiding = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: merged.origin, mergedSites: merged.sites,
                                   pinOrder: [], userHidden: { $0.sourceKey == "single" }, includeHidden: false, jarURL: nil,
                                   folders: [folder], folderKey: key)
    #expect(hiding.first { $0.folderID == "g" }?.sites.map(\.sourceKey) == ["filed", "pinned"])
    #expect(hiding.last?.kind == .hidden)

    // 刪除訂閱後，儲存的資料夾記錄仍可能存在，但沒有來源時不應繼續顯示資料夾頁面。
    let removed = SourceGroups.make(entries: [], documents: [:], builtIns: [], builtInOrigin: merged.origin, mergedSites: [],
                                    pinOrder: [], userHidden: { _ in false }, includeHidden: false, jarURL: nil,
                                    folders: [folder], folderKey: key)
    #expect(!removed.contains { $0.folderID == "g" })
}
