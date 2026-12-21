import Foundation
import Testing
@testable import TVCore

private func extSite(_ key: String, api: String? = nil, ext: JSONValue? = nil) -> Site {
    var raw: [String: JSONValue] = ["key": .string(key), "api": .string(api ?? "./\(key).js")]
    if let ext { raw["ext"] = ext }
    return Site(key: key, name: key, type: 3, api: api ?? "./\(key).js", raw: raw)
}

private func extOrigin(_ string: String) -> URL { URL(string: string)! }

private func extSubscription(_ origin: String, _ sites: [Site]) -> Subscription {
    Subscription(origin: extOrigin(origin), importedAt: Date(timeIntervalSince1970: 0), sites: sites, lives: [], raw: [:])
}

@MainActor
private func memoryOverrides(_ store: MemorySecretStore = MemorySecretStore(), profile: String = Profile.mainID) -> SourceExtOverrides {
    SourceExtOverrides(profile: profile, vault: SecretVault(store: store, account: "source-ext-test", legacyFile: nil))
}

private let secret = JSONValue.object(["account": .string("me"), "password": .string("secret")])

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

    try overrides.set(secret, for: site, origin: origin)
    #expect(overrides.revision == 1)
    #expect(overrides.ext(for: site, origin: origin) == secret)
    let replaced = overrides.applied(to: site, origin: origin)
    #expect(replaced.raw["ext"] == secret)
    #expect(replaced.key == site.key && replaced.api == site.api && replaced.name == site.name)
    // Other sources and the same key on another subscription are untouched.
    #expect(overrides.applied(to: other, origin: origin).raw["ext"] == other.raw["ext"])
    #expect(overrides.ext(for: site, origin: otherOrigin) == nil)
    // The subscription's other fields and pass-through sites stay.
    let subscription = Subscription(origin: origin, importedAt: Date(), sites: [site, other], lives: [],
                                    raw: ["spider": .string("s.jar")])
    let withOverrides = subscription.withExtOverrides(overrides)
    #expect(withOverrides.sites.first?.raw["ext"] == secret)
    #expect(withOverrides.sites.last?.raw["ext"] == other.raw["ext"])
    #expect(withOverrides.raw == subscription.raw && withOverrides.lives == subscription.lives)
    // Removing restores the subscription's own ext.
    overrides.remove(for: site, origin: origin)
    #expect(overrides.ext(for: site, origin: origin) == nil)
    #expect(overrides.applied(to: site, origin: origin).raw["ext"] == site.raw["ext"])
    #expect(overrides.revision == 2)
}

/// jo32's case on #8412: a secret saved for a second subscription's source must not reach the source of the same key
/// in the subscription that replaces it, though both are merged under the first subscription's address.
@MainActor
@Test func replacingASecondarySubscriptionWithTheSameKeyDoesNotGetTheSecret() throws {
    let primary = extSubscription("https://a.example/sub.json", [extSite("home")])
    let secondary = extSubscription("https://b.example/sub.json", [extSite("avdb", api: "./avdb-b.js")])
    let replacement = extSubscription("https://c.example/sub.json", [extSite("avdb", api: "./avdb-c.js", ext: .string("own"))])
    let overrides = memoryOverrides()

    let merged = try #require(Subscription.merge([primary, secondary]))
    let saved = try #require(merged.sites.first { $0.key == "avdb" })
    try overrides.set(secret, for: saved, origin: merged.origin)
    #expect(merged.withExtOverrides(overrides).sites.first { $0.key == "avdb" }?.raw["ext"] == secret)

    // The merged list keeps the first subscription's address, and the new source shows under the same key.
    let next = try #require(Subscription.merge([primary, replacement]))
    #expect(next.origin == merged.origin)
    let newSite = try #require(next.sites.first { $0.key == "avdb" })
    #expect(overrides.ext(for: newSite, origin: next.origin) == nil)
    #expect(next.withExtOverrides(overrides).sites.first { $0.key == "avdb" }?.raw["ext"] == .string("own"))
    // Nor does the first subscription's own source of that key, should it gain one.
    let primaryWithKey = extSubscription("https://a.example/sub.json", [extSite("avdb", api: "./avdb-a.js")])
    #expect(overrides.ext(for: primaryWithKey.sites[0], origin: primaryWithKey.origin) == nil)
}

