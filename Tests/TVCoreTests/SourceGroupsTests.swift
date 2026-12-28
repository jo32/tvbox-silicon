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
    // A pinned source stays in its subscription's group as well (#10613).
    #expect(hidden[1].sites.map(\.key) == ["show", "secret"])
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

@Test func telegramChannelCardOpensItsChannelNotRecommended() throws {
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
    let make = { (pins: [Site], hidden: (Site) -> Bool) in
        SourceGroups.make(entries: [mainEntry, channelEntry], documents: documents, builtIns: [drive, channel],
                          builtInOrigin: mainOrigin, mergedSites: [drive, channel], pinOrder: pins,
                          userHidden: hidden, includeHidden: false, jarURL: nil)
    }
    let groups = make([], { _ in false })
    #expect(groups.map(\.id) == ["builtIn", "telegram"])
    // Its card stays, named for the channel rather than "t.me", and opens the group its channel is in, never the
    // Recommended sources another subscription brings.
    #expect(channelEntry.title == "@RMDJ33")
    #expect(!SubscriptionFiling.bringsBuiltIns(channelEntry, document: telegram))
    #expect(SubscriptionFiling.bringsBuiltIns(mainEntry, document: main))
    let card = try #require(SubscriptionFiling.card(for: channelEntry, document: telegram, groups: groups))
    #expect(card.opens.id == "telegram")
    #expect(card.sites.map(\.key) == [channel.key])
    #expect(SubscriptionFiling.card(for: mainEntry, document: main, groups: groups)?.opens.id == "builtIn")
    // Pinned or hidden, the channel is found where it went.
    #expect(SubscriptionFiling.card(for: channelEntry, document: telegram, groups: make([channel], { _ in false }))?.opens.id == "pinned")
    #expect(SubscriptionFiling.card(for: channelEntry, document: telegram, groups: make([], { $0.key == channel.key }))?.opens.id == "hidden")
    // Turned off, it opens its settings, as any subscription that's off does.
    #expect(SubscriptionFiling.card(for: entry(origin.absoluteString, name: "", enabled: false), document: telegram, groups: groups) == nil)
    // A channel's card never gives way to the viewer's groups, so it can always be turned off or removed.
    #expect(!SubscriptionFiling.away(entry: channelEntry, groups: groups, document: telegram, folders: [SourceFolder(name: "Mine")], folderKey: { $0.key }))
    // The name the viewer gave it, or a channel read through a mirror, still reads well.
    #expect(entry(origin.absoluteString, name: "Dramas", enabled: true).title == "Dramas")
    #expect(entry("https://t.me/s/RMDJ33", name: "", enabled: true).title == "@RMDJ33")
}

@Test func telegramChannelSourceNamesTheSubscriptionItWasAddedAs() {
    let origin = URL(string: "https://t.me/RMDJ33")!
    let telegram = TelegramSource.subscription("RMDJ33", origin: origin)
    let channel = telegram.sites[0]
    let channelEntry = entry(origin.absoluteString, name: "", enabled: true)
    let documents = [origin.absoluteString: telegram]
    // The channel's source reads as built in, yet its subscription is the one to open and remove it from (#6652).
    #expect(channel.isBuiltIn)
    #expect(SubscriptionFiling.entry(for: channel, entries: [channelEntry], documents: documents)?.address == origin.absoluteString)
    // Turned off, or never added, it names none; a source that is no channel names none either.
    #expect(SubscriptionFiling.entry(for: channel, entries: [entry(origin.absoluteString, name: "", enabled: false)], documents: documents) == nil)
    #expect(SubscriptionFiling.entry(for: channel, entries: [], documents: documents) == nil)
    #expect(SubscriptionFiling.entry(for: source("show"), entries: [channelEntry], documents: documents) == nil)
}

