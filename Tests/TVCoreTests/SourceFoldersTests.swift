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

    // A hidden source leaves the group for Hidden, like any other.
    let hiding = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: merged.origin, mergedSites: merged.sites,
                                   pinOrder: [], userHidden: { $0.sourceKey == "single" }, includeHidden: false, jarURL: nil,
                                   folders: [folder], folderKey: key)
    #expect(hiding.first { $0.folderID == "g" }?.sites.map(\.sourceKey) == ["filed", "pinned"])
    #expect(hiding.last?.kind == .hidden)
}

/// A filed script's key follows the site's provenance origin, which merging adds (#4408). Filing the standalone
/// document's site instead computes the key against the merged origin, and leaves the group with no sources.
@Test func filingAnImportedSpiderUsesTheMergedSitesOrigin() throws {
    let firstOrigin = URL(string: "https://one.example/a.json")!
    let scriptOrigin = URL(string: "https://files.yingxia.invalid/spider.py")!
    let doc = try document(scriptOrigin.absoluteString, keys: ["spider"])
    let standalone = doc.sites[0]
    // Merging gives each site its own origin; a standalone document's site has none.
    var merged = standalone
    merged.provenance = SourceProvenance(origin: scriptOrigin, spider: nil)

    let entries = [SubscriptionEntry(address: scriptOrigin.absoluteString, name: "spider.py", enabled: true)]
    let documents = [scriptOrigin.absoluteString: doc]
    let key = { (site: Site) in SourceFolders.key(site, origin: firstOrigin) }
    func sources(in folder: SourceFolder) -> [String] {
        let groups = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: firstOrigin,
                                       mergedSites: [merged], pinOrder: [], userHidden: { _ in false }, includeHidden: false,
                                       jarURL: nil, folders: [folder], folderKey: key)
        return groups.first { $0.folderID == folder.id }?.sites.map(\.sourceKey) ?? []
    }

    let right = SourceFolder(id: "right", name: "Right", keys: [key(merged)])
    #expect(sources(in: right) == ["spider"])
    let wrong = SourceFolder(id: "wrong", name: "Wrong", keys: [key(standalone)])
    #expect(sources(in: wrong).isEmpty)
}

/// Scripts imported together are filed in one write, so iCloud sees one change for the whole batch (#4408).
@Test @MainActor func movingImportedScriptsTogetherIsOneChange() throws {
    let (store, suite) = try defaults()
    defer { store.removePersistentDomain(forName: suite) }
    let origin = URL(string: "https://files.yingxia.invalid/a.json")!
    let scripts = try document(origin.absoluteString, keys: ["one", "two", "three"])
    let folders = SourceFolders(defaults: store)
    var changes = 0
    folders.onChange = { changes += 1 }
    let id = try #require(folders.create(named: "Scripts", origin: origin))
    folders.move(scripts.sites, origin: origin, to: id)
    #expect(folders.folder(id: id)?.keys.count == 3)
    #expect(changes == 2) // create, then one move for all three
    folders.move([], origin: origin, to: id)
    #expect(changes == 2)
}
