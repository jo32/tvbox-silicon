import Testing
@testable import TVCore

@Test func aRunOfEpisodesIsPickedByNumber() {
    let names = (1...100).map { "第\($0)集" }
    #expect(EpisodeRange.indices(in: names, from: 21, count: 3) == [20, 21, 22])
    // Past the end: what there is.
    #expect(EpisodeRange.indices(in: names, from: 99, count: 20) == [98, 99])
    #expect(EpisodeRange.indices(in: names, from: 101, count: 5).isEmpty)
    // The newest first, or a list that starts later, still goes by the numbers.
    #expect(EpisodeRange.indices(in: names.reversed(), from: 1, count: 2) == [98, 99])
    #expect(EpisodeRange.indices(in: ["第11集", "第12集", "第13集", "预告"], from: 12, count: 10) == [1, 2])
    #expect(EpisodeRange.goesByNumber(names) && EpisodeRange.goesByNumber(["第11集", "第12集", "第13集", "预告"]))
}

@Test func aRunOfEpisodesWithoutNumbersIsPickedByPlace() {
    #expect(EpisodeRange.indices(in: ["开端", "相遇", "离别"], from: 2, count: 5) == [1, 2])
    // Two seasons in one list repeat their numbers: the page says it goes by the list.
    #expect(!EpisodeRange.goesByNumber(["第1集", "第2集", "第1集", "第2集"]) && !EpisodeRange.goesByNumber(["开端", "相遇", "离别"]))
    #expect(EpisodeRange.indices(in: ["第1集", "第2集", "第1集", "第2集"], from: 3, count: 1) == [2])
    #expect(EpisodeRange.indices(in: ["第1集"], from: 0, count: 1).isEmpty)
    #expect(EpisodeRange.indices(in: ["第1集"], from: 1, count: 0).isEmpty)
    #expect(EpisodeRange.indices(in: ["第1集", "第2集"], from: 2, count: .max) == [1])
}
