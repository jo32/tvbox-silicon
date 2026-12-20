import Foundation
import Testing
@testable import TVCore

private func temporaryRoot() -> URL {
    let root = URL.temporaryDirectory.appending(path: "feed-package-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private let mixedOPML = """
<?xml version="1.0" encoding="UTF-8"?>
<opml version="2.0"><head><title>Mixed</title></head><body>
 <outline text="Shows" title="Shows">
  <outline text="Talk Show" type="podcast" xmlUrl="https://shows.example.com/talk.xml"/>
  <outline text="Daily" type="rss" xmlUrl="https://feeds.example.com/daily.xml"/>
 </outline>
 <outline text="Odd" type="link" xmlUrl="https://feeds.example.com/odd.xml"/>
 <outline text="Plain" xmlUrl="https://feeds.example.com/plain.xml"/>
</body></opml>
"""

/// Only `type="podcast"` marks a podcast outline; every other type, or none, is an article
/// feed, as OPML lists have always been read. The folder path is kept either way.
@Test func opmlPodcastOutlinesAreMarked() throws {
    let outlines = try #require(OPMLParser.outlines(Data(mixedOPML.utf8)))
    #expect(outlines.map(\.kind) == [.podcast, .article, .article, .article])
    #expect(outlines.map(\.folder) == ["Shows", "Shows", nil, nil])
}

/// A package sync splits its outlines, drops members the list no longer names, keeps the
/// master switch across refreshes, and never brings back a member removed by hand.
@Test func feedPackageSyncAndMasterSwitch() throws {
    let root = temporaryRoot()
    let packages = FeedPackageLibrary(root: root)
    let address = URL(string: "https://example.com/list.opml")!
    let talk = FeedOutline(title: "Talk", address: URL(string: "https://shows.example.com/talk.xml")!, kind: .podcast)
    let daily = FeedOutline(title: "Daily", address: URL(string: "https://feeds.example.com/daily.xml")!)

    let first = packages.sync(address: address, title: "Mixed", outlines: [talk, daily])
    #expect(first.podcasts == [talk])
    #expect(first.articles == [daily])
    #expect(first.dropped.isEmpty)
    #expect(first.package.enabled)

    // The same list again changes nothing.
    let again = packages.sync(address: address, title: "Mixed", outlines: [talk, daily])
    #expect(again.dropped.isEmpty)
    #expect(again.package.members == first.package.members)

    // The master switch survives a refresh; a dropped member is reported once.
    _ = packages.setEnabled(address, false)
    let shrunk = packages.sync(address: address, title: "Mixed", outlines: [talk])
    #expect(shrunk.dropped == [daily.address])
    #expect(!shrunk.package.enabled)

    // A member removed by hand stays out however often the package refreshes.
    packages.noteRemoved(talk.address)
    let afterRemoval = packages.sync(address: address, title: "Mixed", outlines: [talk, daily])
    #expect(afterRemoval.podcasts.isEmpty)
    #expect(afterRemoval.articles == [daily])

    // The record persists, switch and tombstone included.
    let reopened = FeedPackageLibrary(root: root)
    #expect(reopened.package(address)?.enabled == false)
    #expect(reopened.package(address)?.removed == [talk.address])
    #expect(reopened.removePackage(address) == [daily.address])
    #expect(reopened.package(address) == nil)
}

/// Package members carry the package and its switch: the effective state is the package's
/// switch and the member's own, and turning the package off and on leaves the member's own
/// switch as it was.
@Test @MainActor func packageMembersFollowTheMasterSwitch() throws {
    let root = temporaryRoot()
    let packages = FeedPackageLibrary(root: root)
    let feeds = FeedLibrary(root: root, packages: packages)
    let address = URL(string: "https://example.com/list.opml")!
    let daily = FeedOutline(title: "Daily", address: URL(string: "https://feeds.example.com/daily.xml")!)
    let talk = FeedOutline(title: "Talk", address: URL(string: "https://shows.example.com/talk.xml")!, kind: .podcast)

    _ = packages.sync(address: address, title: "Mixed", outlines: [daily, talk])
    #expect(feeds.add([daily], package: address) == 1)
    let library = PodcastLibrary(store: nil, packages: packages)
    #expect(library.addPackageShows([talk], package: address) == 1)
    // Importing the same package again adds nothing on either side.
    #expect(feeds.add([daily], package: address) == 0)
    #expect(library.addPackageShows([talk], package: address) == 0)

    feeds.setEnabled(daily.address, false)
    _ = packages.setEnabled(address, false)
    feeds.setPackageEnabled(address, false)
    library.setPackageEnabled(address, false)
    #expect(feeds.subscription(daily.address)?.isEnabled == false)
    #expect(library.show(talk.address)?.isEnabled == false)
    #expect(feeds.refreshable.isEmpty)

    _ = packages.setEnabled(address, true)
    feeds.setPackageEnabled(address, true)
    library.setPackageEnabled(address, true)
    // The member turned off by hand stays off; the show comes back.
    #expect(feeds.subscription(daily.address)?.isOn == false)
    #expect(feeds.subscription(daily.address)?.isEnabled == false)
    #expect(library.show(talk.address)?.isEnabled == true)

    // Removing a member by hand notes it on the package.
    feeds.remove(daily.address)
    library.unsubscribe(talk.address)
    #expect(Set(packages.package(address)?.removed ?? []) == [daily.address, talk.address])
}
