import Testing
@testable import TVCore

@Test func lrcLeadingBOMDoesNotHideTheFirstTimestamp() throws {
    let marked = try #require(MusicLyrics.parse("\u{FEFF}[00:01.25]Fixture A", platform: .ext))
    #expect(marked.synced)
    #expect(marked.lines.map(\.time) == [1.25])
    #expect(marked.lines.map(\.text) == ["Fixture A"])

    let plain = "[00:01]Fixture A\r\n[00:02]Fixture B"
    let expected = try #require(MusicLyrics.parse(plain, platform: .ext))
    #expect(MusicLyrics.parse("\u{FEFF}" + plain, platform: .ext) == expected)
    #expect(expected.lines.map(\.time) == [1, 2])
}

@Test func lrcLeadingBOMPreservesMetadataAndTranslation() throws {
    let original = "\u{FEFF}[offset:500]\n[00:01]Fixture A\n[00:02]Fixture B"
    let translation = "\u{FEFF}[00:01]Label A\n[00:02]Label B"
    let parsed = try #require(MusicLyrics.parse(original, translation: translation, platform: .ext))
    #expect(parsed.lines.map(\.time) == [0.5, 1.5])
    #expect(parsed.lines.map(\.translation) == ["Label A", "Label B"])

    let unsynced = try #require(MusicLyrics.parse("\u{FEFF}Fixture A", platform: .ext))
    #expect(!unsynced.synced)
    #expect(unsynced.plainText == "Fixture A")
}
