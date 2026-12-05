import Foundation
import Testing
@testable import TVCore

private func source(_ key: String, hide: Bool = false) -> Site {
    var raw: [String: JSONValue] = ["key": .string(key), "searchable": .number(1)]
    if hide { raw["hide"] = .number(1) }
    return Site(key: key, name: key, type: 1, api: "https://api.example/" + key, raw: raw)
}

@Test func browsableSourcesSkipJsonHidesAndUserHides() {
    let sites = [source("a"), source("b", hide: true), source("c")]
    let listed = SourceLists.browsable(sites, jarURL: nil) { $0.key == "c" }
    #expect(listed.map(\.key) == ["a"])
}

@Test @MainActor func searchEligibilitySkipsUserHidesAndCacheDropsThem() {
    let sites = [source("a"), source("b"), source("c", hide: true)]
    let eligible = SearchModel.eligible(sites, jarURL: nil) { $0.key == "b" }
    #expect(eligible.map(\.key) == ["a", "c"])
    let results = sites.map { SearchSourceResult(site: $0, page: nil, error: nil) }
    #expect(SearchModel.visible(results) { $0.key == "b" }.map(\.site.key) == ["a", "c"])
}

private func entry(_ address: String, name: String, enabled: Bool) -> SubscriptionEntry {
    SubscriptionEntry(address: address, name: name, enabled: enabled)
}

