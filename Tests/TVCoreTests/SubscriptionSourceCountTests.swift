import Testing
@testable import TVCore

@Suite("SubscriptionFiling source count")
struct SubscriptionSourceCountTests {
    @Test("shows visible / total only when some sources are hidden")
    func sourceCountText() {
        #expect(SubscriptionFiling.sourceCountText(visible: 75, total: 75) == L10n.text("%lld sources", 75))
        #expect(SubscriptionFiling.sourceCountText(visible: 26, total: 75) == L10n.text("%lld / %lld sources", 26, 75))
        #expect(SubscriptionFiling.sourceCountText(visible: 0, total: 10) == L10n.text("%lld / %lld sources", 0, 10))
    }
}
