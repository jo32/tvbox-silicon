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
