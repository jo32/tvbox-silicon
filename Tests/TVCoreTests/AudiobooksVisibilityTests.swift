import Foundation
import Testing

/// Switching Audiobooks off in Settings › Appearance & Tab Bar › Hide or Show Sections must also take Music's
/// Audiobooks tile out of My Library (#10600). The app side can't run in a unit test, so these read its source.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

private func snippet(_ marker: String, lines: Int, in text: String) throws -> String {
    let all = text.split(separator: "\n", omittingEmptySubsequences: false)
    let start = try #require(all.firstIndex { $0.contains(marker) }, "missing `\(marker)`")
    return all[start..<min(start + lines, all.count)].joined(separator: "\n")
}

@Test func audiobooksTileHonoursTheSectionsSwitch() throws {
    let store = try snippet("var hasAudiobooksPage: Bool {", lines: 6, in: source("App/Store.swift"))
    let lines = store.split(separator: "\n")
    let guardIndex = try #require(lines.firstIndex { $0.contains("guard !userHiddenSections.contains(.audiobooks)") },
                                  "Music's Audiobooks tile must respect the viewer's Audiobooks section switch")
    let shelfIndex = try #require(lines.firstIndex { $0.contains("NovelLibrary.shown") })
    #expect(guardIndex < shelfIndex, "the switch is checked before the bookshelf and explorable-source fallbacks")
    // Novels can be hidden automatically while an audiobook is still on the shelf; that must not hide the tile.
    #expect(store.contains("|| !hiddenSections.contains(.novels)"))
}

@Test func sectionsSwitchWritesUserHiddenSections() throws {
    let settings = try source("App/SettingsView.swift")
    #expect(settings.contains("store.userHiddenSections.insert(section)"))
    #expect(settings.contains("store.userHiddenSections.remove(section)"))
}

@Test func musicLibraryOnlyListsAudiobooksWhenAllowed() throws {
    let library = try source("App/MusicLibraryGroup.swift")
    #expect(try snippet("if store.hasAudiobooksPage {", lines: 3, in: library).contains("kind: .audiobooks"))
}
