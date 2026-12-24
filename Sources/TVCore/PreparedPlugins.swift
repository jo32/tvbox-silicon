import Foundation

/// The plugins the Java, Node and Python runtimes have prepared: archives, their converted classes, each runtime's and
/// source's working folder, CatPaw bundles, and Python scripts with their session folders. All of it is made again when a source next needs it, and every plugin update
/// leaves the version before it behind, so it only grew. Settings › Local Cache clears it on request.
///
/// A running plugin reads these files by path at any time, and the runtimes on iOS and tvOS can't restart. So clearing
/// takes what this run hasn't used at once, and the rest when the app next opens, before any plugin starts.
///
/// `profile` folders stay through that clear: they hold the plugins' own sign-ins and settings. Clearing those is
/// a separate, confirmed choice (`clearProfiles`), and it too waits for the app to open again, before any plugin
/// starts, so a running plugin never loses its sign-in mid-request.
final class PreparedPlugins: @unchecked Sendable {
    static let shared = PreparedPlugins(homes: [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory].map {
        FileManager.default.urls(for: $0, in: .userDomainMask)[0].appendingPathComponent("com.tvbox.yingxia", isDirectory: true)
    }, defaults: .standard)

    private static let pendingKey = "clearPreparedPluginsAtLaunch"
    private static let profilesPendingKey = "clearPluginProfilesAtLaunch"
    private let homes: [URL]
    private let defaults: UserDefaults
    private let lock = NSLock()
    /// Archive digests and bundle keys handed to a runtime in this run.
    private var used: Set<String> = []
    private var launched = false

    init(homes: [URL], defaults: UserDefaults) {
        self.homes = homes
        self.defaults = defaults
    }

    /// A runtime is about to read the files named by `key`: they stay for the rest of this run. Call it before writing
    /// or checking any of them.
    func use(_ key: String) {
        lock.withLock {
            launchLocked()
            used.insert(key)
        }
    }

    /// Finishes a clear that had to wait for the plugins to stop, and deletes what an interrupted one left. Once per run.
    func launch() {
        lock.withLock { launchLocked() }
        emptyTrash()
    }

    private func launchLocked() {
        guard !launched else { return }
        launched = true
        // Only moved aside here: a plugin request may be waiting. `launch` deletes it.
        if defaults.bool(forKey: Self.pendingKey) { removeLocked() }
        if defaults.bool(forKey: Self.profilesPendingKey) {
            move(profileFolders())
            defaults.set(false, forKey: Self.profilesPendingKey)
        }
        #if !os(macOS)
        // A guarded plugin opens in a new `session-` folder each time (NativeProbe.initialize) and never deletes it.
        // Nothing runs yet, so all of them are leftovers. Not on the Mac, where another copy of the app may be running.
        move(sessionLeftovers())
        #endif
    }

    /// Every `session-` folder in a source's working folder.
    func sessionLeftovers() -> [URL] {
        homes.flatMap { Self.children($0.appendingPathComponent("EmbeddedPlugins")) }.filter { Self.isSession($0.lastPathComponent) }
            .flatMap(Self.children).filter { $0.lastPathComponent.hasPrefix("session-") }
    }

