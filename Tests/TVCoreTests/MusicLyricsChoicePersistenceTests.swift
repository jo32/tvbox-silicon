import Foundation
import Testing
@testable import TVCore

@Test func lyricsCandidateUsesUnknownDurationForNonfiniteCatalogMetadata() {
    for duration in [Double.infinity, -.infinity, .nan, 0, -1] {
        let track = MusicTrack(platform: .qq, songID: "fixture", title: "Placeholder", artists: [], duration: duration)
        let candidate = MusicLyricsCandidate(track, platform: .qq)
        #expect(candidate != nil)
        #expect(candidate?.duration == nil)
    }
    let valid = MusicLyricsCandidate(platform: .qq, songID: "fixture", title: "Placeholder", artists: [], duration: 12.5)
    #expect(valid.duration == 12.5)
}

@Test func unencodableLyricsChoicePreservesSavedPreferences() throws {
    let suite = "LyricsChoicePersistence." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
    let store = MusicImportedLyricsStore(folder: folder)
    let preferences = MusicLyricsPreferences(defaults: defaults, imports: store)
    let previous = MusicLyricsCandidate(platform: .qq, songID: "first", title: "Placeholder A", artists: [])
    var malformed = MusicLyricsCandidate(platform: .netease, songID: "second", title: "Placeholder B", artists: [])
    malformed.duration = .infinity // Public mutable metadata can bypass the initializer.
    #expect(throws: (any Error).self) { try JSONEncoder().encode(malformed) }

    preferences.setChoice(previous, for: "saved-choice")
    preferences.setChoice(malformed, for: "saved-choice")
    #expect(preferences.choice(for: "saved-choice") == previous)

    // Empty content fixture, only testing persistence (not reproducing any lyrics).
    let imported = MusicLyrics(lines: [], synced: false, platform: .ext)
    #expect(preferences.setImportedLyrics(imported, for: "saved-import"))
    preferences.setChoice(malformed, for: "saved-import")
    #expect(preferences.importedLyrics(for: "saved-import") == imported)
    #expect(preferences.choice(for: "saved-import") == nil)

    // A valid replacement or an explicit reset still works.
    preferences.setChoice(previous, for: "saved-import")
    #expect(preferences.importedLyrics(for: "saved-import") == nil)
    #expect(preferences.choice(for: "saved-import") == previous)
    preferences.setChoice(nil, for: "saved-choice")
    #expect(preferences.choice(for: "saved-choice") == nil)
}
