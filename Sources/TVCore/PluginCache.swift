import Foundation

/// What Settings › Local Cache › Plugin Cache measures and clears (#4721, #4890): the plugin packages downloaded for the
/// sources (`PluginDownloads`), which download again when a source next needs them; the JavaScript modules downloaded
/// for the script sources (`ScriptModuleCache`), whose stored copies otherwise stand in for five minutes and whose
/// running sessions otherwise keep the code they started with until the app is killed; and on the Mac the session
/// folders plugin processes left behind when the app quit or stopped mid-session (`JarHostSessions`).
///
/// Never cleared, on any platform: a running plugin's session folder; prepared (converted) plugins and their runtimes,
/// which the plugin runtime reads while a source is open and which take minutes to prepare again; plugin profiles, which
/// hold the plugins' own sign-ins and settings (on tvOS they sit in Caches, under EmbeddedPlugins); and music scripts
/// (tvOS keeps them in Caches too, and one imported from a file has nowhere to come back from).
public enum PluginCache {
    /// What clearing would free now. Walks folders: call it off the main actor.
    public static func bytes() async -> Int64 {
        var total = await PluginDownloads.shared.diskBytes()
        total += allocatedBytes(in: ScriptModuleCache.folder)
        #if os(macOS)
        total += JarHostSessions.leftovers().reduce(0) { $0 + allocatedBytes(in: $1) }
        #endif
        return total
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
        return await bytes()
    }

    /// The space the files under `folder` take on disk.
    static func allocatedBytes(in folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        var bytes: Int64 = 0
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })
        while let url = walker?.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            bytes += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return bytes
    }
}
