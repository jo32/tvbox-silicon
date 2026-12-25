import Foundation
import Testing
@testable import TVCore

private func folderFeed(_ id: Int, _ folder: String?, unread: Int? = nil, enabled: Bool? = nil) -> FeedSubscription {
    FeedSubscription(address: URL(string: "https://example.com/feed/\(id)")!, title: "Feed \(id)",
                     unread: unread, enabled: enabled, folder: folder)
}

@Test func feedFoldersPreserveOutlineOrderAndUnreadCounts() {
    let feeds = [
        folderFeed(1, nil, unread: 1),
        folderFeed(2, "News / Technology", unread: 4),
        folderFeed(3, "Ungrouped", unread: 3),
        folderFeed(4, "News / Technology", unread: 9, enabled: false),
        folderFeed(5, nil),
        folderFeed(6, "News", unread: -10),
    ]
    let groups = FeedFolders.groups(feeds: feeds)
    #expect(groups.map(\.folder) == ["News / Technology", "Ungrouped", "News", nil])
    #expect(groups[0].feeds == [feeds[1], feeds[3]])
    #expect(groups.map(\.unread) == [13, 3, 0, 1])
    #expect(groups[1].id != groups[3].id)
    // The same grouping helper can count only feeds in a filter without changing the originals.
    let enabled = FeedFolders.groups(feeds: feeds.filter(\.isEnabled))
    #expect(enabled.first?.unread == 4)
    #expect(FeedFolders.groups(feeds: []).isEmpty)
    #expect(FeedFolders.unread(feeds: [folderFeed(7, "News", unread: .max), folderFeed(8, "News", unread: 1)]) == .max)
}

@Test func collapsedFeedFolderPreferenceIsBoundedAndProfileLocal() throws {
    let suite1 = "feedFolders." + UUID().uuidString
    let suite2 = "feedFolders." + UUID().uuidString
    let defaults1 = try #require(UserDefaults(suiteName: suite1))
    let defaults2 = try #require(UserDefaults(suiteName: suite2))
    defer {
        defaults1.removePersistentDomain(forName: suite1)
        defaults2.removePersistentDomain(forName: suite2)
    }
    let groups = FeedFolders.groups(feeds: (1...205).map { folderFeed($0, "Folder \($0)") })
    let first = try #require(groups.first?.id)
    #expect(FeedFolders.load(defaults: defaults1, among: groups).isEmpty)
    let collapsed = FeedFolders.toggle(first, collapsed: [], among: groups, defaults: defaults1)
    #expect(collapsed == [first])
    #expect(FeedFolders.load(defaults: defaults1, among: groups) == collapsed)
    #expect(FeedFolders.load(defaults: defaults2, among: groups).isEmpty)
    // Only actual deletion, not a transient visible-feed filter, is passed to the persisted-state helper.
    #expect(FeedFolders.knownCollapsed([first, first, "gone"], among: groups) == [first])
    #expect(FeedFolders.knownCollapsed([first], among: Array(groups.dropFirst())).isEmpty)
    #expect(FeedFolders.toggle(first, collapsed: collapsed, among: groups, defaults: defaults1).isEmpty)
    let full = FeedFolders.knownCollapsed(groups.map(\.id), among: groups)
    #expect(full.count == FeedFolders.maximumRemembered)
    let newest = try #require(groups.last?.id)
    let next = FeedFolders.toggle(newest, collapsed: full, among: groups, defaults: defaults1)
    #expect(next.count == FeedFolders.maximumRemembered)
    #expect(next.first == newest)
    #expect(!next.contains(full.last!))
    #expect(FeedFolders.load(defaults: defaults1, among: groups) == next)
}