private func document(_ origin: String, keys: [String]) throws -> Subscription {
    let sites = keys.map { #"{"key":"\#($0)","name":"\#($0)","type":1,"api":"https://api.example/\#($0)"}"# }.joined(separator: ",")
    return try Subscription.parse(Data(#"{"sites":[\#(sites)]}"#.utf8), origin: URL(string: origin)!)
}

@Test func groupsPutPinsAndBuiltInsAboveSubscriptions() throws {
    let first = try document("https://one.example/a.json", keys: ["show", "secret"])
    let second = try document("https://two.example/b.json", keys: ["other"])
    let entries = [
        entry("https://one.example/a.json", name: "One", enabled: true),
        entry("https://off.example/c.json", name: "Off", enabled: false),
        entry("https://two.example/b.json", name: "Two", enabled: true),
    ]
    let merged = try #require(Subscription.merge([first, second]))
    let secret = try #require(merged.sites.first { $0.key == "secret" })
    let documents = [
        "https://one.example/a.json": first,
        "https://two.example/b.json": second,
    ]
    let hidden = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: first.origin, mergedSites: merged.sites, pinOrder: [secret], userHidden: { $0.key == "other" }, includeHidden: false, jarURL: nil)
    // The hidden source leaves its subscription's group for the Hidden group at the end.
    #expect(hidden.map(\.id) == ["pinned", "https://one.example/a.json", "hidden"])
    #expect(hidden[0].sites.map(\.key) == ["secret"])
    #expect(hidden[1].sites.map(\.key) == ["show"])
    #expect(hidden[2].sites.map(\.key) == ["other"])
    let shown = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: first.origin, mergedSites: merged.sites, pinOrder: [secret], userHidden: { $0.key == "other" }, includeHidden: true, jarURL: nil)
    #expect(shown.map(\.id) == ["pinned", "https://one.example/a.json", "https://two.example/b.json"])
}

private func document(_ origin: String, sites: [(key: String, api: String)]) throws -> Subscription {
    let items = sites.map { #"{"key":"\#($0.key)","name":"\#($0.key)","type":1,"api":"\#($0.api)"}"# }.joined(separator: ",")
    return try Subscription.parse(Data(#"{"sites":[\#(items)]}"#.utf8), origin: URL(string: origin)!)
}

@Test func laterSubscriptionGroupHoldsItsMergedSites() throws {
    let first = try document("https://one.example/a.json", sites: [
        (key: "same", api: "https://api.example/same"),
        (key: "clash", api: "https://api.example/one"),
    ])
    let second = try document("https://two.example/b.json", sites: [
        (key: "copy", api: "https://api.example/same"),
        (key: "clash", api: "https://api.example/two"),
    ])
    let merged = try #require(Subscription.merge([first, second]))
    let entries = [
        entry("https://one.example/a.json", name: "One", enabled: true),
        entry("https://two.example/b.json", name: "Two", enabled: true),
    ]
    let documents = [
        "https://one.example/a.json": first,
        "https://two.example/b.json": second,
    ]
    let groups = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: first.origin, mergedSites: merged.sites, pinOrder: [], userHidden: { _ in false }, includeHidden: false, jarURL: nil)
    #expect(groups.map(\.id) == ["https://one.example/a.json", "https://two.example/b.json"])
    #expect(groups[0].sites.map(\.key).sorted() == ["clash", "same"])
    let later = groups[1]
    #expect(later.sites.count == 1)
    let renamed = try #require(later.sites.first)
    #expect(renamed.key == "clash@" + second.tag)
    #expect(renamed.sourceKey == "clash")
    #expect(!later.sites.contains { $0.key == "copy" })
    #expect(renamed.origin(or: first.origin) == second.origin)
}

@Test func telegramChannelsGetTheirOwnGroupBelowRecommended() {
    let channel = TelegramSource.subscription("RMDJ33", origin: URL(string: "https://t.me/RMDJ33")!).sites[0]
    var driveRaw: [String: JSONValue] = ["key": .string("drive"), "searchable": .number(1)]
    driveRaw["yingxia"] = .object(["builtin": .bool(true)])
    let drive = Site(key: "drive", name: "drive", type: 1, api: "https://api.example/drive", raw: driveRaw)
    let groups = SourceGroups.make(entries: [], documents: [:], builtIns: [channel, drive], builtInOrigin: URL(string: "https://t.me/RMDJ33")!,
                                   mergedSites: [channel, drive], pinOrder: [], userHidden: { _ in false }, includeHidden: false, jarURL: nil)
    // The channel leaves Recommended for a group of its own, below it.
    #expect(groups.map(\.id) == ["builtIn", "telegram"])
    #expect(groups[0].title == "Recommended")
    #expect(groups[0].sites.map(\.key) == ["drive"])
    #expect(groups[1].title == "Telegram")
    #expect(groups[1].sites.map(\.key) == ["builtin.telegram.rmdj33"])
    // The home row keeps that order: Recommended, then the Telegram group.
    let row = SourceGroups.homeRow(pinned: [], builtIn: [drive], groups: groups)
    #expect(row.map(\.key) == ["drive", "builtin.telegram.rmdj33"])
}

@Test func telegramSubscriptionGivesItsCardToTheTelegramGroup() {
    let origin = URL(string: "https://t.me/RMDJ33")!
    let telegram = TelegramSource.subscription("RMDJ33", origin: origin)
    let channel = telegram.sites[0]
    var driveRaw: [String: JSONValue] = ["key": .string("drive"), "searchable": .number(1)]
    driveRaw["yingxia"] = .object(["builtin": .bool(true)])
    let drive = Site(key: "drive", name: "drive", type: 1, api: "https://api.example/drive", raw: driveRaw)
    let mainOrigin = URL(string: "https://one.example/a.json")!
    let main = Subscription(origin: mainOrigin, importedAt: Date(), sites: [drive], lives: [], raw: [:])
    let mainEntry = entry(mainOrigin.absoluteString, name: "One", enabled: true)
    let channelEntry = entry(origin.absoluteString, name: "", enabled: true)
    let documents = [mainOrigin.absoluteString: main, origin.absoluteString: telegram]
    let groups = SourceGroups.make(entries: [mainEntry, channelEntry], documents: documents, builtIns: [drive, channel],
                                   builtInOrigin: mainOrigin, mergedSites: [drive, channel], pinOrder: [],
                                   userHidden: { _ in false }, includeHidden: false, jarURL: nil)
    // The channel has no group of its own: its source is already in Telegram, so its card must stand down instead
    // of falling back to Recommended, which would open the main subscription's sources under a "t.me" title.
    #expect(groups.map(\.id) == ["builtIn", "telegram"])
    #expect(!groups.contains { $0.id == channelEntry.address })
    #expect(SubscriptionFiling.away(entry: channelEntry, groups: groups, document: telegram, hasFolders: false))
    #expect(!SubscriptionFiling.away(entry: mainEntry, groups: groups, document: main, hasFolders: false))
    // Turned off, its source leaves the group and its card comes back so it can be turned on again.
    let off = entry(origin.absoluteString, name: "", enabled: false)
    #expect(!SubscriptionFiling.away(entry: off, groups: groups, document: telegram, hasFolders: false))
}

@Test func filingASubscriptionIntoAViewerGroupStillStandsItsCardDown() throws {
    let copy = try document("https://one.example/a.json", keys: ["show"])
    var site = try #require(copy.sites.first)
    site.provenance = SourceProvenance(origin: copy.origin, spider: nil)
    let group = SourceGroup(kind: .folder("mine"), title: "Mine", sites: [site])
    let subscription = entry(copy.origin.absoluteString, name: "One", enabled: true)
    #expect(SubscriptionFiling.away(entry: subscription, groups: [group], document: copy, hasFolders: true))
    #expect(!SubscriptionFiling.away(entry: subscription, groups: [group], document: copy, hasFolders: false))
}

@Test func homeRowKeepsPinsAndBuiltInsThenFollowsTheDirectory() {
    let pin = source("pin")
    let firstBuiltIn = source("built-a")
    let secondBuiltIn = source("built-b")
    let later = source("later")
    let earlier = source("earlier")
    let groups = [
        SourceGroup(kind: .pinned, title: "Pinned Group", sites: [pin]),
        SourceGroup(kind: .builtIn, title: "Recommended", sites: [secondBuiltIn, firstBuiltIn]),
        SourceGroup(kind: .subscription("two"), title: "Two", sites: [later, pin]),
        SourceGroup(kind: .subscription("one"), title: "One", sites: [earlier]),
        SourceGroup(kind: .hidden, title: "Hidden Sources", sites: [source("hidden-src")]),
    ]
    let row = SourceGroups.homeRow(pinned: [pin], builtIn: [firstBuiltIn, secondBuiltIn], groups: groups)
    #expect(row.map(\.key) == ["pin", "built-a", "built-b", "later", "earlier"])
}

// #4255: with Arrange Sources on, the viewer's order wins for the whole Watch Now row, pinned and built-in sources too;
// sources it hasn't seen yet follow in the row's own order.
@Test @MainActor func homeRowFollowsTheViewersOwnOrder() {
    let defaults = UserDefaults(suiteName: "homeRowOrder-\(UUID().uuidString)")!
    let origin = URL(string: "https://sub.example/config.json")!
    let pin = source("pin"), builtIn = source("built"), a = source("a"), b = source("b"), fresh = source("fresh")
    let groups = [
        SourceGroup(kind: .builtIn, title: "Recommended", sites: [builtIn]),
        SourceGroup(kind: .subscription("one"), title: "One", sites: [a, b, fresh]),
    ]
    let order = SourceOrder(defaults: defaults)
    order.save([b, a, builtIn, pin], origin: origin)
    let row = SourceGroups.homeRow(pinned: [pin], builtIn: [builtIn], groups: groups) { order.arrange($0, origin: origin) }
    #expect(row.map(\.key) == ["b", "a", "built", "pin", "fresh"])
    // Off, the row keeps pinned, then built-in, then the sources page.
    #expect(SourceGroups.homeRow(pinned: [pin], builtIn: [builtIn], groups: groups).map(\.key) == ["pin", "built", "a", "b", "fresh"])
}

@Test func droppingAGroupMovesItTowardTheTarget() {
    let displayed = ["jia", "yi", "bing"]
    #expect(SubscriptionOrder.moving("jia", onto: "bing", in: displayed) == ["yi", "bing", "jia"])
    #expect(SubscriptionOrder.moving("jia", onto: "yi", in: displayed) == ["yi", "jia", "bing"])
    #expect(SubscriptionOrder.moving("bing", onto: "jia", in: displayed) == ["bing", "jia", "yi"])
    #expect(SubscriptionOrder.moving("jia", onto: "jia", in: displayed) == displayed)
    #expect(SubscriptionOrder.moving("jia", onto: "missing", in: displayed) == displayed)
}

@Test func draggingAVisibleSubscriptionLeavesTheHiddenSlot() {
    let entries = [
        entry("jia", name: "Jia", enabled: true),
        entry("yi", name: "Yi", enabled: false),
        entry("bing", name: "Bing", enabled: true),
    ]
    let moved = SubscriptionOrder.applying(displayed: ["bing", "jia"], to: entries)
    #expect(moved.map(\.address) == ["bing", "yi", "jia"])
    #expect(moved.map(\.name) == ["Bing", "Yi", "Jia"])
}

/// TVBox's `style` (#3220): a rect wider than tall asks for landscape covers; no style, or a portrait one, keeps posters.
@Test func coverStyleAsksForLandscapeOnlyWhenWide() {
    func site(_ style: JSONValue?) -> Site {
        var raw: [String: JSONValue] = ["key": .string("a")]
        if let style { raw["style"] = style }
        return Site(key: "a", name: "a", type: 3, api: "csp_A", raw: raw)
    }
    #expect(site(nil).coverRatio == nil)
    #expect(!site(nil).landscapeCovers)
    #expect(site(.object(["type": .string("rect"), "ratio": .number(1.597)])).landscapeCovers)
    #expect(site(.object(["type": .string("rect"), "ratio": .string("1.78")])).coverRatio == 1.78)
    #expect(!site(.object(["type": .string("rect"), "ratio": .number(0.75)])).landscapeCovers)
    #expect(!site(.object(["type": .string("oval"), "ratio": .number(1.5)])).landscapeCovers)
    #expect(!site(.object(["type": .string("list")])).landscapeCovers)
}
