import Foundation
import Testing
@testable import TVCore

/// A profile list in its own defaults suite and folder, removed again by `clean`.
@MainActor private struct Sandbox {
    let name = "profiles-test-" + UUID().uuidString
    let defaults: UserDefaults
    let root: URL
    var prefix: String { name + "." }
    init() {
        defaults = UserDefaults(suiteName: name)!
        root = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
    }
    func profiles() -> Profiles { Profiles(defaults: defaults, root: root, suitePrefix: prefix) }
    func clean(_ profiles: Profiles) {
        for profile in profiles.all where !profile.isMain { profiles.defaults(for: profile).removePersistentDomain(forName: prefix + profile.id) }
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: root)
    }
}

@Test @MainActor func profilesKeepTheirLibrariesApart() throws {
    let sandbox = Sandbox(), profiles = sandbox.profiles()
    defer { sandbox.clean(profiles) }
    #expect(profiles.all == [.main] && profiles.current.isMain)
    // The main profile is the library the app always had.
    #expect(profiles.defaults(for: .main) === sandbox.defaults && profiles.folder(for: .main) == nil)
    let kid = profiles.add(named: "  Kid ")
    #expect(kid.name == "Kid" && kid.title == "Kid" && !kid.isMain)
    let own = profiles.defaults(for: kid)
    #expect(own !== sandbox.defaults && profiles.defaults(for: kid) === own)
    own.set(Data("x".utf8), forKey: "videoSearchHistory")
    #expect(sandbox.defaults.data(forKey: "videoSearchHistory") == nil)
    #expect(profiles.folder(for: kid) == sandbox.root.appending(path: kid.id, directoryHint: .isDirectory))
    // The list and the open profile outlast the app.
    profiles.select(kid)
    profiles.rename(kid, to: "Guest")
    let again = sandbox.profiles()
    #expect(again.all.map(\.id) == [Profile.mainID, kid.id] && again.current.id == kid.id && again.current.title == "Guest")
    #expect(again.currentDefaults.data(forKey: "videoSearchHistory") == Data("x".utf8))
}

/// The recommendation source is a per-profile choice (#6786). Picking a non-recommended source in the main
/// profile, then switching away and importing in another profile, must not reset the main profile's pick.
@Test @MainActor func recommendationSourceIsPerProfile() throws {
    let sandbox = Sandbox(), profiles = sandbox.profiles()
    defer { sandbox.clean(profiles) }
    let main = profiles.defaults(for: .main)
    #expect(main === sandbox.defaults)

    // The main profile chose a source; that value lives in the standard defaults and stays there.
    main.set("main-pick", forKey: RecommendationSource.key)
    let kid = profiles.add(named: "Kid")
    let kidStore = profiles.defaults(for: kid)
    #expect(kidStore !== main)

    // Opening the other profile once adopts the shared value, but only into its own store.
    RecommendationSource.adopt(from: sandbox.defaults, into: kidStore)
    #expect(kidStore.string(forKey: RecommendationSource.key) == "main-pick")

    // Changing the source in the other profile leaves the main profile's choice untouched.
    kidStore.set("kid-pick", forKey: RecommendationSource.key)
    #expect(main.string(forKey: RecommendationSource.key) == "main-pick")
    #expect(kidStore.string(forKey: RecommendationSource.key) == "kid-pick")

    // Adopting again does not overwrite a profile that already chose for itself.
    RecommendationSource.adopt(from: sandbox.defaults, into: kidStore)
    #expect(kidStore.string(forKey: RecommendationSource.key) == "kid-pick")
}

@Test @MainActor func recommendationSourceAdoptLeavesMainAndEmptyLegacyAlone() throws {
    let sandbox = Sandbox()
    defer { sandbox.defaults.removePersistentDomain(forName: sandbox.name) }
    // The main profile's store is the legacy store: nothing moves.
    RecommendationSource.adopt(from: sandbox.defaults, into: sandbox.defaults)
    #expect(sandbox.defaults.string(forKey: RecommendationSource.key) == nil)

    let other = UserDefaults(suiteName: sandbox.name + ".other")!
    defer { other.removePersistentDomain(forName: sandbox.name + ".other") }
    // No shared value yet: adoption must not invent one.
    RecommendationSource.adopt(from: sandbox.defaults, into: other)
    #expect(other.string(forKey: RecommendationSource.key) == nil)
}

