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

    @Test func saysWhoWantsWhat() throws {
        let request = try StoreWishes.request("shirt", wanted: true, install: "AAAAAAAA-0000-0000-0000-00000000000A")
        let wish = try JSONDecoder().decode(StoreWishes.Wish.self, from: try #require(request.httpBody))
        #expect(request.httpMethod == "POST")
        #expect(wish == .init(install: "AAAAAAAA-0000-0000-0000-00000000000A", platform: "macos", item: "shirt", wanted: true))
    }
}
