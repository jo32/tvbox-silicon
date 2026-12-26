import Foundation
import Testing

// Edit Tab Bar lists the phone's sections (`PhoneTabs`). Podcasts was a More page with no section (#9218), so the
// editor left it out and it stayed at the bottom of More (#10091). The views can't run here: the checks read the source.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

@Test func editTabBarListsPodcastsAtTheEndOfMoreByDefault() throws {
    let rootView = try source("App/RootView.swift")
    let more = try source("App/MoreView.swift")
    let store = try source("App/Store.swift")

    #expect(rootView.contains("case podcasts = \"Podcasts\""), "Podcasts needs a section so the editor can list it")
    #expect(rootView.contains("case .podcasts: PodcastsView()"), "opening Podcasts from the tab bar or More shows its page")

    // Default order: Podcasts sits last in More, as it did when More appended it after the sections.
    #expect(more.contains(".settings, .podcasts]"), "the standard More order ends with Podcasts")
    #expect(more.contains("TabBarEditor(tabs: initial"), "the phone editor still lists PhoneTabs, which now includes Podcasts")
    #expect(more.contains("$0 != .messages && $0 != .podcasts"), "the iPad sidebar still leaves Podcasts out, as it leaves Messages")

    // More draws Podcasts as a section in the saved order, not as a tile stuck after the list.
    #expect(!more.contains("showsPodcasts"), "More no longer appends Podcasts after the ordered sections")
    #expect(more.contains("case .podcasts: store.podcasts.shows.count"), "the Podcasts tile still counts subscribed shows")

    // Saved orders from before this section gain Podcasts in More: PhoneTabs adds sections missing from the stored lists.
    #expect(more.contains("Self.standard.more + Self.standard.bar"), "a stored order still picks up a section a newer version added")

    // Hiding Music still hides Podcasts, as it did when More checked Music itself.
    #expect(store.contains("if hidden.contains(.music), !hidden.contains(.podcasts)"), "Podcasts stays out while Music does")
}
