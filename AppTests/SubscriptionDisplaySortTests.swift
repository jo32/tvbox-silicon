import TVCore
import XCTest
@testable import PlaybackHistoryQA

@MainActor final class SubscriptionDisplaySortTests: XCTestCase {
    private func entry(_ address: String, name: String, enabled: Bool = true,
                       addedAt: Date? = nil) -> SubscriptionEntry {
        SubscriptionEntry(address: address, name: name, enabled: enabled, addedAt: addedAt)
    }

    func testImportTimeSortsNewestFirst() {
        let earlier = entry("https://example.com/earlier", name: "Earlier",
                            addedAt: Date(timeIntervalSince1970: 10))
        let later = entry("https://example.com/later", name: "Later",
                          addedAt: Date(timeIntervalSince1970: 20))

        let sorted = SubscriptionDisplaySort.importTime.sorted([earlier, later], hasError: { _ in false })
        XCTAssertEqual(sorted.map(\.address), [later.address, earlier.address])
    }

    func testImportTimeKeepsUndatedEntriesLastInTheirStoredOrder() {
        let dated = entry("https://example.com/dated", name: "Dated", addedAt: Date(timeIntervalSince1970: 40))
        let undatedB = entry("https://example.com/b", name: "B"), undatedA = entry("https://example.com/a", name: "A")
        let sorted = SubscriptionDisplaySort.importTime.sorted([undatedB, undatedA, dated], hasError: { _ in false })
        XCTAssertEqual(sorted.map(\.address), [dated.address, undatedB.address, undatedA.address])
    }

    func testSubscriptionSearchMatchesTitleNoteAndAddress() {
        var named = entry("https://example.com/alpha.json", name: "Alpha Warehouse", enabled: false)
        named.note = "weekend"
        let other = entry("https://example.com/beta.json", name: "Beta", enabled: false)
        XCTAssertTrue(SubscriptionSearch.matches(named, query: "alpha"))
        XCTAssertTrue(SubscriptionSearch.matches(named, query: "WEEKEND"))
        XCTAssertTrue(SubscriptionSearch.matches(named, query: "alpha.json"))
        XCTAssertTrue(SubscriptionSearch.matches(named, query: "  "))
        XCTAssertFalse(SubscriptionSearch.matches(other, query: "alpha"))
    }

    func testImportTimeSortRunsAfterStatusFilter() {
        let onOlder = entry("https://example.com/on-older", name: "On older", enabled: true,
                            addedAt: Date(timeIntervalSince1970: 10))
        let offNewest = entry("https://example.com/off-newest", name: "Off newest", enabled: false,
                              addedAt: Date(timeIntervalSince1970: 30))
        let onNewest = entry("https://example.com/on-newest", name: "On newest", enabled: true,
                             addedAt: Date(timeIntervalSince1970: 20))
        let visible = [onOlder, offNewest, onNewest].filter {
            SubscriptionStatusFilter.on.keeps($0, hasError: false)
        }

        let sorted = SubscriptionDisplaySort.importTime.sorted(visible, hasError: { _ in false })
        XCTAssertEqual(sorted.map(\.address), [onNewest.address, onOlder.address])
    }
}

#if !os(tvOS)
@MainActor final class LocalSubscriptionSourceTests: XCTestCase {
    func testImportedPlaylistOpensOnlyWhileVisibleAndOn() throws {
        let origin = ImportedFiles.address(named: "news.m3u")
        let copy = try Subscription.parse(Data("#EXTM3U\n#EXTINF:-1,News\nhttps://tv.example/news\n".utf8), origin: origin)
        var entry = SubscriptionEntry(address: origin.absoluteString)
        func source(hidden: Bool = false) -> LocalSubscriptionSource? {
            LocalSubscriptionSource(entry, document: copy, group: nil, imported: true, liveHidden: { _ in hidden })
        }
        guard case .playlist(let live) = try XCTUnwrap(source()) else { return XCTFail("Expected a playlist") }
        XCTAssertEqual(live.url, origin)
        XCTAssertNil(source(hidden: true))
        entry.liveEnabled = false
        XCTAssertNil(source())
        entry.liveEnabled = true
        entry.enabled = false
        XCTAssertNil(source())
    }

