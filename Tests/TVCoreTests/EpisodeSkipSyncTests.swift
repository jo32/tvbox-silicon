import Foundation
import Testing
@testable import TVCore

/// Separate defaults and ledger files, sharing only the in-memory iCloud transport.
@MainActor private final class SkipTimesDevice {
    let suite = "skip-times-sync." + UUID().uuidString
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let defaults: UserDefaults
    let sync: CloudSync

    init(_ cloud: SourceSyncCloud) {
        defaults = UserDefaults(suiteName: suite)!
        sync = CloudSync(cloud: cloud, directory: directory, defaults: defaults)
        let defaults = defaults
        sync.register("episodeSkipTimes", current: { EpisodeSkipSettings.syncValues(defaults: defaults) },
                      apply: { EpisodeSkipSettings.adopt($0, defaults: defaults) })
    }

    func clean() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
}

private func skipTitle(_ video: String = "show", source: String = "source", origin: String = "https://example.com/sub.json") -> String {
    EpisodeSkipSettings.scope(origin: URL(string: origin)!, source: source, video: video)
}

@Test @MainActor func skipTimesFollowTheTitleButAutomaticSkippingStaysLocal() throws {
    let cloud = SourceSyncCloud()
    let phone = SkipTimesDevice(cloud), mac = SkipTimesDevice(cloud), unrelated = SkipTimesDevice(SourceSyncCloud())
    defer { phone.clean(); mac.clean(); unrelated.clean() }
    let scope = skipTitle()
    let times = EpisodeSkipSettings(enabled: true, introEnd: 90, outroLength: 120, introStart: 12, outroTail: 25)
    times.save(scope: scope, defaults: phone.defaults)
    EpisodeSkipSettings(enabled: false, introEnd: 999).saveGlobal(defaults: mac.defaults)
    phone.sync.flush(); mac.sync.flush()
    var expected = times; expected.enabled = false
    #expect(EpisodeSkipSettings.load(scope: scope, defaults: mac.defaults) == expected)
    #expect(EpisodeSkipSettings.isAutomatic(defaults: phone.defaults))
    #expect(!EpisodeSkipSettings.isAutomatic(defaults: mac.defaults))
    #expect(EpisodeSkipSettings.loadGlobal(defaults: mac.defaults).introEnd == 999)
    #expect(EpisodeSkipSettings.load(scope: scope, defaults: unrelated.defaults).introEnd == 0)
    let data = try #require(cloud.values["sync.episodeSkipTimes"])
    let ledger = try #require(CloudSync.decode(CloudSyncLedger<EpisodeSkipSettings.Times>.self, from: data))
    let encoded = try JSONEncoder().encode(ledger)
    #expect(!String(decoding: encoded, as: UTF8.self).contains("enabled"))
    // The receiving device still needs its own automatic-skipping switch on.
    EpisodeSkipSettings.setAutomatic(true, defaults: mac.defaults)
    let loaded = EpisodeSkipSettings.load(scope: scope, defaults: mac.defaults)
    var pass = EpisodeSkipPass()
    #expect(pass.target(time: 12, duration: 1800, playing: true, settings: loaded) == 90)
    #expect(loaded.outro(in: 1800) == 1680...1775)
    #expect(loaded.outro(in: 2400) == 2280...2375)
}

@Test @MainActor func skipTimesStaySeparateForDifferentTitlesSourcesAndSubscriptions() {
    let cloud = SourceSyncCloud()
    let phone = SkipTimesDevice(cloud), mac = SkipTimesDevice(cloud)
    defer { phone.clean(); mac.clean() }
    let scopes = [skipTitle(), skipTitle("other"), skipTitle(source: "other"), skipTitle(origin: "https://other.example/sub.json")]
    for (index, scope) in scopes.enumerated() {
        EpisodeSkipSettings(enabled: true, introEnd: Double(index + 1) * 30).save(scope: scope, defaults: phone.defaults)
    }
    phone.sync.flush(); mac.sync.flush()
    for (index, scope) in scopes.enumerated() {
        #expect(EpisodeSkipSettings.load(scope: scope, defaults: mac.defaults).introEnd == Double(index + 1) * 30)
    }
    #expect(EpisodeSkipSettings.syncValues(defaults: mac.defaults).count == 4)
}

@Test @MainActor func skipTimesClearAndRemovalReachOtherDevicesWithoutResurrection() {
    let cloud = SourceSyncCloud()
    let phone = SkipTimesDevice(cloud), mac = SkipTimesDevice(cloud)
    defer { phone.clean(); mac.clean() }
    let scope = skipTitle()
    EpisodeSkipSettings(enabled: true, introEnd: 90, outroLength: 120).save(scope: scope, defaults: phone.defaults)
    phone.sync.flush(); mac.sync.flush()
    EpisodeSkipSettings(enabled: false).save(scope: scope, defaults: mac.defaults)
    mac.sync.flush(); phone.sync.flush()
    #expect(!EpisodeSkipSettings.load(scope: scope, defaults: phone.defaults).hasTimes)
    #expect(EpisodeSkipSettings.isAutomatic(defaults: phone.defaults))
    EpisodeSkipSettings.remove(scope: scope, defaults: mac.defaults)
    mac.sync.flush(); phone.sync.flush(); mac.sync.flush()
    #expect(EpisodeSkipSettings.syncValues(defaults: phone.defaults).isEmpty)
    #expect(EpisodeSkipSettings.syncValues(defaults: mac.defaults).isEmpty)
}

