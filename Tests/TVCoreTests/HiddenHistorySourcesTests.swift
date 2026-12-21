import Foundation
import Testing
@testable import TVCore

private func scratchDefaults(_ label: String) throws -> (UserDefaults, String) {
    let suite = "hidden-history.\(label)." + UUID().uuidString
    return (try #require(UserDefaults(suiteName: suite)), suite)
}

@Test @MainActor func hiddenHistorySourcesStayQualifiedBySubscription() throws {
    let (defaults, suite) = try scratchDefaults("qualified")
    defer { defaults.removePersistentDomain(forName: suite) }
    let subA = URL(string: "https://one.example/a.json")!
    let subB = URL(string: "https://two.example/b.json")!
    let siteA = Site(key: "dup", name: "Source A", type: 1, api: "https://a.example/api", raw: ["key": .string("dup")],
                     provenance: SourceProvenance(origin: subA, spider: nil))
    let siteB = Site(key: "dup@subB", name: "Source B", type: 1, api: "https://b.example/api", raw: ["key": .string("dup")],
                     provenance: SourceProvenance(origin: subB, spider: nil))

    let hidden = HiddenHistorySources(defaults: defaults)
    #expect(hidden.isEmpty)
    hidden.insert(siteA, origin: subA)
    #expect(hidden.contains(siteA, origin: subA))
    // The same source key under another subscription is another source.
    #expect(!hidden.contains(siteB, origin: subB))
    #expect(hidden.revision == 1)

    // Saved and read again on the next launch.
    let reloaded = HiddenHistorySources(defaults: defaults)
    #expect(reloaded.contains(siteA, origin: subA))
    #expect(reloaded.savedKeys == hidden.savedKeys)
    #expect(reloaded.revision == 0)

    // Toggling the same source shows it again.
    hidden.toggle(siteA, origin: subA)
    #expect(hidden.isEmpty)
    #expect(HiddenHistorySources(defaults: defaults).isEmpty)

    // Several in one change: one revision, and the other subscription's source is not hidden.
    let before = hidden.revision
    hidden.setHidden([siteA], origin: subA, hidden: true)
    #expect(hidden.revision == before + 1)
    #expect(hidden.contains(siteA, origin: subA))
    #expect(!hidden.contains(siteB, origin: subB))
    hidden.setHidden([siteA], origin: subA, hidden: false)
    #expect(hidden.isEmpty)
    // Hiding two sources of two subscriptions at once saves them both under their own origins.
    hidden.setHidden([siteA, siteB], origin: subA, hidden: true)
    #expect(hidden.savedKeys.count == 2)
    #expect(hidden.contains(siteA, origin: subA))
    #expect(hidden.contains(siteB, origin: subB))
    hidden.setHidden([siteA, siteB], origin: subA, hidden: false)
    #expect(hidden.isEmpty)
}

@Test @MainActor func hiddenHistoryHidesOnlyThatSourcesHistoryAndContinueWatching() async throws {
    let (defaults, suite) = try scratchDefaults("history")
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }

    let subA = URL(string: "https://one.example/a.json")!
    let siteA = Site(key: "siteA", name: "Source A", type: 1, api: "https://a.example/api", raw: ["key": .string("siteA")],
                     provenance: SourceProvenance(origin: subA, spider: nil))
    let siteB = Site(key: "siteB", name: "Source B", type: 1, api: "https://b.example/api", raw: ["key": .string("siteB")],
                     provenance: SourceProvenance(origin: subA, spider: nil))
    let episode = Episode(id: "1", name: "Episode 1", address: "a", flag: "line")
    let history = PlaybackHistory(file: file, defaults: defaults)
    let contextA = PlaybackHistoryContext(origin: subA, site: siteA, video: Video(id: "vA", name: "Show A"), episode: episode)
    let contextB = PlaybackHistoryContext(origin: subA, site: siteB, video: Video(id: "vB", name: "Show B"), episode: episode)
    history.record(contextA, position: 60, duration: 600, now: Date(timeIntervalSince1970: 10))
    history.record(contextB, position: 60, duration: 600, now: Date(timeIntervalSince1970: 20))

    let hidden = HiddenSources(defaults: defaults)
    let historyHidden = HiddenHistorySources(defaults: defaults)
    #expect(history.visibleEntries(hiding: hidden, excludingHistory: historyHidden).map(\.context.videoID) == ["vB", "vA"])

    let poster = TopShelfLink.watch(id: contextA.id, profile: nil)
    #expect(poster.watchEntry(in: history.entries) != nil)

    // Hiding A from the history only takes its title out of the history list; the entry stays saved and B is untouched.
    historyHidden.insert(siteA, origin: subA)
    #expect(history.visibleEntries(hiding: hidden, excludingHistory: historyHidden).map(\.context.videoID) == ["vB"])
    #expect(poster.watchEntry(in: history.visibleEntries(hiding: hidden, excludingHistory: historyHidden)) == nil)
    // The source itself is not hidden: Watch Now and search still ask it.
    #expect(!hidden.contains(siteA, origin: subA))
    #expect(history.entries.count == 2)

    // The same choice from the history page, by an entry's context, hides and shows it again.
    historyHidden.toggle(contextB)
    #expect(history.visibleEntries(hiding: hidden, excludingHistory: historyHidden).isEmpty)
    historyHidden.toggle(contextB)
    #expect(history.visibleEntries(hiding: hidden, excludingHistory: historyHidden).map(\.context.videoID) == ["vB"])

    // Still hidden after the subscription moves to another address.
    let movedA = URL(string: "https://mirror.example/a.json")!
    historyHidden.moveOrigin(from: subA, to: movedA)
    history.moveOrigin(from: subA, to: movedA)
    #expect(history.visibleEntries(hiding: hidden, excludingHistory: historyHidden).map(\.context.videoID) == ["vB"])

    // Showing it again brings the saved history back intact.
    let movedSiteA = Site(key: "siteA", name: "Source A", type: 1, api: "https://a.example/api", raw: ["key": .string("siteA")],
                          provenance: SourceProvenance(origin: movedA, spider: nil))
    historyHidden.toggle(movedSiteA, origin: movedA)
    #expect(history.visibleEntries(hiding: hidden, excludingHistory: historyHidden).map(\.context.videoID) == ["vB", "vA"])
    #expect(await history.flushPersistence())
}

