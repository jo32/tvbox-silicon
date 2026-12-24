import Foundation
import Testing
@testable import TVCore

/// Forgetting a removed subscription's own values: its variables and cookies go, every subscription's and
/// other subscriptions' stay.
struct SourceVariablesTests {
    @Test func cleansPastedSingleCredentials() {
        #expect(SourceVariables.cleanValue("  token=abc.;  ", forKey: "site_token") == "abc")
        #expect(SourceVariables.cleanValue("KEY=\"abc\"；", forKey: "APIKey") == "abc")
        #expect(SourceVariables.cleanValue("“token='abc'；”。", forKey: "token") == "abc")
        #expect(SourceVariables.cleanValue("token=abc==,，", forKey: "access_token") == "abc==")
        #expect(SourceVariables.cleanValue(" token=； ", forKey: "token").isEmpty)
        #expect(SourceVariables.cleanValue("abc.def", forKey: "token") == "abc.def")
        #expect(SourceVariables.cleanValue("token=abc; key=xyz", forKey: "token") == "token=abc; key=xyz")
        #expect(SourceVariables.cleanValue("token=hello world。", forKey: "key") == "token=hello world")
    }

    @Test func cleansCookieEdgesOnly() {
        #expect(SourceVariables.cleanValue("  \"token=abc;  key=xyz; note=a b\"； ", forKey: "site_cookie")
                == "token=abc;  key=xyz; note=a b")
        #expect(SourceVariables.cleanValue("token=abc;", forKey: "cookie") == "token=abc")
        #expect(SourceVariables.cleanValue("a=1; b=two words; c=3", forKey: "cookies") == "a=1; b=two words; c=3")
    }

    @Test func otherValuesAreNotReinterpreted() {
        #expect(SourceVariables.cleanValue("  token=literal;  ", forKey: "custom_config") == "token=literal;")
        #expect(SourceVariables.cleanValue("  \"a b\".  ", forKey: "other") == "\"a b\".")
        #expect(SourceVariables.cleanValue("abc\";", forKey: "token") == "abc\"")
    }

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
