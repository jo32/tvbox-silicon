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

    /// Changing a subscription's address rekeys its own values to the new config: the address it was added
    /// at and the origin it answered from both move, a value the new address already has wins, and every
    /// subscription's and other subscriptions' values stay.
    @Test func movingConfigsRekeysOwnValuesAndKeepsTheRest() {
        let address = "https://example.com/sub.json"
        let origin = "https://cdn.example.com/sub.json"
        let target = "https://mirror.example.net/sub.json"
        let other = "https://example.org/other.json"
        let variables = [
            SourceVariable(key: "shared", value: "1", config: nil),
            SourceVariable(key: "own", value: "2", config: address),
            SourceVariable(key: "alsoOwn", value: "3", config: origin),
            SourceVariable(key: "own", value: "stale", config: origin),
            SourceVariable(key: "taken", value: "old", config: address),
            SourceVariable(key: "taken", value: "new", config: target),
            SourceVariable(key: "other", value: "4", config: other),
        ]
        let moved = SourceVariables.moving([address, origin], to: target, from: variables)
        #expect(moved.map { "\($0.key)=\($0.value)@\($0.config ?? "all")" } == [
            "shared=1@all", "own=2@\(target)", "alsoOwn=3@\(target)",
            "taken=new@\(target)", "other=4@\(other)",
        ])
        #expect(SourceVariables.moving([], to: target, from: variables) == variables)
        // Already at the target: nothing is rekeyed or dropped.
        #expect(SourceVariables.moving([target], to: target, from: variables) == variables)

        let cookies = [
            SourceCookie(domain: "example.com", name: "a", value: "1", config: nil),
            SourceCookie(domain: "example.com", name: "b", value: "2", config: origin),
            SourceCookie(domain: "example.com", name: "b", value: "stale", config: address),
            SourceCookie(domain: "example.com", name: "c", value: "old", config: address),
            SourceCookie(domain: "example.com", name: "c", value: "new", config: target),
            SourceCookie(domain: "example.org", name: "d", value: "3", config: other),
        ]
        let movedCookies = SourceCookies.moving([address, origin], to: target, from: cookies)
        #expect(movedCookies.map { "\($0.name)=\($0.value)@\($0.config ?? "all")" } == [
            "a=1@all", "b=2@\(target)", "c=new@\(target)", "d=3@\(other)",
        ])
        #expect(SourceCookies.moving([], to: target, from: cookies) == cookies)
    }

    /// An old config another subscription still answers from keeps its values; the moved one gets copies
    /// with their own identities.
    @Test func movingConfigsCanKeepOriginals() {
        let old = "https://example.com/sub.json"
        let target = "https://mirror.example.net/sub.json"
        let variables = [SourceVariable(key: "own", value: "2", config: old)]
        let copied = SourceVariables.moving([old], to: target, keepingOriginals: true, from: variables)
        #expect(copied.map(\.config) == [old, target])
        #expect(copied[0].id == variables[0].id && copied[1].id != variables[0].id)

        let cookies = [SourceCookie(domain: "example.com", name: "b", value: "2", config: old)]
        let copiedCookies = SourceCookies.moving([old], to: target, keepingOriginals: true, from: cookies)
        #expect(copiedCookies.map(\.config) == [old, target])
        #expect(copiedCookies[0].id == cookies[0].id && copiedCookies[1].id != cookies[0].id)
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