@Test @MainActor func hiddenHistoryMatchesACloudFilesDriveFromEitherSide() async throws {
    let (defaults, suite) = try scratchDefaults("cloud")
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }

    let subscriptionOrigin = URL(string: "https://one.example/a.json")!
    let history = PlaybackHistory(file: file, defaults: defaults)
    let folder = PlaybackHistoryContext(origin: URL(string: "tvbox-files://quark")!, sourceKey: CloudFiles.sourceKey,
        sourceName: "Quark", videoID: "folder", videoName: "Series", episodeID: "file",
        episodeName: "Episode 1", episodeFlag: "quark")
    let other = PlaybackHistoryContext(origin: URL(string: "tvbox-files://uc")!, sourceKey: CloudFiles.sourceKey,
        sourceName: "UC", videoID: "other", videoName: "Other", episodeID: "file",
        episodeName: "Episode 1", episodeFlag: "uc")
    history.record(folder, position: 60, duration: 600, now: Date(timeIntervalSince1970: 10))
    history.record(other, position: 60, duration: 600, now: Date(timeIntervalSince1970: 20))

    let hidden = HiddenSources(defaults: defaults)
    let historyHidden = HiddenHistorySources(defaults: defaults)
    // Hiding the drive from a source's menu (its site key, the subscription's origin) takes its watched folder's
    // history away; another drive's folder is untouched.
    historyHidden.insert(CloudFilesSource.site(.quark), origin: subscriptionOrigin)
    #expect(history.visibleEntries(hiding: hidden, excludingHistory: historyHidden).map(\.context.videoID) == ["other"])
    #expect(history.entries.count == 2)

    // The history page names the same drive from its entry's context, regardless of which origin the source page used.
    let reloaded = HiddenHistorySources(defaults: defaults)
    #expect(reloaded.contains(folder))
    #expect(!reloaded.contains(other))
    reloaded.toggle(folder)
    #expect(!reloaded.contains(folder))
    #expect(reloaded.isEmpty)
}

@Test @MainActor func hiddenHistoryAdoptsAnotherDevicesList() throws {
    let (defaults, suite) = try scratchDefaults("adopt")
    defer { defaults.removePersistentDomain(forName: suite) }
    let hidden = HiddenHistorySources(defaults: defaults)
    let key = EpisodeSkipSettings.scope(origin: URL(string: "https://one.example/a.json")!, source: "s", video: "")
    hidden.adopt([key])
    #expect(hidden.savedKeys == [key])
    #expect(hidden.revision == 1)
    hidden.adopt([key])
    #expect(hidden.revision == 1)
    hidden.adopt([])
    #expect(hidden.isEmpty)
    #expect(hidden.revision == 2)
}

@Test @MainActor func hiddenHistorySyncCarriesBothHideAndRestore() throws {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), mac = SourceSyncDevice(cloud)
    defer { phone.clean(); mac.clean() }
    let first = HiddenHistorySources(defaults: try #require(UserDefaults(suiteName: phone.suite)))
    let second = HiddenHistorySources(defaults: try #require(UserDefaults(suiteName: mac.suite)))
    for (device, hidden) in [(phone, first), (mac, second)] {
        device.sync.register("hiddenHistorySources", current: { Dictionary(uniqueKeysWithValues: hidden.savedKeys.map { ($0, true) }) },
                             apply: { hidden.adopt($0.map(\.id)) })
    }
    let origin = URL(string: "https://one.example/a.json")!
    let site = CloudFilesSource.site(.quark)
    first.toggle(site, origin: origin)
    phone.sync.flush()
    mac.sync.flush()
    #expect(second.contains(site, origin: origin))
    second.toggle(site, origin: origin)
    mac.sync.flush()
    phone.sync.flush()
    #expect(first.isEmpty)
}

@Test func historySourceIdentifiersHideSignedOrigins() {
    let key = "https://user:password@example.org/sub?token=secret|site"
    let id = SourceLists.accessibilityID(key)
    #expect(id.count == 64 && id.allSatisfy(\.isHexDigit))
    #expect(id != SourceLists.accessibilityID(key + "2"))
}
