import Testing
@testable import TVCore

@Test func searchEndJumpDoesNotStartOrChainPages() {
    var paging = SearchEndPaging.automatic
    #expect(!paging.allowsAutomaticLoad(footerVisible: false))
    #expect(paging.allowsAutomaticLoad(footerVisible: true))

    // Set before animating. Neither reaching the footer nor a pending request finishing can fetch more.
    paging = .pausedAfterJump
    #expect(!paging.allowsAutomaticLoad(footerVisible: true))
    #expect(!paging.allowsAutomaticLoad(footerVisible: false))
    #expect(!paging.allowsAutomaticLoad(footerVisible: true))

    // A manual scroll, Load More or new result scope returns the ordinary footer behavior.
    paging = .automatic
    #expect(!paging.allowsAutomaticLoad(footerVisible: false))
    #expect(paging.allowsAutomaticLoad(footerVisible: true))
}
