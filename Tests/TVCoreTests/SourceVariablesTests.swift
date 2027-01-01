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

/// A saved list that no longer decodes is kept beside the real one before the next save
/// replaces it, for source variables and source cookies alike.
@Test func damagedSavedValuesAreSetAsideBeforeNextSave() throws {
    let variablesBefore = try SourceVariables.vault.read()
    let cookiesBefore = try SourceCookies.vault.read()
    defer {
        try? SourceVariables.vault.write(variablesBefore)
        try? SourceCookies.vault.write(cookiesBefore)
        try? SourceVariables.vault.store.set(nil, "source-variables.damaged")
        try? SourceCookies.vault.store.set(nil, "source-cookies.damaged")
    }
    let damaged = Data("[{\"key\":".utf8)
    try SourceVariables.vault.write(damaged)
    #expect(try SourceVariables.load().isEmpty)
    #expect(try SourceVariables.vault.store.data("source-variables.damaged") == damaged)
    try SourceVariables.save([SourceVariable(key: "site_token", value: "new", config: nil)])
    #expect(try SourceVariables.load().map(\.key) == ["site_token"])
    #expect(try SourceVariables.vault.store.data("source-variables.damaged") == damaged)

    try SourceCookies.vault.write(damaged)
    #expect(try SourceCookies.load().isEmpty)
    #expect(try SourceCookies.vault.store.data("source-cookies.damaged") == damaged)
    try SourceCookies.save([SourceCookie(domain: "example.com", name: "session", value: "new", config: nil)])
    #expect(try SourceCookies.load().map(\.name) == ["session"])
    #expect(try SourceCookies.vault.store.data("source-cookies.damaged") == damaged)
}
