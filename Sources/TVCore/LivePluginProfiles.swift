import Foundation

/// Each profile's own live plugins and plugin sources (#10320). A profile's list is kept in its own preferences and its
/// plugins' files in its own folder, so deleting the profile deletes them with it. The main profile's stay where they
/// always were, and every other profile starts empty, as it does with comics (`MangaProfileStorage`). A plugin's own
/// storage and sign-in (`LivePluginStorage`) stay the device's, as comic sources' do.
final class LivePluginLibraries: @unchecked Sendable {
    static let shared = LivePluginLibraries(main: LivePlugins())

    let main: LivePlugins
    private let lock = NSLock()
    private var others: [String: LivePlugins] = [:]
    private var opened: LivePlugins

    init(main: LivePlugins) { self.main = main; opened = main }

    var open: LivePlugins { lock.withLock { opened } }

    /// The one list kept in this folder, whether its profile is open or not: a backup and the page never write the
    /// same profile's list through two instances.
    func library(folder: URL?, defaults: () -> UserDefaults) -> LivePlugins {
        guard let folder else { return main }
        return lock.withLock {
            let place = folder.appending(path: "LivePlugins", directoryHint: .isDirectory)
            if let known = others[place.standardizedFileURL.path] { return known }
            let made = LivePlugins(defaults: defaults(), folder: place)
            others[place.standardizedFileURL.path] = made
            return made
        }
    }

    /// Returns the list that was open when this changed it.
    @discardableResult func select(_ library: LivePlugins) -> LivePlugins? {
        lock.withLock {
            guard opened !== library else { return nil }
            defer { opened = library }
            return opened
        }
    }
}

extension Profiles {
    /// The profile's live plugins, open or not (#10320).
    public func livePlugins(for profile: Profile) -> LivePlugins {
        livePlugins(for: profile, in: .shared)
    }

    func livePlugins(for profile: Profile, in libraries: LivePluginLibraries) -> LivePlugins {
        libraries.library(folder: folder(for: profile)) { defaults(for: profile) }
    }

    /// Makes `LivePlugins.shared` this profile's.
    public func openLivePlugins(for profile: Profile) {
        let next = livePlugins(for: profile)
        guard let previous = LivePluginLibraries.shared.select(next) else { return }
        // What ran for the last profile came from its files; the same plugin may be another version here.
        let ids = Set((previous.installed + next.installed).map(\.pluginId))
        if !ids.isEmpty { Task { for id in ids { await LivePluginRuntime.shared.unload(id) } } }
        DispatchQueue.main.async { NotificationCenter.default.post(name: LivePlugins.changed, object: nil) }
    }
}

extension LivePlugins {
    /// The open profile's (#10320).
    public static var shared: LivePlugins { LivePluginLibraries.shared.open }
    /// The main profile's, whichever is open: the only one iCloud syncs and the one a backup's own fields hold.
    public static var main: LivePlugins { LivePluginLibraries.shared.main }

    /// Gives this (new) list another's sources and plugins, for a duplicated profile. The same version comes along;
    /// files that aren't here download when the plugin is first used (`files`).
    public func copy(from other: LivePlugins) {
        guard other !== self else { return }
        let sources = other.sources, installed = other.installed
        let manager = FileManager.default
        if !installed.isEmpty { try? manager.createDirectory(at: folder, withIntermediateDirectories: true) }
        for plugin in installed {
            let from = other.directory(plugin.pluginId), into = directory(plugin.pluginId)
            if manager.fileExists(atPath: from.path) { try? manager.copyItem(at: from, to: into) }
        }
        update { saved in saved.sources = sources; saved.installed = installed }
    }
}

/// A profile's live plugins in a backup (#10320). The main profile's are the document's own `livePluginSources` and
/// `livePlugins`, where every build reads them; another profile's ride in its `ProfileBackup.livePlugins`.
public struct ProfileLivePlugins: Codable, Sendable, Equatable {
    public var sources: [BackupLiveSource] = []
    public var plugins: [BackupLivePlugin] = []

    public init(sources: [BackupLiveSource] = [], plugins: [BackupLivePlugin] = []) {
        self.sources = sources; self.plugins = plugins
    }

    public init(_ library: LivePlugins) {
        self.init(sources: library.sources.map { BackupLiveSource(url: $0.url, name: $0.name) }, plugins: library.installed.map(BackupLivePlugin.init))
    }

    enum CodingKeys: String, CodingKey { case sources, plugins }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sources = c.lossy(.sources); plugins = c.lossy(.plugins)
    }

    public var count: Int { sources.count + plugins.count }
}
