import Foundation
import Testing
@testable import TVCore

/// A source's own drive order (#7563) has to reach the other devices and stay with its source.
@MainActor @Suite struct SourceLineRulesTests {
    private let origin = URL(string: "https://a.example/tv.json")!

    @Test func aRuleIsKeptPerSourceSharedInABundleAndFollowsItsAddress() throws {
        let defaults = try #require(UserDefaults(suiteName: "lines-\(UUID())"))
        let one = Site(key: "one", name: "One", type: 3, api: "bundle.js", raw: ["catPawOpen": .bool(true)])
        let two = Site(key: "two", name: "Two", type: 3, api: "bundle.js", raw: ["catPawOpen": .bool(true)])
        let other = Site(key: "csp_A", name: "A", type: 3, api: "csp_A", raw: [:])
        let rules = SourceLineRules(defaults: defaults)
        rules.set(SourceLineRule(order: [.baidu, .tianyi], hideFast: true), for: one, origin: origin)
        #expect(rules.rule(for: two, origin: origin)?.order == [.baidu, .tianyi])
        #expect(rules.rule(for: other, origin: origin) == nil)

        // Another device gets it, and an address change keeps it.
        let tv = SourceLineRules(defaults: try #require(UserDefaults(suiteName: "lines-\(UUID())")))
        tv.adopt(rules.syncValues.map { CloudSyncItem(id: $0.key, value: $0.value, stamp: .now) })
        #expect(tv.rule(for: one, origin: origin)?.hideFast == true)
        let moved = URL(string: "https://b.example/tv.json")!
        rules.moveOrigin(from: origin, to: moved)
        #expect(SourceLineRules(defaults: defaults).rule(for: one, origin: moved)?.order == [.baidu, .tianyi])
    }

    @Test func aDriveFromANewerVersionDoesNotLoseTheRule() throws {
        let rule = try JSONDecoder().decode(SourceLineRule.self, from: Data(#"{"order":"baidu,later,uc","hideFast":true}"#.utf8))
        #expect(rule == SourceLineRule(order: [.baidu, .uc], hideFast: true))
    }

    @Test func aRuleWithoutAnOrderDoesNotDropTheWholeLibrary() throws {
        let saved = Data(#"{"a":{"hideFast":true},"b":{"order":"quark,uc","hideFast":false}}"#.utf8)
        let rules = try JSONDecoder().decode([String: SourceLineRule].self, from: saved)
        #expect(rules.count == 2)
        #expect(rules["a"] == SourceLineRule(order: [], hideFast: true))
        #expect(rules["b"] == SourceLineRule(order: [.quark, .uc], hideFast: false))
        let nulled = Data(#"{"a":{"order":null,"hideFast":true}}"#.utf8)
        #expect(try JSONDecoder().decode([String: SourceLineRule].self, from: nulled) == ["a": SourceLineRule(order: [], hideFast: true)])
    }

    @Test func aNumberIsNotADrive() {
        #expect(PreferredCloudLine.provider(of: "123\u{539F}\u{753B}") == .pan123)
        #expect(PreferredCloudLine.provider(of: "\u{5929}\u{7FFC}4K") == .tianyi)
        #expect(PreferredCloudLine.provider(of: "\u{7EBF}\u{8DEF}123") == nil)
        #expect(PreferredCloudLine.provider(of: "\u{79FB}\u{52A8}\u{7AEF}") == nil)
    }
}