@Test @MainActor func skipTimesMergeIndependentEditsAndResolveSameTitleByNewestChange() {
    let cloud = SourceSyncCloud()
    let phone = SkipTimesDevice(cloud), mac = SkipTimesDevice(cloud)
    defer { phone.clean(); mac.clean() }
    let start = Date(timeIntervalSince1970: 1_000_000), scope = skipTitle()
    EpisodeSkipSettings(introEnd: 60).save(scope: scope, defaults: phone.defaults)
    EpisodeSkipSettings(outroLength: 80).save(scope: skipTitle("other"), defaults: mac.defaults)
    phone.sync.flush(now: start); mac.sync.flush(now: start); phone.sync.flush(now: start)
    #expect(EpisodeSkipSettings.syncValues(defaults: phone.defaults).count == 2)
    EpisodeSkipSettings(introEnd: 90).save(scope: scope, defaults: mac.defaults)
    mac.sync.flush(now: start.addingTimeInterval(10))
    EpisodeSkipSettings(introEnd: 70).save(scope: scope, defaults: phone.defaults)
    phone.sync.flush(now: start.addingTimeInterval(5))
    mac.sync.flush(now: start.addingTimeInterval(11))
    #expect(EpisodeSkipSettings.load(scope: scope, defaults: phone.defaults).introEnd == 90)
    #expect(EpisodeSkipSettings.load(scope: scope, defaults: mac.defaults).introEnd == 90)
}

@Test @MainActor func skipTimesNotificationsQueueSavesResetsAndAddressMoves() {
    let cloud = SourceSyncCloud()
    let phone = SkipTimesDevice(cloud), mac = SkipTimesDevice(cloud)
    let observer = NotificationCenter.default.addObserver(forName: EpisodeSkipSettings.changed, object: phone.defaults, queue: .main) { [weak sync = phone.sync] _ in
        MainActor.assumeIsolated { sync?.changed("episodeSkipTimes") }
    }
    defer { NotificationCenter.default.removeObserver(observer); phone.clean(); mac.clean() }
    let scope = skipTitle()
    EpisodeSkipSettings(enabled: true, introEnd: 90).save(scope: scope, defaults: phone.defaults)
    phone.sync.flushPending(); mac.sync.flush()
    #expect(EpisodeSkipSettings.load(scope: scope, defaults: mac.defaults).introEnd == 90)
    let old = URL(string: "https://example.com/sub.json")!, new = URL(string: "https://new.example/sub.json")!
    EpisodeSkipSettings.moveOrigin(from: old, to: new, defaults: phone.defaults)
    phone.sync.flushPending(); mac.sync.flush()
    let moved = skipTitle(origin: new.absoluteString)
    #expect(EpisodeSkipSettings.load(scope: scope, defaults: mac.defaults).introEnd == 0)
    #expect(EpisodeSkipSettings.load(scope: moved, defaults: mac.defaults).introEnd == 90)
    EpisodeSkipSettings.remove(scope: moved, defaults: phone.defaults)
    phone.sync.flushPending(); mac.sync.flush()
    #expect(EpisodeSkipSettings.syncValues(defaults: mac.defaults).isEmpty)
}

@Test @MainActor func skipTimesIgnoreGlobalLegacyTimesAndMalformedLocalEntries() {
    let cloud = SourceSyncCloud()
    let phone = SkipTimesDevice(cloud), mac = SkipTimesDevice(cloud)
    defer { phone.clean(); mac.clean() }
    EpisodeSkipSettings(enabled: true, introEnd: 200).saveGlobal(defaults: phone.defaults)
    phone.defaults.set(Data("broken".utf8), forKey: "episodeSkip.v1." + skipTitle())
    phone.defaults.set(try? JSONEncoder().encode(EpisodeSkipSettings(introEnd: 999)), forKey: "episodeSkip.v1.not-a-title")
    phone.sync.flush(); mac.sync.flush()
    #expect(EpisodeSkipSettings.syncValues(defaults: phone.defaults).isEmpty)
    #expect(EpisodeSkipSettings.syncValues(defaults: mac.defaults).isEmpty)
    #expect(!EpisodeSkipSettings.load(scope: skipTitle(), defaults: mac.defaults).hasTimes)
    #expect(!EpisodeSkipSettings.isAutomatic(defaults: mac.defaults))
}
