import Testing
@testable import TVCore

/// A long table of contents jumps by groups of 50 or 100, in the order shown (#11142, #11143).
@Test func novelChapterGroupsJumpByFiftyOrAHundredInTheOrderShown() {
    #expect(NovelChapterGroups.make(count: 100, size: 100, newestFirst: false).isEmpty)
    #expect(NovelChapterGroups.make(count: 0, size: 50, newestFirst: false).isEmpty)
    let oldest = NovelChapterGroups.make(count: 1757, size: 100, newestFirst: false)
    #expect(oldest.count == 18)
    #expect(oldest.first?.label == "1–100" && oldest.last?.label == "1701–1757")
    #expect(oldest.map(\.offset) == Array(stride(from: 0, to: 1757, by: 100)))
    // Newest first, the first group is the book's last chapters, labelled by their places.
    let newest = NovelChapterGroups.make(count: 1757, size: 100, newestFirst: true)
    #expect(newest.first?.label == "1757–1658" && newest.last?.label == "57–1")
    let fifties = NovelChapterGroups.make(count: 1757, size: 50, newestFirst: false)
    #expect(fifties.count == 36 && fifties[1].label == "51–100")
    // A size nobody offers is read as 100, as a stored value from another build would be.
    #expect(NovelChapterGroups.size(30) == 100)
    #expect(NovelChapterGroups.make(count: 250, size: 30, newestFirst: false).map(\.label) == ["1–100", "101–200", "201–250"])
    #expect(NovelChapterGroups.group(ofPlace: 0, count: 1757, size: 100) == 0)
    #expect(NovelChapterGroups.group(ofPlace: 1756, count: 1757, size: 100) == 17)
    #expect(NovelChapterGroups.group(ofPlace: 50, count: 100, size: 100) == nil)
    #expect(NovelChapterGroups.group(ofPlace: 1757, count: 1757, size: 100) == nil)
}