@Test @MainActor func launchRecommendationUsesExactSourceAcrossMergeOrder() throws {
    let sandbox = Sandbox(), profiles = sandbox.profiles()
    defer { sandbox.clean(profiles) }
    let defaults = profiles.currentDefaults
    let a = try #require(URL(string: "https://a.example/sub.json"))
    let b = try #require(URL(string: "https://b.example/sub.json"))
    let first = Subscription(origin: a, importedAt: Date(), sites: [
        Site(key: "same", name: "Same", type: 1, api: "https://a.example/api", raw: ["key": .string("same")])
    ], lives: [], raw: [:])
    let second = Subscription(origin: b, importedAt: Date(), sites: [
        Site(key: "same", name: "Same", type: 1, api: "https://b.example/api", raw: ["key": .string("same")])
    ], lives: [], raw: [:])
    let merged = try #require(Subscription.merge([first, second]))
    let chosen = try #require(merged.sites.last)
    let id = RecommendationSource.launchID(chosen, origin: merged.origin)
    #expect(chosen.key != "same")
    #expect(id != RecommendationSource.launchID(merged.sites[0], origin: merged.origin))
    defaults.set("last-choice", forKey: RecommendationSource.key)
    RecommendationSource.applyLaunchPreference(to: defaults, sites: merged.sites, origin: merged.origin)
    #expect(defaults.string(forKey: RecommendationSource.key) == "last-choice") // Default is unchanged.
    defaults.set(id, forKey: RecommendationSource.launchKey)
    RecommendationSource.applyLaunchPreference(to: defaults, sites: merged.sites, origin: merged.origin)
    #expect(defaults.string(forKey: RecommendationSource.key) == chosen.key)

    let reordered = try #require(Subscription.merge([second, first]))
    let resolved = try #require(RecommendationSource.launchSite(id, sites: reordered.sites, origin: reordered.origin))
    #expect(resolved.key == "same" && resolved.origin(or: reordered.origin) == b)
    RecommendationSource.applyLaunchPreference(to: defaults, sites: reordered.sites, origin: reordered.origin)
    #expect(defaults.string(forKey: RecommendationSource.key) == resolved.key)

    // The current preference stays, even when the chosen source disappears or is omitted by the visibility filter.
    defaults.set("last-choice", forKey: RecommendationSource.key)
    RecommendationSource.applyLaunchPreference(to: defaults, sites: [reordered.sites[1]], origin: reordered.origin)
    #expect(defaults.string(forKey: RecommendationSource.key) == "last-choice")
    #expect(RecommendationSource.launchSite(id, sites: [], origin: reordered.origin) == nil)
    #expect(RecommendationSource.launchSite(id, sites: [resolved, resolved], origin: reordered.origin) == nil)
    #expect(RecommendationSource.launchChoices(sites: [resolved, resolved], origin: reordered.origin).isEmpty)
    #expect(defaults.string(forKey: RecommendationSource.launchKey) == id)

    // The other profile inherits the ordinary legacy choice, not the opt-in launch source.
    let kid = profiles.add(named: "Kid"), own = profiles.defaults(for: kid)
    RecommendationSource.adopt(from: defaults, into: own)
    #expect(own.string(forKey: RecommendationSource.launchKey) == nil)
    RecommendationSource.applyLaunchPreference(to: own, sites: reordered.sites, origin: reordered.origin)
    #expect(own.string(forKey: RecommendationSource.key) == "last-choice")
}

@Test @MainActor func launchRecommendationBackupCoveragePreservesOldBackupsAndClearsOnReplace() {
    let sandbox = Sandbox(), profiles = sandbox.profiles()
    defer { sandbox.clean(profiles) }
    let defaults = profiles.currentDefaults
    let key = RecommendationSource.launchKey
    defaults.set("launch-id", forKey: key)
    let settings = BackupSettings.read(defaults, keys: BackupSettings.profileKeys)
    #expect(settings[key] == .string("launch-id"))
    // Backups predating this setting cannot remove it on Replace.
    BackupSettings.write([:], to: defaults, keys: BackupSettings.profileKeys, mode: .replace, covered: BackupSettings.legacyProfileKeys)
    #expect(defaults.string(forKey: key) == "launch-id")
    // A current backup created with Default selected does cover the absent setting.
    BackupSettings.write([:], to: defaults, keys: BackupSettings.profileKeys, mode: .replace, covered: Set(BackupSettings.profileKeys.keys))
    #expect(defaults.string(forKey: key) == nil)
    BackupSettings.write(settings, to: defaults, keys: BackupSettings.profileKeys, mode: .merge)
    #expect(defaults.string(forKey: key) == "launch-id")
}

