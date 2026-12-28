import Testing
@testable import TVCore

@Test func theShelfShowsTheFrontRecordAndItsNeighbours() {
    #expect(TurntableShelf.visible(scroll: 20.4, count: 100) == Array(13...27))
    #expect(TurntableShelf.visible(scroll: 0, count: 3) == [0, 1, 2])
    #expect(TurntableShelf.visible(scroll: 0, count: 0).isEmpty)
}

@Test func aShelfScrolledPastAShorterQueueShowsItsEnd() {
    #expect(TurntableShelf.visible(scroll: 80, count: 3) == [0, 1, 2])
    #expect(TurntableShelf.visible(scroll: -40, count: 20) == Array(0...7))
    #expect(TurntableShelf.visible(scroll: .nan, count: 2) == [0, 1])
}
