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
    #expect(try line("static let standard = PhoneTabs(", in: more).hasSuffix(".settings, .podcasts, .audiobooks, .radio])"))
    #expect(try line("static let phoneOnly", in: more).contains("[.messages, .podcasts, .audiobooks, .radio]"))
    #expect(more.contains(".messages, .settings, .podcasts, .audiobooks, .radio,\n"), "a long press on a tab can open them")
}

@Test func listeningPagesStayOutOfTheSidebars() throws {
    let sidebars = [("App/MoreView.swift", "static let sidebarStandard"), ("App/RootView.swift", "static let launchChoices"),
                    ("App/SettingsView.swift", "static let standard: [AppSection]")]
    for (path, marker) in sidebars {
        let list = try line(marker, in: try source(path))
        #expect(!list.contains(".podcasts") && !list.contains(".audiobooks") && !list.contains(".radio"), "\(marker)")
    }
}