@Test func filingASubscriptionIntoAViewerGroupStillStandsItsCardDown() throws {
    let copy = try document("https://one.example/a.json", keys: ["show"])
    var site = try #require(copy.sites.first)
    site.provenance = SourceProvenance(origin: copy.origin, spider: nil)
    let group = SourceGroup(kind: .folder("mine"), title: "Mine", sites: [site])
    let subscription = entry(copy.origin.absoluteString, name: "One", enabled: true)
    let folder = SourceFolder(id: "mine", name: "Mine", keys: [SourceFolders.key(site, origin: copy.origin)])
    let folderKey = { (site: Site) in SourceFolders.key(site, origin: copy.origin) }
    #expect(SubscriptionFiling.away(entry: subscription, groups: [group], document: copy, folders: [folder], folderKey: folderKey))
    #expect(!SubscriptionFiling.away(entry: subscription, groups: [group], document: copy, folders: [], folderKey: folderKey))
    // Hiding the filed source empties its group, so it waits in Hidden; the card stays down (#6502). A hidden
    // source that was never filed keeps its subscription's card, where it can be managed.
    let hidden = SourceGroup(kind: .hidden, title: "Hidden Sources", sites: [site])
    #expect(SubscriptionFiling.away(entry: subscription, groups: [hidden], document: copy, folders: [folder], folderKey: folderKey))
    #expect(!SubscriptionFiling.away(entry: subscription, groups: [hidden], document: copy, folders: [SourceFolder(name: "Mine")], folderKey: folderKey))
    // All at once, the same answers.
    let documents = [subscription.address: copy]
    let address: Set<String> = [subscription.address]
    #expect(SubscriptionFiling.awayAddresses(entries: [subscription], groups: [group], documents: documents, folders: [folder], folderKey: folderKey) == address)
    #expect(SubscriptionFiling.awayAddresses(entries: [subscription], groups: [group], documents: documents, folders: [], folderKey: folderKey).isEmpty)
    #expect(SubscriptionFiling.awayAddresses(entries: [subscription], groups: [hidden], documents: documents, folders: [folder], folderKey: folderKey) == address)
    #expect(SubscriptionFiling.awayAddresses(entries: [subscription], groups: [hidden], documents: documents, folders: [SourceFolder(name: "Mine")], folderKey: folderKey).isEmpty)
    // Only some of its sources filed, the rest hidden: hiding the last unfiled source empties its own group, but
    // the card stays, or the subscription could not be edited short of unhiding everything (#8104).
    let partly = try document("https://one.example/a.json", keys: ["show", "other"])
    var other = try #require(partly.sites.first { $0.key == "other" })
    other.provenance = SourceProvenance(origin: partly.origin, spider: nil)
    let partlyHidden = SourceGroup(kind: .hidden, title: "Hidden Sources", sites: [other])
    #expect(!SubscriptionFiling.away(entry: subscription, groups: [group, partlyHidden], document: partly, folders: [folder], folderKey: folderKey))
    #expect(SubscriptionFiling.awayAddresses(entries: [subscription], groups: [group, partlyHidden],
                                             documents: [subscription.address: partly], folders: [folder], folderKey: folderKey).isEmpty)
    // Off, or with a source of its own that was never filed, it stays.
    #expect(SubscriptionFiling.awayAddresses(entries: [entry(copy.origin.absoluteString, name: "One", enabled: false)], groups: [group], documents: documents, folders: [folder], folderKey: folderKey).isEmpty)
    let own = SourceGroup(kind: .subscription(subscription.address), title: "One", sites: [site, other])
    #expect(SubscriptionFiling.awayAddresses(entries: [subscription], groups: [group, own], documents: [subscription.address: partly], folders: [folder], folderKey: folderKey).isEmpty)
}