@MainActor
@Test func changingASubscriptionAddressDoesNotCarryTheSecretOver() throws {
    let old = extSubscription("https://b.example/sub.json", [extSite("avdb")])
    let new = extSubscription("https://c.example/sub.json", [extSite("avdb")])
    let store = MemorySecretStore()
    let overrides = memoryOverrides(store)
    try overrides.set(secret, for: old.sites[0], origin: old.origin)
    // What the store does when an address is changed or a subscription removed: the old address's values go.
    overrides.forget(origins: [old.origin.absoluteString])
    #expect(overrides.ext(for: new.sites[0], origin: new.origin) == nil)
    #expect(overrides.ext(for: old.sites[0], origin: old.origin) == nil)
    #expect(memoryOverrides(store).isEmpty)
}

/// A merge renames a clashing key by the order of the list; the saved value follows the subscription and the key it
/// gave the source, not the name it is shown under.
@MainActor
@Test func extOverrideFollowsTheOriginalKeyWhateverTheMergeRenamedIt() throws {
    let first = extSubscription("https://a.example/sub.json", [extSite("avdb", api: "./a.js")])
    let second = extSubscription("https://b.example/sub.json", [extSite("avdb", api: "./b.js")])
    let overrides = memoryOverrides()

    let merged = try #require(Subscription.merge([first, second]))
    let renamed = try #require(merged.sites.first { $0.origin(or: merged.origin) == second.origin })
    #expect(renamed.key != "avdb" && renamed.sourceKey == "avdb")
    try overrides.set(secret, for: renamed, origin: merged.origin)

    let applied = merged.withExtOverrides(overrides).sites
    #expect(applied.first { $0.origin(or: merged.origin) == second.origin }?.raw["ext"] == secret)
    #expect(applied.first { $0.origin(or: merged.origin) == first.origin }?.raw["ext"] == nil)

    // In the other order the second subscription's source is the one shown as "avdb": it still gets its own value.
    let swapped = try #require(Subscription.merge([second, first]))
    let reordered = swapped.withExtOverrides(overrides).sites
    #expect(reordered.first { $0.key == "avdb" }?.raw["ext"] == secret)
    #expect(reordered.first { $0.key != "avdb" }?.raw["ext"] == nil)
}

@MainActor
@Test func anotherProfileNeitherReadsNorLosesTheSecret() throws {
    let subscription = extSubscription("https://a.example/sub.json", [extSite("avdb")])
    let site = subscription.sites[0]
    let store = MemorySecretStore()
    let main = memoryOverrides(store, profile: Profile.mainID)
    try main.set(secret, for: site, origin: subscription.origin)

    let other = memoryOverrides(store, profile: "kid")
    #expect(other.isEmpty)
    #expect(other.ext(for: site, origin: subscription.origin) == nil)
    #expect(subscription.withExtOverrides(other).sites[0].raw["ext"] == nil)
    // Its own value for the same source, then forgetting that subscription, leave the main profile's in place.
    try other.set(.string("kid's"), for: site, origin: subscription.origin)
    other.forget(origins: [subscription.origin.absoluteString])
    #expect(other.isEmpty)
    #expect(memoryOverrides(store, profile: Profile.mainID).ext(for: site, origin: subscription.origin) == secret)

    // A deleted profile's values go; the remaining profiles' stay.
    try other.set(.string("kid's"), for: site, origin: subscription.origin)
    // The store does this once a profile is deleted, from the profile it opens next.
    memoryOverrides(store, profile: Profile.mainID).keep(profiles: [Profile.mainID])
    #expect(memoryOverrides(store, profile: "kid").isEmpty)
    #expect(memoryOverrides(store, profile: Profile.mainID).ext(for: site, origin: subscription.origin) == secret)
}

