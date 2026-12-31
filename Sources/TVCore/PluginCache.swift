import Foundation
import os

/// What Settings › Local Cache › Plugin Cache measures and clears (#4721, #4890): the plugin packages downloaded for the
/// sources (`PluginDownloads`), which download again when a source next needs them; the JavaScript modules downloaded
/// for the script sources (`ScriptModuleCache`), whose stored copies otherwise stand in for five minutes and whose
/// running sessions otherwise keep the code they started with until the app is killed; and on the Mac the session
/// folders plugin processes left behind when the app quit or stopped mid-session (`JarHostSessions`).
///
/// Prepared (converted) plugins and their runtimes take minutes to make again, so they are a clear of their own
/// (`clearPrepared`, `PreparedPlugins`).
///
/// Never cleared by those, on any platform: a running plugin's session folder; plugin profiles, which
/// hold the plugins' own sign-ins and settings (on tvOS they sit in Caches, under EmbeddedPlugins); and music scripts
/// (tvOS keeps them in Caches too, and one imported from a file has nowhere to come back from). Profiles have a
/// confirmed clear of their own (`clearProfiles`), taken at the next launch; music scripts still never go.
public enum PluginCache {
    /// One plugin runtime or cache folder counted under Plugins on the storage card (#11494).
    public enum Component: String, CaseIterable, Hashable, Sendable {
        case javaPlugins
        case nodeRuntime
        case pythonRuntime
        case lxMusic
        case musicExtensions
        case downloads
        case scripts
        case jarHost

        /// Folder name under com.tvbox.yingxia.
        var folderName: String {
            switch self {
            case .javaPlugins: "EmbeddedPlugins"
            case .nodeRuntime: "EmbeddedNode"
            case .pythonRuntime: "EmbeddedPython"
            case .lxMusic: "LXSources"
            case .musicExtensions: "MusicExtensions"
            case .downloads: "PluginDownloads"
            case .scripts: "Scripts"
            case .jarHost: "JarHost"
            }
        }

        var searchesApplicationSupport: Bool {
            switch self {
            case .javaPlugins, .nodeRuntime, .pythonRuntime, .lxMusic, .musicExtensions: true
            case .downloads, .scripts, .jarHost: false
            }
        }
    }

    /// Disk usage of one plugin component, sorted largest-first by `breakdown()`.
    public struct BreakdownItem: Identifiable, Hashable, Sendable {
        public let component: Component
        public let bytes: Int64
        public var id: String { component.rawValue }
        public init(component: Component, bytes: Int64) {
            self.component = component
            self.bytes = bytes
        }
    }

    /// Per-component disk usage for all non-empty plugin folders, sorted largest-first. Call off the main actor.
    public static func breakdown() -> [BreakdownItem] {
        let manager = FileManager.default
        let appSupport = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.tvbox.yingxia", isDirectory: true)
        let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.tvbox.yingxia", isDirectory: true)
        return breakdown(applicationSupport: appSupport, caches: caches)
    }

    static func breakdown(applicationSupport: URL, caches: URL) -> [BreakdownItem] {
        Component.allCases.compactMap { component in
            var total = allocatedBytes(in: caches.appendingPathComponent(component.folderName, isDirectory: true))
            if component.searchesApplicationSupport {
                total += allocatedBytes(in: applicationSupport.appendingPathComponent(component.folderName, isDirectory: true))
            }
            return total > 0 ? BreakdownItem(component: component, bytes: total) : nil
        }
        .sorted { $0.bytes > $1.bytes }
    }

    /// What clearing would free now. Walks folders: call it off the main actor.
    public static func bytes() async -> Int64 {
        var total = await PluginDownloads.shared.diskBytes()
        total += allocatedBytes(in: ScriptModuleCache.folder)
        #if os(macOS)
        total += JarHostSessions.leftovers().reduce(0) { $0 + allocatedBytes(in: $1) }
        #endif
        return total
    }

    /// What the plugin folders hold that clearing never touches: plugin profiles and their sign-ins, music scripts, and
    /// a running plugin's session. The storage card counts all of it as Plugins, so without this line its slice and the
    /// clearable figures couldn't be reconciled (#8063): card Plugins = `bytes()` + `preparedBytes()` + this. Walks
    /// folders: call it off the main actor.
    public static func keptBytes() async -> Int64 {
        max(0, roots.reduce(0) { $0 + allocatedBytes(in: $1) } - (await bytes()) - preparedBytes())
    }