    /// What clearing would free, now and at the next launch. Walks folders: call it off the main actor.
    func bytes() -> Int64 {
        let entries = lock.withLock { self.entries() }
        return entries.reduce(0) { total, entry in
            // An entry is a file or a folder, and walking a file finds nothing.
            let values = try? entry.url.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
            guard values?.isRegularFile == true else { return total + PluginCache.allocatedBytes(in: entry.url) }
            return total + Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
    }

    /// The viewer cleared them, and the ones in use go when the app next opens.
    var isPending: Bool { defaults.bool(forKey: Self.pendingKey) }

    /// What the plugin profiles (sign-ins and settings) take. Walks folders: call it off the main actor.
    func profileBytes() -> Int64 { profileFolders().reduce(0) { $0 + PluginCache.allocatedBytes(in: $1) } }

    /// The viewer asked to clear the profiles too, and they go when the app next opens.
    var profilesPending: Bool { defaults.bool(forKey: Self.profilesPendingKey) }

    /// Schedules every profile folder for removal at the next launch. Music scripts are not profiles and stay:
    /// one imported from a file has nowhere to come back from.
    func clearProfiles() { defaults.set(true, forKey: Self.profilesPendingKey) }

    /// The viewer changed their mind before the app opened again.
    func keepProfiles() { defaults.set(false, forKey: Self.profilesPendingKey) }

    /// Every folder holding a plugin's own sign-ins and settings, in either home: a source's `profile`, a
    /// runtime's `profile`, the Node and Python hosts' `Profiles` children, and what a Python source wrote beside its
    /// script, which `clear` keeps for the same reason.
    private func profileFolders() -> [URL] {
        homes.flatMap { home -> [URL] in
            let plugins = home.appendingPathComponent("EmbeddedPlugins", isDirectory: true)
            var folders = Self.children(plugins).filter { !Self.isSession($0.lastPathComponent) && !["Jars", "Converted", "Runtimes", "Cleared"].contains($0.lastPathComponent) }
                .map { $0.appendingPathComponent("profile", isDirectory: true) }
            folders += Self.children(plugins.appendingPathComponent("Runtimes"))
                .map { $0.appendingPathComponent("profile", isDirectory: true) }
            for host in ["EmbeddedNode", "EmbeddedPython"] {
                folders += Self.children(home.appendingPathComponent(host + "/Profiles", isDirectory: true))
            }
            folders += Self.children(home.appendingPathComponent("EmbeddedPython/Scripts")).filter { !Self.isHostScript($0.lastPathComponent) }
            return folders.filter { FileManager.default.fileExists(atPath: $0.path) }
        }
    }

    func clear() {
        lock.withLock {
            launched = true
            removeLocked()
        }
        emptyTrash()
    }

    private struct Entry {
        let url: URL
        let inUse: Bool
    }

    private func removeLocked() {
        let entries = self.entries()
        // Its archives have to be prepared ahead of time again.
        PluginConversionAhead.forgetDone(in: defaults)
        move(entries.filter { !$0.inUse }.map(\.url))
        // Their session and runtime folders, once empty (rmdir refuses one that still has a profile). Not Jars and the
        // like: a request may be about to write there.
        for folder in Set(entries.filter { !$0.inUse }.map { $0.url.deletingLastPathComponent() })
        where !["Jars", "Converted", "Bundles", "Scripts", "Sessions"].contains(folder.lastPathComponent) { rmdir(folder.path) }
        defaults.set(entries.contains(where: \.inUse), forKey: Self.pendingKey)
    }

    /// Moves files and folders to the trash of their home: one step however many classes a folder holds, so nothing
    /// waits on the lock for long.
    private func move(_ urls: [URL]) {
        for home in homes {
            let mine = urls.filter { $0.path.hasPrefix(home.path + "/") }
            guard !mine.isEmpty else { continue }
            let trash = Self.trash(home).appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            for (index, url) in mine.enumerated() { try? FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(String(index))) }
        }
    }

    private func emptyTrash() {
        for home in homes { try? FileManager.default.removeItem(at: Self.trash(home)) }
    }

    private static func trash(_ home: URL) -> URL { home.appendingPathComponent("EmbeddedPlugins/Cleared", isDirectory: true) }

    private func entries() -> [Entry] {
        homes.flatMap { home -> [Entry] in
            let plugins = home.appendingPathComponent("EmbeddedPlugins", isDirectory: true)
            func isUsed(_ name: String) -> Bool { used.contains(where: name.contains) }
            let archives = Self.children(plugins.appendingPathComponent("Jars"))
            let known = Set(archives.map { String($0.lastPathComponent.prefix(64)) })
            var entries = archives.map { Entry(url: $0, inUse: isUsed($0.lastPathComponent)) }
            // A plugin may load further archives of its own, converted under their own digest: whose they are isn't
            // known, so they count as in use once any plugin runs.
            entries += Self.children(plugins.appendingPathComponent("Converted")).map {
                let name = $0.lastPathComponent
                return Entry(url: $0, inUse: isUsed(name) || !known.contains(String(name.prefix(64))) && !used.isEmpty)
            }
            let folders = Self.children(plugins.appendingPathComponent("Runtimes")) + Self.children(plugins).filter { Self.isSession($0.lastPathComponent) }
            for folder in folders {
                let inUse = isUsed(folder.lastPathComponent)
                entries += Self.children(folder).filter { $0.lastPathComponent != "profile" }.map { Entry(url: $0, inUse: inUse) }
            }
            entries += Self.children(home.appendingPathComponent("EmbeddedNode/Bundles")).map { Entry(url: $0, inUse: isUsed($0.lastPathComponent)) }
            // A Python source's script and its session folder are named by the script's digest, and an update leaves
            // the version before it behind the same way. Its profile, beside them, always stays.
            let python = home.appendingPathComponent("EmbeddedPython", isDirectory: true)
            // Only what the host itself named: a file a source wrote beside its script may be its sign-in.
            entries += (Self.children(python.appendingPathComponent("Scripts")).filter { Self.isHostScript($0.lastPathComponent) }
                + Self.children(python.appendingPathComponent("Sessions")).filter { Self.isSession($0.lastPathComponent) })
                .map { Entry(url: $0, inUse: isUsed($0.lastPathComponent)) }
            return entries
        }
    }

    /// `<source>-<archive digest>` (`EmbeddedJarHost.request`, `TachiyomiHost`). A source's profile folder is named by
    /// its key alone.
    static func isSession(_ name: String) -> Bool {
        name.wholeMatch(of: /([0-9a-f]{64}|tachiyomi-probe)-[0-9a-f]{64}/) != nil
    }

    /// A script the Python host itself saved, named by its digest.
    private static func isHostScript(_ name: String) -> Bool { name.wholeMatch(of: /[0-9a-f]{64}\.py/) != nil }

    private static func children(_ folder: URL) -> [URL] {
        // By name: the URLs the system lists may spell the folder another way (/private/var for /var), and `move`
        // finds a file's home by its path.
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { folder.appendingPathComponent($0) }
    }
}
