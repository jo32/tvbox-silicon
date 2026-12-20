import Foundation
import Testing
@testable import TVCore

/// Forgetting a removed subscription's own values: its variables and cookies go, every subscription's and
/// other subscriptions' stay.
struct SourceVariablesTests {
    @Test func removingConfigsKeepsSharedAndOtherValues() {
        let gone = "https://example.com/sub.json"
        let kept = "https://example.org/other.json"
        let variables = [
            SourceVariable(key: "shared", value: "1", config: nil),
            SourceVariable(key: "own", value: "2", config: gone),
            SourceVariable(key: "other", value: "3", config: kept),
        ]
        #expect(SourceVariables.removing([gone], from: variables).map(\.key) == ["shared", "other"])
        #expect(SourceVariables.removing([], from: variables).count == 3)

        let cookies = [
            SourceCookie(domain: "example.com", name: "a", value: "1", config: nil),
            SourceCookie(domain: "example.com", name: "b", value: "2", config: gone),
            SourceCookie(domain: "example.org", name: "c", value: "3", config: kept),
        ]
        #expect(SourceCookies.removing([gone], from: cookies).map(\.name) == ["a", "c"])
        #expect(SourceCookies.removing([], from: cookies).count == 3)
    }
}
