import Foundation
import Testing
@testable import TVCore

@Suite struct StoreWishesTests {
    @Test func sendsOnlyWhatChanged() {
        func changes(_ wanted: String, _ sent: String) -> [String] { StoreWishes.unsent(wanted: wanted, sent: sent).map { ($0.wanted ? "+" : "-") + $0.item } }
        #expect(changes("shirt", "") == ["+shirt"])
        #expect(changes("shirt", "shirt").isEmpty)
        #expect(changes("", "shirt") == ["-shirt"])
        #expect(changes("bundle", "shirt") == ["+bundle", "-shirt"])
        #expect(StoreWishes.list(StoreWishes.names("shirt,bundle")) == "bundle,shirt")
    }

}
