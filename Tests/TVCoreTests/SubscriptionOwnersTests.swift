import Foundation
import Testing
@testable import TVCore

private func entry(_ address: String, name: String = "", enabled: Bool = true) -> SubscriptionEntry {
    SubscriptionEntry(address: address, name: name, enabled: enabled)
}

/// Each subscription's sources answer at its own host, so two subscriptions' sources of the same name are two sources.
private func document(_ origin: String, keys: [String]) throws -> Subscription {
    let host = URL(string: origin)!.host()!
    let sites = keys.map { #"{"key":"\#($0)","name":"\#($0)","type":1,"api":"https://\#(host)/api/\#($0)"}"# }.joined(separator: ",")
    return try Subscription.parse(Data(#"{"sites":[\#(sites)]}"#.utf8), origin: URL(string: origin)!)
}

/// A subscription that lists one of Yingxia's own sources.
private func builtIns(_ origin: String, key: String) -> Subscription {
    let site = Site(key: key, name: key, type: 1, api: "https://api.example/" + key,
                    raw: ["key": .string(key), "yingxia": .object(["builtin": .bool(true)])])
    return Subscription(origin: URL(string: origin)!, importedAt: Date(), sites: [site], lives: [], raw: [:])
}

@Test func eachSourceNamesTheSubscriptionItCameFrom() throws {
    let one = try document("https://one.example/a.json", keys: ["movies", "shows"])
    let two = try document("https://two.example/b.json", keys: ["movies", "anime"])
    let merged = try #require(Subscription.merge([one, two]))
    let owners = SubscriptionOwners(
        entries: [entry("https://one.example/a.json", name: "Alice"), entry("https://two.example/b.json", name: "Bob")],
        documents: ["https://one.example/a.json": one, "https://two.example/b.json": two])
    // Two subscriptions' sources of the same name stay apart: the second's key is renamed in the merge (#7895).
    let titles = merged.sites.map { "\($0.name)=\(owners.title(for: $0) ?? "-")" }
    #expect(titles == ["movies=Alice", "shows=Alice", "movies=Bob", "anime=Bob"])
    #expect(owners.count == 2)
    #expect(owners.distinguishes)
    #expect(merged.sites.map { owners.shown(for: $0) } == ["Alice", "Alice", "Bob", "Bob"])
}

@Test func oneSubscriptionNamesNoneOnScreen() throws {
    let one = try document("https://one.example/a.json", keys: ["movies"])
    let merged = try #require(Subscription.merge([one]))
    let owners = SubscriptionOwners(entries: [entry("https://one.example/a.json", name: "Alice")],
                                    documents: ["https://one.example/a.json": one])
    // Every source is that subscription's, so nothing is gained by saying so on every chip.
    #expect(owners.title(for: merged.sites[0]) == "Alice")
    #expect(!owners.distinguishes)
    #expect(owners.shown(for: merged.sites[0]) == nil)
}

@Test func anUnnamedSubscriptionReadsAsTheSourcesPageShowsIt() throws {
    let address = "https://raw.githubusercontent.com/someone/tv/main/box.json"
    let one = try document(address, keys: ["a"])
    let two = try document("https://www.two.example/b.json", keys: ["b"])
    let merged = try #require(Subscription.merge([one, two]))
    let owners = SubscriptionOwners(entries: [entry(address, name: "  "), entry("https://www.two.example/b.json")],
                                    documents: [address: one, "https://www.two.example/b.json": two])
    #expect(owners.title(for: merged.sites[0]) == "someone/tv · box.json")
    #expect(owners.title(for: merged.sites[1]) == "two.example · b.json")
}

@Test func aRedirectedSubscriptionStillNamesItsSources() throws {
    // A refresh moved the address to a new origin (#8399): the copy kept under the old address has the new origin.
    let moved = try document("https://new.example/a.json", keys: ["movies"])
    let two = try document("https://two.example/b.json", keys: ["anime"])
    let merged = try #require(Subscription.merge([moved, two]))
    let owners = SubscriptionOwners(
        entries: [entry("https://old.example/a.json", name: "Alice"), entry("https://two.example/b.json", name: "Bob")],
        documents: ["https://old.example/a.json": moved, "https://two.example/b.json": two])
    #expect(owners.title(for: merged.sites[0]) == "Alice")
    // A source that only claims the old address belongs to no subscription now.
    var stray = merged.sites[0]
    stray.provenance = SourceProvenance(origin: URL(string: "https://old.example/a.json")!, spider: nil)
    #expect(owners.title(for: stray) == nil)
}

@Test func switchedOffMissingAndBuiltInSourcesNameNone() throws {
    let one = try document("https://one.example/a.json", keys: ["movies"])
    let off = try document("https://off.example/c.json", keys: ["old"])
    let yingxia = builtIns("https://yingxia.example/own.json", key: "recommended")
    let merged = try #require(Subscription.merge([one, off, yingxia]))
    let owners = SubscriptionOwners(
        entries: [entry("https://one.example/a.json", name: "Alice"), entry("https://off.example/c.json", name: "Off", enabled: false),
                  entry("https://gone.example/d.json", name: "Gone"), entry("https://yingxia.example/own.json", name: "Yingxia")],
        documents: ["https://one.example/a.json": one, "https://off.example/c.json": off, "https://yingxia.example/own.json": yingxia])
    let sites = Dictionary(merged.sites.map { ($0.key, $0) }) { first, _ in first }
    #expect(owners.title(for: try #require(sites["movies"])) == "Alice")
    // Switched off: its sources aren't searched, and its name isn't offered for anything still on screen.
    #expect(owners.title(for: try #require(sites["old"])) == nil)
    // Yingxia's own sources come with the app, whichever subscription lists them.
    let recommended = try #require(sites["recommended"])
    #expect(recommended.isBuiltIn)
    #expect(owners.title(for: recommended) == nil)
    // A subscription with no copy (never loaded) and one with only built-in sources don't count: one is left.
    #expect(owners.count == 1)
    #expect(!owners.distinguishes)
    // A source merged from nothing (no provenance) names none.
    #expect(owners.title(for: Site(key: "x", name: "x", type: 1, api: "https://api.example/x", raw: [:])) == nil)
}

@Test func twoAddressesForOneOriginAreTheFirstOnes() throws {
    let copy = try document("https://one.example/a.json", keys: ["movies"])
    let merged = try #require(Subscription.merge([copy]))
    let owners = SubscriptionOwners(
        entries: [entry("https://one.example/a.json", name: "First"), entry("https://mirror.example/a.json", name: "Second")],
        documents: ["https://one.example/a.json": copy, "https://mirror.example/a.json": copy])
    #expect(owners.title(for: merged.sites[0]) == "First")
    #expect(owners.count == 1)
}

@Test func aTelegramChannelNamesTheSubscriptionItWasAddedAs() throws {
    let origin = URL(string: "https://t.me/RMDJ33")!
    let telegram = TelegramSource.subscription("RMDJ33", origin: origin)
    let channel = telegram.sites[0]
    let one = try document("https://one.example/a.json", keys: ["movies"])
    let entries = [entry(origin.absoluteString), entry("https://one.example/a.json", name: "Alice")]
    let documents = [origin.absoluteString: telegram, "https://one.example/a.json": one]
    let owners = SubscriptionOwners(entries: entries, documents: documents)
    // It reads as built in, yet it was added as a subscription of its own (#6652), named as on the Sources page.
    #expect(channel.isBuiltIn)
    #expect(owners.title(for: channel) == "@RMDJ33")
    #expect(owners.count == 2)
    // Turned off, it names none.
    var off = entries
    off[0].enabled = false
    #expect(SubscriptionOwners(entries: off, documents: documents).title(for: channel) == nil)
}

@Test func aLongOrMultilineNameIsCutToOneShortLine() throws {
    let one = try document("https://one.example/a.json", keys: ["movies"])
    let two = try document("https://two.example/b.json", keys: ["anime"])
    let merged = try #require(Subscription.merge([one, two]))
    let long = String(repeating: "长", count: 200)
    let owners = SubscriptionOwners(
        entries: [entry("https://one.example/a.json", name: long), entry("https://two.example/b.json", name: " Bob's\nfeed ")],
        documents: ["https://one.example/a.json": one, "https://two.example/b.json": two])
    let cut = try #require(owners.title(for: merged.sites[0]))
    #expect(cut.count == SubscriptionOwners.maxLength)
    #expect(cut.hasSuffix("…"))
    #expect(owners.title(for: merged.sites[1]) == "Bob's feed")
    #expect(SubscriptionOwners.label(String(repeating: "a", count: SubscriptionOwners.maxLength)).count == SubscriptionOwners.maxLength)
}

@Test func noSubscriptionsNameNothing() {
    let owners = SubscriptionOwners()
    #expect(owners.count == 0)
    #expect(!owners.distinguishes)
    #expect(SubscriptionOwners(entries: [], documents: [:]) == owners)
}