@Test @MainActor func onlyAProfileThatIsNeitherMainNorOpenIsDeleted() throws {
    let sandbox = Sandbox(), profiles = sandbox.profiles()
    defer { sandbox.clean(profiles) }
    let kid = profiles.add(named: "Kid"), guest = profiles.add(named: "")
    #expect(guest.title == L10n.text("Profile"))
    let entries = [SubscriptionEntry(address: "https://example.com/a.json")]
    profiles.defaults(for: kid).set(try JSONEncoder().encode(entries), forKey: "subscriptions")
    let folder = try #require(profiles.folder(for: kid))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("[]".utf8).write(to: folder.appending(path: "playback-history-v1.json"))
    #expect(profiles.lists("https://example.com/a.json", besides: nil) && !profiles.lists("https://example.com/a.json", besides: kid))

    profiles.select(kid)
    profiles.remove(kid)
    profiles.remove(.main)
    #expect(profiles.all.count == 3)

    profiles.select(.main)
    profiles.remove(kid)
    #expect(profiles.all.map(\.id) == [Profile.mainID, guest.id])
    #expect(!FileManager.default.fileExists(atPath: folder.path) && !profiles.lists("https://example.com/a.json", besides: nil))
    #expect(UserDefaults(suiteName: sandbox.prefix + kid.id)?.data(forKey: "subscriptions") == nil)
}

@Test @MainActor func anUnknownOpenProfileFallsBackToTheMainOne() {
    let sandbox = Sandbox()
    sandbox.defaults.set("gone", forKey: Profiles.currentKey)
    let profiles = sandbox.profiles()
    defer { sandbox.clean(profiles) }
    #expect(profiles.current == .main)
}

@Test @MainActor func workingSubscriptionInAnotherProfileKeepsExtrasUnlocked() throws {
    let sandbox = Sandbox(), profiles = sandbox.profiles()
    defer { sandbox.clean(profiles) }
    let mainDir = sandbox.root.appending(path: "main-data", directoryHint: .isDirectory)
    let kid = profiles.add(named: "Kid")
    let address = "https://example.com/tvbox.json"
    let origin = try #require(URL(string: address))
    let entry = SubscriptionEntry(address: address)

    func write(_ subscription: Subscription, for profile: Profile, entry: SubscriptionEntry) throws {
        let dir = (profiles.folder(for: profile) ?? mainDir).appending(path: "subscriptions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(subscription).write(to: dir.appending(path: entry.cacheName))
    }

    // No subscriptions yet in any profile.
    #expect(!profiles.hasWorkingSubscription(besides: kid, mainDirectory: mainDir))
    #expect(!profiles.hasWorkingSubscription(besides: .main, mainDirectory: mainDir))

    // An enabled entry without a cached copy does not unlock.
    profiles.defaults(for: .main).set(try JSONEncoder().encode([entry]), forKey: "subscriptions")
    #expect(!profiles.hasWorkingSubscription(besides: kid, mainDirectory: mainDir))

    // A cached copy with neither sites nor live playlists does not unlock.
    try write(Subscription(origin: origin, importedAt: Date(), sites: [], lives: [], raw: [:]), for: .main, entry: entry)
    #expect(!profiles.hasWorkingSubscription(besides: kid, mainDirectory: mainDir))

    // A cached copy with sites in the main profile unlocks for another profile, not for main itself.
    let site = Site(key: "s1", name: "S1", type: 1, api: "https://example.com/api", raw: [:])
    try write(Subscription(origin: origin, importedAt: Date(), sites: [site], lives: [], raw: [:]), for: .main, entry: entry)
    #expect(profiles.hasWorkingSubscription(besides: kid, mainDirectory: mainDir))
    #expect(!profiles.hasWorkingSubscription(besides: .main, mainDirectory: mainDir))

    // Disabling the subscription stops unlocking for other profiles.
    let disabled = SubscriptionEntry(address: address, enabled: false)
    profiles.defaults(for: .main).set(try JSONEncoder().encode([disabled]), forKey: "subscriptions")
    #expect(!profiles.hasWorkingSubscription(besides: kid, mainDirectory: mainDir))

    // A working live-only subscription in another profile unlocks for the main profile, until that profile is deleted.
    let live = LiveSource(name: "Live", url: try #require(URL(string: "https://example.com/live.m3u")))
    profiles.defaults(for: kid).set(try JSONEncoder().encode([entry]), forKey: "subscriptions")
    try write(Subscription(origin: origin, importedAt: Date(), sites: [], lives: [live], raw: [:]), for: kid, entry: entry)
    #expect(profiles.hasWorkingSubscription(besides: .main, mainDirectory: mainDir))

    profiles.remove(kid)
    #expect(!profiles.hasWorkingSubscription(besides: .main, mainDirectory: mainDir))
}

@MainActor @Test func duplicateCopiesTheLibraryButNotTheList() {
    let sandbox = Sandbox(); defer { sandbox.clean(sandbox.profiles()) }
    let profiles = sandbox.profiles()
    let original = profiles.add(named: "Kids")
    profiles.defaults(for: original).set(["a"], forKey: "subscriptions")
    let copy = profiles.duplicate(original)
    #expect(copy != nil && copy?.id != original.id)
    #expect(profiles.all.count == 3)
    #expect(profiles.defaults(for: copy!).array(forKey: "subscriptions") as? [String] == ["a"])
    #expect(profiles.currentID == Profile.mainID)
    #expect(profiles.duplicate(Profile(name: "Ghost")) == nil)
}