    /// What the prepared plugins take. Walks folders: call it off the main actor.
    public static func preparedBytes() -> Int64 { PreparedPlugins.shared.bytes() }

    /// The prepared plugins still there are in use, and go when the app next opens.
    public static var preparedPending: Bool { PreparedPlugins.shared.isPending }

    /// Clears the prepared plugins no runtime has used since the app opened; the others go when it next opens.
    public static func clearPrepared() {
        PreparedPlugins.shared.clear()
        forgetMeasured()
        Diagnostics.shared.record(.info, "jar.cache", "prepared plugins cleared\(preparedPending ? "; the ones in use go at the next launch" : "")")
    }

    /// What the plugin profiles take. Walks folders: call it off the main actor.
    public static func profileBytes() -> Int64 { PreparedPlugins.shared.profileBytes() }

    /// The profiles are to go when the app next opens.
    public static var profilesPending: Bool { PreparedPlugins.shared.profilesPending }

    /// Schedules the plugin profiles (sign-ins and settings) for removal at the next launch, before any plugin
    /// starts. Music scripts stay.
    public static func clearProfiles() {
        PreparedPlugins.shared.clearProfiles()
        Diagnostics.shared.record(.info, "jar.cache", "plugin profiles clear at the next launch")
    }

    /// Calls off `clearProfiles` while the app hasn't opened again.
    public static func keepProfiles() {
        PreparedPlugins.shared.keepProfiles()
        Diagnostics.shared.record(.info, "jar.cache", "plugin profiles kept after all")
    }

    /// Finishes a `clearPrepared` that waited for the app to open again. Call it off the main actor.
    public static func finishClearing() { PreparedPlugins.shared.launch(); forgetMeasured() }

    /// Every folder the storage card counts as Plugins, in both homes a platform may keep them in (Application
    /// Support, or Caches where that is all tvOS allows; a folder that doesn't exist measures zero).
    private static var roots: [URL] {
        let manager = FileManager.default
        let names = ["EmbeddedPlugins", "EmbeddedNode", "EmbeddedPython", "LXSources", "MusicExtensions"]
        var roots = [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory].flatMap { directory in
            names.map { manager.urls(for: directory, in: .userDomainMask)[0]
                .appendingPathComponent("com.tvbox.yingxia/" + $0, isDirectory: true) }
        }
        let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        roots += ["JarHost", "PluginDownloads", "Scripts"].map {
            caches.appendingPathComponent("com.tvbox.yingxia/" + $0, isDirectory: true)
        }
        return roots
    }

    /// Clears it; returns what is left to clear (a session that ended meanwhile, a package that just came down).
    /// Idle JavaScript sessions close first, so no source keeps running code whose stored copy is gone; one still
    /// answering a call finishes it and is not handed out again (`ScriptRuntime.forgetAll`).
    @discardableResult public static func clear() async -> Int64 {
        await ScriptRuntime.shared.forgetAll()
        ScriptModuleCache.clear()
        await PluginDownloads.shared.clearDisk()
        #if os(macOS)
        JarHostSessions.removeLeftovers()
        #endif
        Diagnostics.shared.record(.info, "jar.cache", "plugin cache cleared")
        forgetMeasured()
        return await bytes()
    }

    /// Folder sizes just measured, by path. One visit to Local Cache measured the same folders again
    /// and again: `bytes()`, then `preparedBytes()`, then `keptBytes()` walking every root and calling
    /// the first two once more, then `profileBytes()` — each a full walk of folders that can hold
    /// thousands of converted class files. A size this fresh is reused; the clears above forget the
    /// cache, so a figure read back after clearing is measured, not remembered.
    private static let measured = OSAllocatedUnfairLock<[String: (bytes: Int64, at: Date)]>(initialState: [:])
    private static let cacheLifetime: TimeInterval = 30

    private static func forgetMeasured() { measured.withLock { $0.removeAll() } }

    /// The space the files under `folder` take on disk.
    static func allocatedBytes(in folder: URL) -> Int64 {
        if let hit = measured.withLock({ $0[folder.path] }), Date().timeIntervalSince(hit.at) < cacheLifetime {
            return hit.bytes
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        var bytes: Int64 = 0
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })
        while let url = walker?.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            bytes += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        let total = bytes
        measured.withLock { $0[folder.path] = (total, Date()) }
        return bytes
    }
}
