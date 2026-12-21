import Foundation
@testable import TVCore

/// iCloud key-value storage in memory, shared by the devices of a test.
@MainActor final class SourceSyncCloud: CloudValueStore {
    var values: [String: Data] = [:]
    var dictionaryRepresentation: [String: Any] { values }
    func data(forKey key: String) -> Data? { values[key] }
    func set(_ data: Data?, forKey key: String) { values[key] = data }
    func synchronize() -> Bool { true }
}

/// One device with every kind `Store.setUpSourceSync` syncs, each in its own folder and defaults, registered the way the app
/// registers them. The comic and book shelves are plain lists here; the app keeps them in MangaStore and NovelStore.
@MainActor final class SourceSyncDevice {
    let folder = FileManager.default.temporaryDirectory.appending(path: "source-sync-" + UUID().uuidString, directoryHint: .isDirectory)
    let suite = "source-sync." + UUID().uuidString
    let lx: LXSourceLibrary
    let extensions: MusicExtensionLibrary
    /// The extensions' Allow answers (#7304), in this device's defaults.
    let access: MusicExtensionAccess
    let manga: MangaSources
    let novels: NovelSources
    let plugins: LivePlugins
    var favorites: [MangaLibrary.Favorite] = []
    var history: [MangaLibrary.Progress] = []
    var shelf: [NovelLibrary.ShelfBook] = []
    let sync: CloudSync

    init(_ cloud: SourceSyncCloud) {
        let defaults = UserDefaults(suiteName: suite)!
        lx = LXSourceLibrary(folder: folder.appending(path: "LX"), defaults: defaults)
        extensions = MusicExtensionLibrary(folder: folder.appending(path: "Extensions"), defaults: defaults)
        access = MusicExtensionAccess(defaults: UserDefaults(suiteName: suite + ".access")!, ask: { _ in nil }, loadVariables: { [] }, loadCookies: { [] })
        manga = MangaSources(root: folder.appending(path: "Manga"))
        novels = NovelSources(root: folder.appending(path: "Novels"))
        plugins = LivePlugins(defaults: defaults, folder: folder.appending(path: "LivePlugins"))
        sync = CloudSync(cloud: cloud, directory: folder.appending(path: "icloud-sync"), defaults: defaults)
        let lx = lx, extensions = extensions, manga = manga, novels = novels, plugins = plugins, access = access
        sync.register("musicSources", current: { lx.syncValues }, apply: { lx.adopt($0) })
        sync.register("musicExtensions", current: { extensions.syncValues }, apply: { extensions.adopt($0) })
        sync.register("musicExtensionAccess", current: { extensions.accessSyncValues(access) }, apply: { extensions.adoptAccess($0, access: access) })
        sync.register("mangaRepositories", current: { manga.syncRepositories }, apply: { manga.adoptRepositories($0) })
        sync.register("mangaSources", current: { manga.syncValues }, apply: { manga.adopt($0) })
        sync.register("novelLists", current: { novels.syncLists }, apply: { novels.adoptLists($0, downloads: false) })
        sync.register("novelSwitches", current: { novels.syncSwitches }, apply: { novels.adoptSwitches($0) })
        sync.register("livePluginSources", current: { plugins.syncSources }, apply: { plugins.adoptSources($0) })
        sync.register("livePlugins", current: { plugins.syncInstalled }, apply: { plugins.adoptInstalled($0) })
        sync.register("mangaFavorites", current: { [unowned self] in MangaLibrary.syncValues(favorites) },
                      apply: { [unowned self] in favorites = MangaLibrary.adopt($0, into: favorites) })
        sync.register("mangaHistory", modifiedAt: { $0.updated }, current: { [unowned self] in MangaLibrary.syncValues(history) },
                      apply: { [unowned self] in history = MangaLibrary.adopt($0, into: history) })
        sync.register("novelShelf", movedAt: { $0.updated }, combining: NovelLibrary.combining,
                      current: { [unowned self] in NovelLibrary.syncValues(shelf) },
                      apply: { [unowned self] in shelf = NovelLibrary.adopt($0, into: shelf).shelf })
    }

    func clean() {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removePersistentDomain(forName: suite)
        UserDefaults.standard.removePersistentDomain(forName: suite + ".access")
    }

    // MARK: Adding things as the app does, without running scripts or downloading

    @discardableResult func addLX(_ name: String, origin: String? = nil, script: String? = nil, keepsChecksum: Bool = true) -> LXSource {
        var source = LXSource(info: LXSourceInfo(name: name, version: "1.0"), sources: ["kw": ["128k", "320k"], "tx": ["128k"]],
                              origin: origin.flatMap(URL.init(string:)))
        if let script {
            if keepsChecksum { source.checksum = PluginChecksum.sha256(Data(script.utf8)) }
            write(script, to: lx.file(source.id))
        }
        lx.update { $0.append(source) }
        return source
    }

    @discardableResult func addExtension(_ name: String, origin: String? = nil, script: String? = nil) -> MusicExtension {
        var item = MusicExtension(name: name, version: "2", functions: ["getConfig", "search", "getSongInfo"], origin: origin.flatMap(URL.init(string:)))
        if let script {
            item.checksum = PluginChecksum.sha256(Data(script.utf8))
            write(script, to: extensions.file(item.id))
        }
        extensions.update { $0.append(item) }
        return item
    }

    func installComic(_ key: String, version: String = "1.0.0", origin: String? = nil, code: String? = nil) {
        if let code { write(code, to: manga.file(key)) }
        let source = MangaInstalledSource(key: key, name: key + " 漫画", version: version, origin: origin.flatMap(URL.init(string:)), installed: Date(),
                                          revision: code.map { PluginChecksum.sha256(Data($0.utf8)) } ?? "")
        manga.lock.withLock {
            if let index = manga.list.firstIndex(where: { $0.key == key }) { manga.list[index] = source } else { manga.list.append(source) }
            manga.save()
        }
    }

    func installPlugin(_ id: String, version: String = "1.0.0", sha: String = "aa", source: String = "https://plugins.example.com/index.json") {
        let plugin = LivePlugins.Installed(pluginId: id, version: version, name: id + " 直播", summary: "直播平台", sha256: sha,
                                           zipURLs: [URL(string: "https://plugins.example.com/\(id)-\(version).zip")!], source: URL(string: source),
                                           icon: "icon.png", tint: "#FF5500", requiresLogin: false, installedAt: Date())
        plugins.update { saved in
            if let index = saved.installed.firstIndex(where: { $0.pluginId == id }) { saved.installed[index] = plugin } else { saved.installed.append(plugin) }
        }
    }

    func write(_ text: String, to file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: file)
    }
}

/// Text like an obfuscated script, which compresses about as badly as the real ones: the same seed gives the same text.
func obfuscatedScript(bytes: Int, seed: UInt64 = 1) -> String {
    var state = seed &* 6364136223846793005 &+ 1442695040888963407
    let alphabet = Array("abcdef0123456789_$\\x")
    var text = "/*!\n * @name 测试源\n * @version 1.0\n */\nvar _0x"
    text.reserveCapacity(bytes)
    while text.utf8.count < bytes {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        text.append(alphabet[Int(state >> 33) % alphabet.count])
        if state % 97 == 0 { text.append("('\\x") }
    }
    return text
}