@MainActor
@Test func overridesSavedWithoutAScopeAreDroppedNotGuessed() throws {
    let store = MemorySecretStore()
    let origin = extOrigin("https://a.example/sub.json")
    // The layout of the first #8412 build: the merged list's address and the shown key, no profile.
    let legacy = try JSONEncoder().encode(["https://a.example/sub.json\u{1F}avdb": secret])
    try store.set(legacy, "source-ext-test")
    let overrides = memoryOverrides(store)
    #expect(overrides.isEmpty)
    #expect(overrides.ext(for: extSite("avdb"), origin: origin) == nil)
    #expect(try store.data("source-ext-test") == nil)
}

@MainActor
@Test func aKeychainThatCantBeReadIsNotOverwritten() throws {
    let store = MemorySecretStore()
    let subscription = extSubscription("https://a.example/sub.json", [extSite("avdb"), extSite("other")])
    let overrides = memoryOverrides(store)
    try overrides.set(secret, for: subscription.sites[0], origin: subscription.origin)
    let reader = memoryOverrides(store)
    store.failure = -25308 // errSecInteractionNotAllowed: a locked device.
    #expect(throws: (any Error).self) { try reader.set(.string("x"), for: subscription.sites[1], origin: subscription.origin) }
    store.failure = nil
    #expect(memoryOverrides(store).ext(for: subscription.sites[0], origin: subscription.origin) == secret)
}

@MainActor
@Test func extOverrideResolvesRelativePathsAgainstItsOwnSubscription() throws {
    let primary = extSubscription("https://a.example/sub.json", [extSite("home")])
    let secondary = extSubscription("https://cdn.example/list/sub.json", [extSite("s")])
    let merged = try #require(Subscription.merge([primary, secondary]))
    let overrides = memoryOverrides()
    let site = try #require(merged.sites.first { $0.key == "s" })
    try overrides.set(.string("./config.json"), for: site, origin: merged.origin)
    let replaced = overrides.applied(to: site, origin: merged.origin)
    let value = try #require(try replaced.pluginExtension(origin: replaced.origin(or: merged.origin)))
    #expect(value == .string("https://cdn.example/list/config.json"))
}

@MainActor
@Test func extOverridesPersistInTheVault() throws {
    let origin = extOrigin("https://a.example/sub.json")
    let store = MemorySecretStore()
    let site = extSite("avdb")
    try memoryOverrides(store).set(.object(["token": .string("abc")]), for: site, origin: origin)
    // A fresh reader loads what the vault kept (a Keychain document, not user defaults).
    let reloaded = memoryOverrides(store)
    #expect(reloaded.ext(for: site, origin: origin) == .object(["token": .string("abc")]))
    reloaded.remove(for: site, origin: origin)
    let empty = memoryOverrides(store)
    #expect(empty.isEmpty)
    #expect(try store.data("source-ext-test") == nil)
}

@Test func extKeysKeepEveryPartApart() {
    // A delimiter inside one part can't make two different sources share a key.
    let one = SourceExtOverrides.key(profile: "p", origin: extOrigin("https://a.example/x"), sourceKey: "k\u{1F}y")
    let two = SourceExtOverrides.key(profile: "p", origin: extOrigin("https://a.example/x\u{1F}k"), sourceKey: "y")
    #expect(one != two)
    #expect(SourceExtOverrides.key(profile: "main", origin: extOrigin("https://a.example/x"), sourceKey: "k")
        != SourceExtOverrides.key(profile: "kid", origin: extOrigin("https://a.example/x"), sourceKey: "k"))
    #expect(SourceExtOverrides.parts(of: one)?.sourceKey == "k\u{1F}y")
    #expect(SourceExtOverrides.parts(of: "https://a.example/x\u{1F}k")?.origin == nil)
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
