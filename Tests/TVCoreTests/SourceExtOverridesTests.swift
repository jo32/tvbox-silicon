import Foundation
import Testing
@testable import TVCore

private func extSite(_ key: String, ext: JSONValue? = nil) -> Site {
    var raw: [String: JSONValue] = ["api": .string("./s.js")]
    if let ext { raw["ext"] = ext }
    return Site(key: key, name: key, type: 3, api: "csp_\(key)", raw: raw)
}

private func extOrigin(_ string: String) -> URL { URL(string: string)! }

@MainActor
private func memoryOverrides(_ store: MemorySecretStore = MemorySecretStore()) -> SourceExtOverrides {
    SourceExtOverrides(vault: SecretVault(store: store, account: "source-ext-test", legacyFile: nil))
}

@MainActor
@Test func savedExtReplacesOnlyTheChosenSourceAndResets() throws {
    let origin = extOrigin("https://a.example/sub.json")
    let otherOrigin = extOrigin("https://b.example/sub.json")
    let overrides = memoryOverrides()
    let site = extSite("avdb", ext: .object(["account": .string("old")]))
    let other = extSite("other", ext: .object(["x": .number(1)]))

    #expect(overrides.isEmpty)
    #expect(overrides.ext(for: site, origin: origin) == nil)
    // No override: the subscription's ext is kept as it is.
    #expect(overrides.applied(to: site, origin: origin).raw["ext"] == site.raw["ext"])

    let custom = JSONValue.object(["account": .string("me"), "password": .string("secret")])
    try overrides.set(custom, for: site, origin: origin)
    #expect(overrides.revision == 1)
    #expect(overrides.ext(for: site, origin: origin) == custom)
    let replaced = overrides.applied(to: site, origin: origin)
    #expect(replaced.raw["ext"] == custom)
    #expect(replaced.key == site.key && replaced.api == site.api && replaced.name == site.name)
    // Other sources and the same key on another subscription are untouched.
    #expect(overrides.applied(to: other, origin: origin).raw["ext"] == other.raw["ext"])
    #expect(overrides.ext(for: site, origin: otherOrigin) == nil)
    // The subscription's other fields and pass-through sites stay.
    let subscription = Subscription(origin: origin, importedAt: Date(), sites: [site, other], lives: [],
                                    raw: ["spider": .string("s.jar")])
    let withOverrides = subscription.withExtOverrides(overrides)
    #expect(withOverrides.sites.first?.raw["ext"] == custom)
    #expect(withOverrides.sites.last?.raw["ext"] == other.raw["ext"])
    #expect(withOverrides.raw == subscription.raw && withOverrides.lives == subscription.lives)
    // Removing restores the subscription's own ext.
    overrides.remove(for: site, origin: origin)
    #expect(overrides.ext(for: site, origin: origin) == nil)
    #expect(overrides.applied(to: site, origin: origin).raw["ext"] == site.raw["ext"])
    #expect(overrides.revision == 2)
}

@MainActor
@Test func extOverrideResolvesRelativePathsLikeTheSubscriptionDoes() throws {
    let origin = extOrigin("https://cdn.example/list/sub.json")
    let overrides = memoryOverrides()
    let site = extSite("s")
    try overrides.set(.string("./config.json"), for: site, origin: origin)
    let replaced = overrides.applied(to: site, origin: origin)
    let value = try #require(try replaced.pluginExtension(origin: origin))
    #expect(value == .string("https://cdn.example/list/config.json"))
}

@MainActor
@Test func extOverridesMoveWithASubscriptionAddressAndPersistInTheVault() throws {
    let old = extOrigin("https://old.example/sub.json")
    let new = extOrigin("https://new.example/sub.json")
    let store = MemorySecretStore()
    let overrides = memoryOverrides(store)
    let site = extSite("avdb")
    try overrides.set(.object(["token": .string("abc")]), for: site, origin: old)
    overrides.moveOrigin(from: old, to: new)
    #expect(overrides.ext(for: site, origin: old) == nil)
    #expect(overrides.ext(for: site, origin: new) == .object(["token": .string("abc")]))
    // A fresh reader loads what the vault kept (a Keychain document, not user defaults).
    let reloaded = memoryOverrides(store)
    #expect(reloaded.ext(for: site, origin: new) == .object(["token": .string("abc")]))
    reloaded.remove(for: site, origin: new)
    let empty = memoryOverrides(store)
    #expect(empty.isEmpty)
    #expect(empty.ext(for: site, origin: new) == nil)
}

@MainActor
@Test func extTextParsesAndFormatsAsJSON() throws {
    let object = try SourceExtOverrides.parse("{\"account\":\"me\",\"n\":2}")
    #expect(object == .object(["account": .string("me"), "n": .number(2)]))
    let formatted = SourceExtOverrides.formatted(object)
    #expect(try SourceExtOverrides.parse(formatted) == object)
    #expect(formatted.contains("\"account\""))
    #expect(try SourceExtOverrides.parse("\"https://example.com/x\"") == .string("https://example.com/x"))
    #expect(try SourceExtOverrides.parse("42") == .number(42))
    // Empty or malformed text is refused instead of clearing the ext.
    #expect(throws: SourceExtError.self) { try SourceExtOverrides.parse("") }
    #expect(throws: SourceExtError.self) { try SourceExtOverrides.parse("   ") }
    #expect(throws: SourceExtError.self) { try SourceExtOverrides.parse("not json") }
    #expect(throws: SourceExtError.self) { try SourceExtOverrides.parse("{") }
    // Removing the ext from a site drops the field and keeps the other raw fields.
    let stripped = extSite("s", ext: .string("./x.json")).replacingExtension(with: nil)
    #expect(stripped.raw["ext"] == nil)
    #expect(stripped.raw["api"] == .string("./s.js"))
}
