import Foundation
import Testing
@testable import TVCore

private let bookA = NovelBook(sourceKey: "source-a", url: "https://a.test/book", name: "红月", author: "姜草")
private let bookB = NovelBook(sourceKey: "source-b", url: "https://b.test/book", name: "红月", author: "姜草")
private let bookC = NovelBook(sourceKey: "source-c", url: "https://c.test/book", name: "红月", author: "姜草")
private let otherBook = NovelBook(sourceKey: "source-a", url: "https://a.test/other", name: "另一本", author: "姜草")

/// #4600: pinning a source puts it first for that book in pin order; the same source pressed again unpins it, and
/// the last unpin leaves no empty entry.
@Test func togglingPinsKeepsPinOrderAndUnpins() {
    var pins = NovelSourcePins()
    #expect(pins.isEmpty)
    pins.toggle("source-c", for: bookA)
    pins.toggle("source-a", for: bookA)
    #expect(pins.keys(for: bookA) == ["source-c", "source-a"])
    #expect(pins.isPinned("source-c", for: bookA))
    #expect(!pins.isPinned("source-b", for: bookA))
    #expect(pins.ordered([bookA, bookB, bookC], for: bookA).map(\.sourceKey) == ["source-c", "source-a", "source-b"])
    pins.toggle("source-c", for: bookA)
    #expect(pins.keys(for: bookA) == ["source-a"])
    #expect(pins.ordered([bookA, bookB, bookC], for: bookA).map(\.sourceKey) == ["source-a", "source-b", "source-c"])
    pins.toggle("source-a", for: bookA)
    #expect(pins.isEmpty)
}

/// #4600: pins belong to one book, and an audiobook is a different book from the text of the same title.
@Test func pinsArePerBookAndIgnoreBlankKeys() {
    var pins = NovelSourcePins()
    let audio = NovelBook(sourceKey: "source-b", url: "https://b.test/audio", name: "红月", author: "姜草", isAudio: true)
    pins.toggle("source-b", for: bookA)
    pins.toggle("source-c", for: otherBook)
    pins.toggle("source-b", for: audio)
    #expect(pins.keys(for: bookA) == ["source-b"])
    #expect(pins.keys(for: otherBook) == ["source-c"])
    #expect(pins.keys(for: audio) == ["source-b"])
    // The same book from another source is the same book.
    #expect(pins.keys(for: bookB) == ["source-b"])
    pins.toggle("", for: bookA)
    #expect(pins.keys(for: bookA) == ["source-b"])
    // A pinned key with no copy in the list is skipped; the rest keep their order.
    #expect(pins.ordered([bookA, bookB], for: otherBook).map(\.sourceKey) == ["source-a", "source-b"])
    #expect(pins.ordered([bookA, bookB], for: bookC).map(\.sourceKey) == ["source-b", "source-a"])
}

/// #4600: pins survive being written to and read back, and a saved file with duplicate or blank keys loads cleanly.
@Test func pinsRoundTripAndLoadCleaned() throws {
    var pins = NovelSourcePins()
    pins.toggle("source-b", for: bookA)
    pins.toggle("source-a", for: bookA)
    let decoded = try JSONDecoder().decode(NovelSourcePins.self, from: try JSONEncoder().encode(pins))
    #expect(decoded == pins)
    #expect(decoded.keys(for: bookA) == ["source-b", "source-a"])

    let rawPins: [String: [String: [String]]] = ["pins": [bookA.match: ["source-a", "source-a", "", "source-b"], "": ["source-x"]]]
    let raw = try JSONEncoder().encode(rawPins)
    let cleaned = try JSONDecoder().decode(NovelSourcePins.self, from: raw)
    #expect(cleaned.keys(for: bookA) == ["source-a", "source-b"])
    #expect(cleaned.keys(for: otherBook).isEmpty)
}
