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

/// A profile list that can't be decoded is set aside, not read as just the main profile and then saved over:
/// renaming the main profile writes nothing until the viewer adds a profile again. Deleting down to the main
/// profile on a readable list still saves.
@Test @MainActor func aDamagedProfileListIsSetAsideAndNotOverwrittenByTheMainProfileAlone() throws {
    let sandbox = Sandbox()
    let damaged = Data("[{\"id\":\"kid\",\"name\":\"Kid\"}".utf8)
    sandbox.defaults.set(damaged, forKey: Profiles.listKey)
    let profiles = sandbox.profiles()
    defer { sandbox.clean(profiles) }
    #expect(profiles.all == [.main])
    let names = try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path)
    let aside = try #require(names.first { $0.hasPrefix("profiles-list.corrupt-") })
    #expect(try Data(contentsOf: sandbox.root.appending(path: aside)) == damaged)
    // Saving the main profile alone writes nothing over the damaged list.
    profiles.rename(.main, to: "Home")
    #expect(sandbox.defaults.data(forKey: Profiles.listKey) == damaged)
    // Adding a profile is the viewer's own new list: it saves, and the set-aside copy stays.
    let kid = profiles.add(named: "Kid")
    let saved = try JSONDecoder().decode([Profile].self, from: #require(sandbox.defaults.data(forKey: Profiles.listKey)))
    #expect(saved.map(\.id) == [Profile.mainID, kid.id] && saved[0].name == "Home")
    #expect(FileManager.default.fileExists(atPath: sandbox.root.appending(path: aside).path))
    // A readable list deleted down to the main profile saves as before.
    profiles.remove(kid)
    let emptied = try JSONDecoder().decode([Profile].self, from: #require(sandbox.defaults.data(forKey: Profiles.listKey)))
    #expect(emptied.map(\.id) == [Profile.mainID])
}