/// Hide Grouped Subscriptions with the page's own groups, where a filed source stays in its subscription's too (#9935).
@Test func aSubscriptionFiledWholeStandsDownInThePagesGroups() throws {
    let first = try document("https://one.example/a.json", keys: ["show", "other"])
    let second = try document("https://two.example/b.json", keys: ["more"])
    let one = entry(first.origin.absoluteString, name: "One", enabled: true), two = entry(second.origin.absoluteString, name: "Two", enabled: true)
    let documents = [one.address: first, two.address: second]
    let merged = try #require(Subscription.merge([first, second]))
    let folderKey = { (site: Site) in SourceFolders.key(site, origin: merged.origin) }
    func away(filing keys: Set<String>, pinned: Set<String> = [], hidden: Set<String> = []) -> Set<String> {
        let folder = SourceFolder(id: "mine", name: "Mine", keys: merged.sites.filter { keys.contains($0.key) }.map(folderKey))
        let groups = SourceGroups.make(entries: [one, two], documents: documents, builtIns: [], builtInOrigin: merged.origin, mergedSites: merged.sites,
                                       pinOrder: merged.sites.filter { pinned.contains($0.key) }, userHidden: { hidden.contains($0.key) },
                                       includeHidden: false, jarURL: nil, folders: [folder], folderKey: folderKey)
        return SubscriptionFiling.awayAddresses(entries: [one, two], groups: groups, documents: documents, folders: [folder], folderKey: folderKey)
    }
    #expect(away(filing: []).isEmpty)
    #expect(away(filing: ["show"]).isEmpty)
    #expect(away(filing: ["show", "other"]) == [one.address])
    #expect(away(filing: ["show", "other", "more"]) == [one.address, two.address])
    // Filed and hidden or pinned still counts as filed; hidden or pinned alone keeps the card.
    #expect(away(filing: ["show", "other"], pinned: ["show"], hidden: ["other"]) == [one.address])
    #expect(away(filing: ["show"], pinned: ["other"]).isEmpty)
    #expect(away(filing: ["show"], hidden: ["other"]).isEmpty)
}

