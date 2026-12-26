import Testing
@testable import TVCore

@Test func musicHomeKeepsItsOrderUntilChanged() {
    #expect(MusicHomeSection.shown(order: "", hidden: "") == [.library, .popular, .videos, .source, .recent])
    #expect(MusicHomeSection.ordered("recent,source") == [.library, .popular, .videos, .recent, .source])
    // A section this version doesn't know, or one saved twice, changes nothing.
    #expect(MusicHomeSection.ordered("recent,later,recent,library,popular,videos,source") == [.recent, .library, .popular, .videos, .source])
}

@Test func musicHomeHidesSectionsButNotItsSource() {
    let hidden = MusicHomeSection.setting(.videos, shown: false, in: "")
    #expect(MusicHomeSection.shown(order: "", hidden: hidden) == [.library, .popular, .source, .recent])
    #expect(MusicHomeSection.setting(.source, shown: false, in: hidden) == hidden)
    #expect(MusicHomeSection.hidden("source,later") == [])
    #expect(MusicHomeSection.setting(.videos, shown: true, in: hidden) == "")
}
