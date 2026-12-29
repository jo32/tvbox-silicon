import Foundation
import Testing
@testable import TVCore

/// Each profile keeps its own live plugins (#10320).
private let liveSource = URL(string: "https://plugins.example.com/index.json")!

private func livePlugin(_ id: String) -> LivePlugins.Installed {
    LivePlugins.Installed(pluginId: id, version: "1", name: id, summary: "", sha256: "",
                          zipURLs: [URL(string: "https://plugins.example.com/\(id).zip")!], source: liveSource, icon: nil, tint: nil,
                          requiresLogin: false, installedAt: Date(timeIntervalSince1970: 0))
}

@MainActor private func withLiveLibraries(_ body: (Profiles, LivePluginLibraries) throws -> Void) throws {
    let name = "liveprofiles-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    let root = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
    let profiles = Profiles(defaults: defaults, root: root, suitePrefix: name + ".")
    defer {
        for profile in profiles.all { profiles.remove(profile) }
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: root)
    }
    let libraries = LivePluginLibraries(main: LivePlugins(defaults: defaults, folder: root.appending(path: "Main")))
    try body(profiles, libraries)
}

@Test @MainActor func otherProfilesStartWithoutLivePluginsAndKeepTheirOwn() throws {
    try withLiveLibraries { profiles, libraries in
        let main = profiles.livePlugins(for: .main, in: libraries)
        #expect(main === libraries.main && libraries.open === main)
        main.addSource(liveSource, name: "Main")
        main.update { $0.installed = [livePlugin("douyu")] }

        let kid = profiles.add(named: "Kid")
        let own = profiles.livePlugins(for: kid, in: libraries)
        #expect(own.sources.isEmpty && own.installed.isEmpty)
        let folder = try #require(profiles.folder(for: kid))
        #expect(own.folder.standardizedFileURL.deletingLastPathComponent().path == folder.standardizedFileURL.path)

        #expect(libraries.select(own) === main && libraries.open === own)
        #expect(libraries.select(own) == nil)
        own.update { $0.installed = [livePlugin("huya")] }
        libraries.select(main)
        #expect(main.installed.map(\.pluginId) == ["douyu"])
        #expect(profiles.livePlugins(for: kid, in: libraries).installed.map(\.pluginId) == ["huya"])
    }
}

@Test @MainActor func aDuplicatedProfileTakesTheLivePluginsAlong() throws {
    try withLiveLibraries { profiles, libraries in
        let main = libraries.main
        main.addSource(liveSource, name: "Main")
        main.update { $0.installed = [livePlugin("douyu")] }
        try FileManager.default.createDirectory(at: main.directory("douyu"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: main.directory("douyu").appending(path: "manifest.json"))

        let copy = profiles.livePlugins(for: profiles.add(named: "Copy"), in: libraries)
        copy.copy(from: main)
        #expect(copy.sources == main.sources && copy.installed == main.installed)
        #expect(FileManager.default.fileExists(atPath: copy.directory("douyu").appending(path: "manifest.json").path))
        copy.uninstall("douyu")
        #expect(FileManager.default.fileExists(atPath: main.directory("douyu").path))
    }
}

@Test func aBackupCarriesEachOtherProfilesLivePlugins() throws {
    var document = BackupDocument(created: Date(timeIntervalSince1970: 1_800_000_000), device: "Test", appVersion: "1")
    document.livePlugins = [BackupLivePlugin(livePlugin("douyu"))]
    var kid = ProfileBackup(id: "kid", name: "Kid")
    kid.livePlugins = ProfileLivePlugins(sources: [BackupLiveSource(url: liveSource, name: "Kid")], plugins: [BackupLivePlugin(livePlugin("huya"))])
    document.profiles = [ProfileBackup(id: Profile.mainID, name: ""), kid]

    let read = try BackupDocument.decode(document.encoded())
    #expect(read.profiles[0].livePlugins == nil && read.profiles[1].livePlugins == kid.livePlugins)
    #expect(read.count(.liveSources) == 3 && read.summary.sources == 3)
    #expect(read.only([.profiles, .liveSources]).profiles[1].livePlugins == kid.livePlugins)
    #expect(read.only([.profiles]).profiles[1].livePlugins == nil)

    var older = try JSONSerialization.jsonObject(with: document.encoded()) as? [String: Any] ?? [:]
    older["profiles"] = [["id": "kid", "name": "Kid"]]
    #expect(try BackupDocument.decode(JSONSerialization.data(withJSONObject: older)).profiles.first?.livePlugins == nil)
}

@Test func restoringLivePluginsTouchesOnlyTheGivenList() async throws {
    let name = "liverestore-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    let root = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
    defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: root) }
    let list = LivePlugins(defaults: defaults, folder: root)
    list.update { $0.installed = [livePlugin("huya"), livePlugin("old")] }

    var report = BackupReport()
    let backup = ProfileLivePlugins(sources: [BackupLiveSource(url: liveSource, name: "Kid")], plugins: [BackupLivePlugin(livePlugin("huya"))])
    await BackupSources.restoreLivePlugins(backup, into: list, mode: .replace, report: &report)
    #expect(ProfileLivePlugins(list) == backup && report.failed.isEmpty)
}
