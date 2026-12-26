import Foundation
import Testing

// Podcasts and Audiobooks are sections of the phone's tab bar and More (#10091, #10033, #10058). The app's side can't run
// in a unit test, so these read its source.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

/// The line of `text` that starts the declaration `marker`.
private func line(_ marker: String, in text: String) throws -> Substring {
    try #require(text.split(separator: "\n").first { $0.contains(marker) }, "missing `\(marker)`")
}

@Test func listeningPagesStayAtTheEndOfMore() throws {
    let more = try source("App/MoreView.swift")
    // Last, where More listed them before they were sections; a saved order gets them there too (`PhoneTabs(stored:)`).
    #expect(try line("static let standard = PhoneTabs(", in: more).hasSuffix(".settings, .rss, .podcasts, .audiobooks])"))
    #expect(try line("static let phoneOnly", in: more).contains("[.messages, .podcasts, .audiobooks]"))
    #expect(more.contains(".messages, .settings, .rss, .podcasts, .audiobooks,\n"), "a long press on a tab can open them")
}

@Test func listeningPagesStayOutOfTheSidebars() throws {
    let sidebars = [("App/MoreView.swift", "static let sidebarStandard"), ("App/RootView.swift", "static let launchChoices"),
                    ("App/SettingsView.swift", "static let standard: [AppSection]")]
    for (path, marker) in sidebars {
        let list = try line(marker, in: try source(path))
        #expect(!list.contains(".podcasts") && !list.contains(".audiobooks"), "\(marker)")
    }
}

@Test func rssIsAnOrderableSectionAgain() throws {
    let more = try source("App/MoreView.swift")
    // RSS reading is a section Edit Tab Bar can place, like Podcasts and Audiobooks; a saved order keeps it.
    #expect(try line("static let sidebarStandard", in: more).contains(".novels, .rss, .search"))
    #expect(!more.contains("$0 != .rss"), "a saved tab order no longer drops RSS")
}