@Test func driveSourcesGetTheirOwnGroupAfterRecommendedAndKeepTheirOtherGroups() throws {
    let emby = AListServer(id: "e", name: "Home", address: "http://emby.test/emby", username: "me", password: "pw", kind: .emby)
    let server = CloudFilesSource.site(.alist(emby))
    let quark = CloudFilesSource.site(.quark)
    let drive = Site(key: "drive", name: "drive", type: 1, api: "https://api.example/drive", raw: [
        "key": .string("drive"), "searchable": .number(1), "yingxia": .object(["builtin": .bool(true)]),
    ])
    let channel = TelegramSource.subscription("RMDJ33", origin: URL(string: "https://t.me/RMDJ33")!).sites[0]
    let origin = URL(string: "https://one.example/a.json")!
    let make = { (builtIns: [Site], pins: [Site], hidden: (Site) -> Bool, folders: [SourceFolder]) in
        SourceGroups.make(entries: [], documents: [:], builtIns: builtIns, builtInOrigin: origin,
                          mergedSites: builtIns, pinOrder: pins, userHidden: hidden,
                          includeHidden: false, jarURL: nil, folders: folders, folderKey: { $0.key })
    }
    let all = [server, drive, channel, quark]
    let groups = make(all, [], { _ in false }, [])
    // Recommended keeps only what comes with Yingxia; the viewer's drives and servers follow it, then Telegram.
    #expect(groups.map(\.id) == ["builtIn", "cloudFiles", "telegram"])
    #expect(groups[0].sites.map(\.key) == ["drive"])
    #expect(groups[1].title == "Drives & Servers")
    #expect(groups[1].sites.map(\.key) == [server.key, quark.key])
    // Without drives or servers there is no such group; without Yingxia's own sources it stands alone.
    #expect(make([drive], [], { _ in false }, []).map(\.id) == ["builtIn"])
    #expect(make([server], [], { _ in false }, []).map(\.id) == ["cloudFiles"])
    // Hiding and pinning still take drive sources out of it, as they do Recommended's; the viewer's own groups list them
    // as well, leaving them where they were.
    #expect(make([server, drive], [], { $0.key == server.key }, []).map(\.id) == ["builtIn", "hidden"])
    #expect(make([server, drive], [server], { _ in false }, []).map(\.id) == ["pinned", "builtIn"])
    let mine = SourceFolder(id: "mine", name: "Mine", keys: [server.key])
    #expect(make([server, quark], [], { _ in false }, [mine]).map(\.id) == ["cloudFiles", SourceGroup.folderID("mine")])
    // A pinned source added to the viewer's group shows there and stays in Pinned.
    let filedPin = make([server, drive], [server], { _ in false }, [mine])
    #expect(filedPin.map(\.id) == ["pinned", "builtIn", SourceGroup.folderID("mine")])
    #expect(filedPin[0].sites.map(\.key) == [server.key])
    #expect(filedPin[2].sites.map(\.key) == [server.key])
    // Watch Now's row keeps them with the built-in sources, as before.
    let row = SourceGroups.homeRow(pinned: [], builtIn: [server, drive, quark], groups: groups)
    #expect(row.map(\.key) == [server.key, drive.key, quark.key, channel.key])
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

@Test func movingAGroupToAnEndLeavesTheHiddenSlot() {
    let displayed = ["jia", "bing", "ding"]
    #expect(SubscriptionOrder.moving("ding", toFront: true, in: displayed) == ["ding", "jia", "bing"])
    #expect(SubscriptionOrder.moving("jia", toFront: false, in: displayed) == ["bing", "ding", "jia"])
    #expect(SubscriptionOrder.moving("jia", toFront: true, in: displayed) == displayed)
    #expect(SubscriptionOrder.moving("ding", toFront: false, in: displayed) == displayed)
    #expect(SubscriptionOrder.moving("missing", toFront: true, in: displayed) == displayed)
    // Applied to the full list, the turned-off entry between the shown ones keeps its slot.
    let entries = [
        entry("jia", name: "Jia", enabled: true),
        entry("yi", name: "Yi", enabled: false),
        entry("bing", name: "Bing", enabled: true),
        entry("ding", name: "Ding", enabled: true),
    ]
    let front = SubscriptionOrder.applying(displayed: SubscriptionOrder.moving("ding", toFront: true, in: displayed), to: entries)
    #expect(front.map(\.address) == ["ding", "yi", "jia", "bing"])
    let back = SubscriptionOrder.applying(displayed: SubscriptionOrder.moving("jia", toFront: false, in: displayed), to: entries)
    #expect(back.map(\.address) == ["bing", "yi", "ding", "jia"])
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

@Test func pickerIdentifiersHideSignedAddresses() {
    let address = "https://user:password@example.org/sub?token=secret"
    let group = SourceGroup(kind: .subscription(address), title: "Test", sites: [])
    let id = SourceLists.accessibilityID(group.id)
    #expect(id.count == 64 && id.allSatisfy(\.isHexDigit))
    #expect(id != SourceLists.accessibilityID(address + "2"))
}

/// The same sweep's other rows (#8314, #8334): a subscription group's id is its address, so no row may
/// put group.id or an entry's address into an accessibility identifier unhashed.
@Test func groupRowIdentifiersHashSubscriptionAddresses() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    for file in ["App/SitesView.swift", "App/SourcesLibraryView.swift", "App/SearchSourcesEditor.swift", "App/SettingsView.swift"] {
        let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
        for line in text.split(separator: "\n") where line.contains("accessibilityIdentifier") {
            #expect(!line.contains("+ group.id"), "\(file): \(line)")
            #expect(!line.contains("+ entry.address"), "\(file): \(line)")
        }
    }
}


/// Watch Now rows draw Bilibili's video stills and a Landscape Cover Shape wide (#10365, #10342);
/// Bilibili's poster lists and an Automatic poster source stay posters.
@Test func watchNowLandscapeCoversFollowTheSourceAndTheChoice() {
    func site(key: String, style: JSONValue? = nil) -> Site {
        var raw: [String: JSONValue] = [:]
        if let style { raw["style"] = style }
        return Site(key: key, name: key, type: 3, api: "csp_A", raw: raw)
    }
    let bilibili = site(key: Bilibili.siteKey)
    #expect(bilibili.watchNowLandscapeCovers(firstVideoID: "BV1xx411c7mD", choice: .automatic))
    #expect(!bilibili.watchNowLandscapeCovers(firstVideoID: "ss12345", choice: .automatic))
    #expect(!site(key: "a").watchNowLandscapeCovers(firstVideoID: "1", choice: .automatic))
    #expect(site(key: "a").watchNowLandscapeCovers(firstVideoID: "1", choice: .landscape))
    #expect(site(key: "a", style: .object(["type": .string("rect"), "ratio": .number(1.597)]))
        .watchNowLandscapeCovers(firstVideoID: "1", choice: .automatic))
}