    func testRemoteSingleLiveSubscriptionOpensOnItsPlaylist() throws {
        // A remote m3u subscription with one live source opens directly, like an
        // imported file (#11348); a remote single site still goes to the list.
        let origin = try XCTUnwrap(URL(string: "https://tv.example/live.m3u"))
        let copy = try Subscription.parse(Data("#EXTM3U\n#EXTINF:-1,News\nhttps://tv.example/news\n".utf8), origin: origin)
        let entry = SubscriptionEntry(address: origin.absoluteString)
        guard case .playlist = try XCTUnwrap(
            LocalSubscriptionSource(entry, document: copy, group: nil, imported: false, liveHidden: { _ in false }))
        else { return XCTFail("Expected a playlist") }

        let siteOrigin = try XCTUnwrap(URL(string: "https://tv.example/one.json"))
        let siteCopy = try Subscription.parse(
            Data(#"{"sites":[{"key":"a","name":"a","type":1,"api":"https://api.example/a"}]}"#.utf8),
            origin: siteOrigin)
        let siteEntry = SubscriptionEntry(address: siteOrigin.absoluteString)
        let group = SourceGroup(kind: .subscription(siteEntry.address), title: siteEntry.title, sites: siteCopy.sites)
        XCTAssertNil(LocalSubscriptionSource(siteEntry, document: siteCopy, group: group,
                                             imported: false, liveHidden: { _ in false }))
    }

    func testPlaylistRemovalOnlyTargetsTheOpenedFileWhenURLsMatch() throws {
        let suite = "playlist-removal." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store(defaults: defaults)
        let data = Data(#"{"lives":[{"name":"News","url":"https://tv.example/news.m3u"}]}"#.utf8)
        let first = try Subscription.parse(data, origin: ImportedFiles.address(named: "first.json"))
        let second = try Subscription.parse(data, origin: ImportedFiles.address(named: "second.json"))
        let address = second.origin.absoluteString
        store.subscriptions = [SubscriptionEntry(address: first.origin.absoluteString), SubscriptionEntry(address: address)]
        store.landDeferredCopies([first.origin.absoluteString: first, address: second])
        let live = try XCTUnwrap(second.lives.first)
        XCTAssertEqual(store.playlistSubscription(live, address: address)?.address, address)
        store.subscriptions.removeLast()
        XCTAssertNil(store.playlistSubscription(live, address: address))
    }

    func testImportedSpiderOpensItsVisibleMergedSourceWhenKeysClash() throws {
        let origin = ImportedFiles.address(named: "shows.py")
        let script = Data("class Spider: pass".utf8)
        let first = try Subscription.parse(script, origin: XCTUnwrap(URL(string: "https://tv.example/shows.py")))
        let copy = try Subscription.parse(script, origin: origin)
        let merged = try XCTUnwrap(Subscription.merge([first, copy]))
        var entry = SubscriptionEntry(address: origin.absoluteString)
        let group = SourceGroup(kind: .subscription(entry.address), title: entry.title, sites: merged.sites.filter { $0.provenance?.origin == origin })
        func source(_ visible: SourceGroup?) -> LocalSubscriptionSource? {
            LocalSubscriptionSource(entry, document: copy, group: visible, imported: true, liveHidden: { _ in false })
        }
        guard case .site(let site) = try XCTUnwrap(source(group)) else { return XCTFail("Expected a source") }
        XCTAssertNotEqual(site.key, site.sourceKey)
        XCTAssertEqual(site.origin(or: merged.origin), origin)
        XCTAssertNil(source(nil))
        entry.sitesEnabled = false
        XCTAssertNil(source(group))
    }

    func testHidingOneOfTwoSourcesDoesNotSkipTheList() throws {
        let origin = ImportedFiles.address(named: "pair.json")
        let copy = try Subscription.parse(Data("""
        {"sites":[{"key":"a","type":1,"api":"https://tv.example/a"},
                  {"key":"b","type":1,"api":"https://tv.example/b","hide":1}]}
        """.utf8), origin: origin)
        let entry = SubscriptionEntry(address: origin.absoluteString)
        let group = SourceGroup(kind: .subscription(entry.address), title: entry.title, sites: copy.sites.filter { !$0.hidden })
        XCTAssertNil(LocalSubscriptionSource(entry, document: copy, group: group, imported: true, liveHidden: { _ in false }))
    }
}
#endif

@MainActor final class SourceFolderDeferredCopyTests: XCTestCase {
    /// A group counted right after launch, before a switched-off subscription's saved copy has been
    /// read in the background, counts that subscription's sources once the copy lands.
    func testGroupCountIncludesDisabledSubscriptionAfterItsCopyLands() throws {
        let suite = "folder-deferred." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store(defaults: defaults)
        let origin = try XCTUnwrap(URL(string: "https://off.example/a.json"))
        let copy = try Subscription.parse(
            Data(#"{"sites":[{"key":"a","name":"a","type":1,"api":"https://api.example/a"}]}"#.utf8),
            origin: origin)
        store.subscriptions = [SubscriptionEntry(address: origin.absoluteString, enabled: false)]
        let folder = try XCTUnwrap(store.sourceFolders.create(named: "Mine", with: copy.sites, origin: origin))
        XCTAssertEqual(store.sourceFolderKeys(folder).count, 0)
        store.landDeferredCopies([origin.absoluteString: copy])
        XCTAssertEqual(store.sourceFolderKeys(folder).count, 1)
        // Landing the same copy again changes nothing.
        store.landDeferredCopies([origin.absoluteString: copy])
        XCTAssertEqual(store.sourceFolderKeys(folder).count, 1)
    }
}

final class SubscriptionFileDropTests: XCTestCase {
    func testDroppedSourceFilesAreTakenByExtensionOnly() {
        for name in ["tvbox.json", "spider.PY", "live.m3u", "book.epub", "private.yxjs"] {
            XCTAssertTrue(SubscriptionFile.handles(URL(fileURLWithPath: "/tmp/" + name)), name)
        }
        XCTAssertFalse(SubscriptionFile.handles(URL(fileURLWithPath: "/tmp/movie.mp4")))
        XCTAssertFalse(SubscriptionFile.handles(URL(fileURLWithPath: "/tmp/folder")))
        XCTAssertFalse(SubscriptionFile.handles(URL(string: "https://example.com/tvbox.json")!))
    }
}
