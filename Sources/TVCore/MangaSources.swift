import Compression
import CryptoKit
import Foundation

/// A source listed by a Venera repository (`index.json` of github.com/venera-app/venera-configs or a copy).
public struct MangaRepositoryEntry: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var key: String?
    public var address: URL
    public var version: String
    public var description: String
    /// False for a Tachiyomi/Mihon extension with no JAR build: listed so the viewer can see
    /// what a repository holds, but only the JAR runs in Yingxia's plugin runtime, not the APK.
    public var installable: Bool = true
    /// The languages its sources read in, as a Tachiyomi/Mihon index names them ("en", "zh",
    /// "all" for one that reads in many); empty when the list doesn't say, as a Venera list doesn't.
    /// The repository page's language filter reads this (#8387); `description` only spells it out.
    public var languages: [String] = []
    /// The extension's own icon, as a Tachiyomi/Mihon index names it (`iconUrl`, #10807); nil when the
    /// list doesn't say, as a Venera list doesn't. The repository page draws it beside the name.
    public var icon: URL?
    var repository: URL?
    public var id: String { key ?? address.absoluteString }

    init(name: String, key: String? = nil, address: URL, version: String, description: String,
         installable: Bool = true, languages: [String] = [], icon: URL? = nil, repository: URL? = nil) {
        self.name = name; self.key = key; self.address = address; self.version = version
        self.description = description; self.installable = installable; self.languages = languages
        self.icon = icon; self.repository = repository
    }

    private enum CodingKeys: String, CodingKey { case name, key, address, version, description, installable, languages, icon, repository }
    /// Entries saved before the language filter (#8387) have no languages; they read as none.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        key = try values.decodeIfPresent(String.self, forKey: .key)
        address = try values.decode(URL.self, forKey: .address)
        version = try values.decode(String.self, forKey: .version)
        description = try values.decode(String.self, forKey: .description)
        installable = try values.decodeIfPresent(Bool.self, forKey: .installable) ?? true
        languages = try values.decodeIfPresent([String].self, forKey: .languages) ?? []
        // Entries saved before the icon was read (#10807) have none; they read as none.
        icon = try values.decodeIfPresent(URL.self, forKey: .icon)
        repository = try values.decodeIfPresent(URL.self, forKey: .repository)
    }
}

/// A source the viewer installed.
public struct MangaInstalledSource: Codable, Hashable, Sendable, Identifiable {
    public var key: String
    public var name: String
    public var version: String
    /// Where its script came from, for updates; nil when pasted or imported.
    public var origin: URL?
    public var installed: Date
    /// The last successful check, on this profile. Old records use the installation date.
    var checked: Date?
    var repository: URL?
    /// The script's checksum: a changed script restarts the source's runtime.
    public var revision: String
    /// `"py"` for a TVBox Python spider read as a comic source (`ComicPythonSource`);
    /// `"file"` for one comic file added by address or from a file (ZIP, CBZ, RAR, CBR, 7z,
    /// CB7 or EPUB), kept as it came and read through the comic archive reader; its key is
    /// `file.<hash>.<extension>`, so the file's own name is the key.
    /// `"tachiyomi"` for a source inside a Tachiyomi/Mihon extension (`TachiyomiSource`), kept
    /// as its extension's `.jar`; `"komga"` for a Komga server (`KomgaSource`), whose address
    /// is the origin and whose account is kept per profile and server; nil for a Venera
    /// script, as every source installed before the other kinds were read was. A Tachiyomi
    /// source's key is `<packageName>#<sourceId>`: one entry per source, an extension may
    /// hold several, sharing the one archive.
    public var kind: String? = nil
    public var isPython: Bool { kind == "py" }
    public var isTachiyomi: Bool { kind == "tachiyomi" }
    public var isKomga: Bool { kind == "komga" }
    public var isFile: Bool { kind == "file" }
    public var id: String { key }
    var updateKey: String { isTachiyomi ? MangaSources.packageName(of: key) : key }
}

/// A comic source list the viewer subscribed to, with the name they gave it (#3501), as a book source
/// list keeps its name (#1099). On disk a nameless one stays the bare address older builds wrote, so
/// their files — and backups — still read, and a downgrade loses only the names.
public struct MangaRepository: Codable, Hashable, Sendable, Identifiable {
    public var address: URL
    public var name: String?
    public var id: URL { address }

    public init(address: URL, name: String? = nil) { self.address = address; self.name = name }

    private enum CodingKeys: String, CodingKey { case address, name }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let address = try? single.decode(URL.self) {
            self.init(address: address)
            return
        }
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(address: try box.decode(URL.self, forKey: .address),
                  name: try box.decodeIfPresent(String.self, forKey: .name))
    }

    public func encode(to encoder: Encoder) throws {
        guard let name else {
            var single = encoder.singleValueContainer()
            try single.encode(address)
            return
        }
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(address, forKey: .address)
        try box.encode(name, forKey: .name)
    }
}

/// Installed Venera comic sources and the repositories they come from, kept in Application Support.
///
/// Each profile has its own (#7700, #7714): `shared` is the open profile's, and `open(root:)` moves it to another
/// profile's folder when the profile changes (`MangaProfileStorage`). The main profile's stay where they always were.
public final class MangaSources: @unchecked Sendable {
    public static let shared = MangaSources()
    /// Venera's own repository, which the Add Repository page offers (never added on its own).
    public static let veneraRepository = URL(string: "https://cdn.jsdelivr.net/gh/venera-app/venera-configs@main/index.json")!

    /// Posted on the main queue after sources or repositories change, here or from iCloud sync.
    public static let changed = Notification.Name("MangaSourcesChanged")

    let lock = NSLock()
    var list: [MangaInstalledSource]
    var repositoryList: [MangaRepository]
    /// Apart from `lock`: `save()` reads it while holding that one.
    private let rootLock = NSLock()
    private var openRoot: URL
    /// The open profile's comic folder (`MangaProfileStorage.root`).
    public var root: URL { rootLock.withLock { openRoot } }
    var folder: URL { root.appendingPathComponent("Sources", isDirectory: true) }
    private var listFile: URL { root.appendingPathComponent("sources.json") }
    private var repositoriesFile: URL { root.appendingPathComponent("repositories.json") }

    /// `root` is a profile's comic folder (`MangaProfileStorage.root`); tests pass their own.
    public init(root: URL = MangaLibrary.root) {
        openRoot = root
        list = Self.savedSources(in: root, settingAsideDamaged: true)
        repositoryList = Self.savedRepositories(in: root, settingAsideDamaged: true)
    }

    /// The sources a comic folder lists, as `save()` wrote them.
    static func savedSources(in root: URL, settingAsideDamaged: Bool = false) -> [MangaInstalledSource] {
        saved([MangaInstalledSource].self, in: root.appendingPathComponent("sources.json"), kind: "mangaSources", settingAsideDamaged: settingAsideDamaged) ?? []
    }

    static func savedRepositories(in root: URL, settingAsideDamaged: Bool = false) -> [MangaRepository] {
        saved([MangaRepository].self, in: root.appendingPathComponent("repositories.json"), kind: "mangaRepositories", settingAsideDamaged: settingAsideDamaged) ?? []
    }

    /// A list this build can't decode — truncated by a crash, or written by a newer build — is set aside
    /// (`DamagedFile`) when this profile opens, instead of reading as empty and being overwritten whole by
    /// the next save. Read-only lookups of another profile's lists rename nothing.
    private static func saved<Value: Decodable>(_ value: Value.Type, in file: URL, kind: String, settingAsideDamaged: Bool) -> Value? {
        if settingAsideDamaged { return DamagedFile.list(value, from: file, kind: kind) }
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(value, from: $0) }
    }

    /// Shows another profile's sources and source lists from now on (#7700): what this one installed stays in its own
    /// folder, so a source added in one profile is never listed in another.
    public func open(root: URL) {
        guard root.standardizedFileURL != self.root.standardizedFileURL else { return }
        let sources = Self.savedSources(in: root, settingAsideDamaged: true), repositories = Self.savedRepositories(in: root, settingAsideDamaged: true)
        lock.withLock {
            rootLock.withLock { openRoot = root }
            list = sources
            repositoryList = repositories
        }
        // A Komga account is the profile's own, so what its server answered the last
        // profile — series, details, page lists — is not kept for this one.
        Task {
            await MangaRuntime.shared.forgetKomga()
            // Cover headers asked for under the last profile, answered or still
            // pending, carry its account: none of them is this profile's to use.
            await MangaImages.shared.forgetThumbnailRequests()
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    /// Which profile a comic folder belongs to: the main profile's folder is
    /// `MangaLibrary.root`, every other profile's is `<profile id>/Manga`
    /// (`MangaProfileStorage`), so the id is the folder above `Manga`. A folder of
    /// neither shape (a test's own) is named by its whole path.
    static func profileScope(root: URL) -> String {
        let root = root.standardizedFileURL
        if root == MangaLibrary.root.standardizedFileURL { return Profile.mainID }
        let parts = root.pathComponents
        if parts.last == "Manga", parts.count >= 2 { return parts[parts.count - 2] }
        return root.path
    }

    /// Every profile's comic folder (`MangaProfileStorage.root`). A source's own data (its settings and sign-in,
    /// `MangaSourceData`) is kept by its key for the whole device, so removing the source from one profile leaves that
    /// data while another profile still has the source (#7700). Set by the app; tests and the probe have one profile.
    @MainActor public static var profileRoots: @MainActor () -> [URL] = { [] }

    /// Whether a profile other than this list's has the source installed.
    @MainActor func installedElsewhere(_ key: String) -> Bool {
        let mine = root.standardizedFileURL
        return Self.profileRoots().contains { other in
            other.standardizedFileURL != mine && Self.savedSources(in: other).contains { $0.key == key }
        }
    }

    /// Drops a removed source's own data unless another profile still has the source.
    @MainActor func forgetData(_ key: String) {
        guard !installedElsewhere(key) else { return }
        MangaSourceData.shared.remove(key)
    }

    public var installed: [MangaInstalledSource] { lock.withLock { list } }
    public var repositories: [URL] { lock.withLock { repositoryList.map(\.address) } }
    /// The repositories with the names the viewer gave them (#3501).
    public var namedRepositories: [MangaRepository] { lock.withLock { repositoryList } }
    public func repositoryName(_ url: URL) -> String? {
        lock.withLock { repositoryList.first { $0.address == url }?.name }
    }
    public func installed(_ key: String) -> MangaInstalledSource? { lock.withLock { list.first { $0.key == key } } }

    func code(_ key: String) throws -> String {
        // A Tachiyomi source's archive is no script: it is never read as one.
        let kind = installed(key)?.kind
        return try String(contentsOf: file(key, kind: kind == "tachiyomi" || kind == "file" ? nil : kind), encoding: .utf8)
    }

    func file(_ key: String) -> URL { file(key, kind: installed(key)?.kind) }

    func file(_ key: String, kind: String?) -> URL {
        // An extension's sources share its archive, named for the package they came from.
        if kind == "tachiyomi" { return folder.appendingPathComponent(Self.packageName(of: key) + ".jar") }
        // A comic file's key already ends in its extension.
        if kind == "file" { return folder.appendingPathComponent(key) }
        return folder.appendingPathComponent(key + (kind == "py" ? ".py" : ".js"))
    }

    /// The extension package a Tachiyomi source's key names, before its `#`.
    static func packageName(of key: String) -> String {
        key.split(separator: "#", maxSplits: 1).first.map(String.init) ?? key
    }

    /// The first installed source of an extension package, for a repository entry, which
    /// names the package rather than any one of its sources.
    public func installedExtension(_ packageName: String) -> MangaInstalledSource? {
        lock.withLock { list.first { $0.isTachiyomi && Self.packageName(of: $0.key) == packageName } }
    }

    /// The source's script, downloaded again from where it came from when this device has none: a source another
    /// device installed arrives through iCloud sync as its name and address only.
    func fetchedCode(_ key: String) async throws -> String {
        if let code = try? code(key) { return code }
        guard let origin = installed(key)?.origin else { return try code(key) }
        let (data, _) = try await HTTPClient().get(origin)
        // Kept as the script, a web page would be all this device ever ran for the source.
        try PluginDownloads.refuseWebPageScript(data)
        let code = String(decoding: data, as: UTF8.self)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: file(key), options: .atomic)
        lock.withLock {
            if let index = list.firstIndex(where: { $0.key == key }) { list[index].revision = PluginChecksum.sha256(data); save() }
        }
        return code
    }

    /// A Tachiyomi source's archive, downloaded again from where it came from when this device
    /// has none, as a script is (`fetchedCode`): a source another device installed arrives
    /// through iCloud sync as its name and address only. The extension's other sources share
    /// the archive, so their revisions move with it.
    func fetchedData(_ key: String) async throws -> Data {
        if let data = try? Data(contentsOf: file(key)) { return data }
        guard let origin = installed(key)?.origin else { return try Data(contentsOf: file(key)) }
        let (data, _) = try await HTTPClient().get(origin)
        try EmbeddedJarHost.refuseNonArchive(data)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: file(key), options: .atomic)
        let packageName = Self.packageName(of: key)
        lock.withLock {
            for index in list.indices where list[index].isTachiyomi && Self.packageName(of: list[index].key) == packageName {
                list[index].revision = PluginChecksum.sha256(data)
            }
            save()
        }
        return data
    }

    /// A comic file's kept copy, downloaded again from where it came from when this device
    /// has none, as an extension's archive is (`fetchedData`): a file another device added
    /// by address arrives through iCloud sync as its name and address only. A file added
    /// from this device has no address, so its copy is the only one.
    func fetchedFile(_ key: String) async throws -> URL {
        let profile = root
        let kept = file(key, kind: "file")
        if FileManager.default.fileExists(atPath: kept.path) { return kept }
        guard let origin = installed(key)?.origin else {
            throw TVError.unsupported(L10n.text("This comic file is no longer on this device. Add it again from its file or address."))
        }
        // Streamed to a staging file and verified there, as an install is: a damaged download
        // is refused and leaves no kept copy behind to fail on the comic's page instead.
        let staged = try stagingFile()
        defer { try? FileManager.default.removeItem(at: staged) }
        let downloaded = try await HTTPClient().download(origin, to: staged, limit: 512_000_000)
        try await ComicFiles.verifyReadable(staged, name: kept.lastPathComponent)
        // Folders a copy kept here before derived, at this copy's size: they are keyed by
        // location and size, so this copy must not be read through them.
        var stale: [URL] = []
        if let source = installed(key) {
            stale = await ComicFiles.derivedCacheFolders(ComicFiles.fileLocation(source), file: staged)
        }
        try lock.withLock {
            if profile != root { throw CancellationError() }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: kept.path) {
                try FileManager.default.moveItem(at: staged, to: kept)
            }
            if let index = list.firstIndex(where: { $0.key == key }) { list[index].revision = downloaded.sha256; save() }
        }
        if let source = installed(key) {
            await ComicFiles.forgetFileCaches(source, sizes: [downloaded.bytes], folders: stale)
        }
        return kept
    }

    /// Writes the lists; callers hold `lock`.
    func save() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(list) { try? data.write(to: listFile, options: .atomic) }
        if let data = try? JSONEncoder().encode(repositoryList) { try? data.write(to: repositoriesFile, options: .atomic) }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }

    // MARK: Repositories

    /// Adds a repository, or renames the one already there when `name` gives another; added again
    /// without a name, it keeps the name the viewer gave it, as a book source list does (#3501, #1099).
    public func addRepository(_ url: URL, name: String? = nil) {
        _ = addRepository(url, name: name, profile: root)
    }

    func addRepository(_ url: URL, name: String? = nil, profile: URL) -> Bool {
        lock.withLock {
            guard profile == root else { return false }
            let key = SubscriptionAddress.canonicalKey(url)
            if let index = repositoryList.firstIndex(where: {
                SubscriptionAddress.canonicalKey($0.address) == key
            }) {
                guard let cleaned = Self.cleaned(name), repositoryList[index].name != cleaned else { return true }
                repositoryList[index].name = cleaned
            } else {
                repositoryList.append(MangaRepository(address: url, name: Self.cleaned(name)))
            }
            save()
            return true
        }
    }
    public func removeRepository(_ url: URL) {
        lock.withLock { repositoryList.removeAll { $0.address == url }; save() }
    }

    private static func cleaned(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// How many sources a comic source list holds, or nil when the data isn't one: a JSON array whose
    /// items name a script (`fileName` or a `.js`/`.py` url) and a `key`.
    public static func listedCount(_ data: Data) -> Int? {
        if let extensions = TachiyomiRepository.extensions(in: data), !extensions.isEmpty { return extensions.count }
        guard let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]], !items.isEmpty else { return nil }
        let scripts = items.filter { item in
            let file = MangaValue.string(item["fileName"]) ?? MangaValue.string(item["filename"])
            let link = MangaValue.string(item["url"])
            return item["key"] != nil && (file?.hasSuffix(".js") == true || file?.hasSuffix(".py") == true
                                          || link?.hasSuffix(".js") == true || link?.hasSuffix(".py") == true)
        }
        return scripts.count * 2 >= items.count ? items.count : nil
    }

    /// The sources a repository lists. Addresses are resolved against the index's own address.
    public func entries(of repository: URL, http: HTTPClient = HTTPClient()) async throws -> [MangaRepositoryEntry] {
        let (data, origin) = try await http.get(repository, fresh: true)
        guard let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            if let extensions = TachiyomiRepository.extensions(in: data) {
                return extensions.map { var entry = $0.entry; entry.repository = repository; return entry }
            }
            throw TVError.unsupported(L10n.text("This address is not a Venera source list."))
        }
        return items.compactMap { item in
            let file = MangaValue.string(item["fileName"]) ?? MangaValue.string(item["filename"])
            let link = MangaValue.string(item["url"])
            guard let address = (link.flatMap { URL(string: $0) }) ?? file.flatMap({ URL(string: $0, relativeTo: origin)?.absoluteURL }) else { return nil }
            return MangaRepositoryEntry(name: MangaValue.string(item["name"]) ?? file ?? "", key: MangaValue.string(item["key"]), address: address,
                                        version: MangaValue.string(item["version"]) ?? "", description: MangaValue.string(item["description"]) ?? "", repository: repository)
        }
    }

    /// A source list's name in Settings: the one the viewer gave it (#3501), else Venera's by name,
    /// any other as a subscription from the same address is named (#11528): several lists on one
    /// host (raw.githubusercontent.com above all) read as that host alone and could not be told apart.
    public static func title(of url: URL) -> String {
        shared.repositoryName(url)
            ?? (url == veneraRepository ? L10n.text("Venera Source List") : SubscriptionEntry(address: url.absoluteString).title)
    }

    /// A repository is fetched once, and a multi-language JAR is checked and installed once.
    /// Older installations recorded only the download URL. Match that URL (or a versioned JAR
    /// from the same host) before trusting a list to replace an installed source.
    public func refreshAll(_ mode: SubscriptionAutoUpdate = .onLaunch, http: HTTPClient = HTTPClient()) async -> [SourceRefresh.Failure] {
        let profile = root
        let due = installed.filter { !$0.isKomga && !$0.isFile && SourceSync.fetchable($0.origin) != nil && mode.isDue(fetched: $0.checked ?? $0.installed) }
        guard !due.isEmpty else { return [] }
        let keys = Set(due.map(\.updateKey))
        var listings: [String: [MangaRepositoryEntry]] = [:]
        var unavailable = Set<URL>()
        var failures: [SourceRefresh.Failure] = []
        for url in repositories where NovelSources.refreshable(url) && due.contains(where: { $0.repository == nil || $0.repository == url }) {
            guard !Task.isCancelled, root == profile else { return [] }
            do {
                for entry in try await entries(of: url, http: http) where entry.installable {
                    if let key = entry.key, keys.contains(key) { listings[key, default: []].append(entry) }
                }
            } catch {
                unavailable.insert(url)
                if let failure = SourceRefresh.failure(.comicSourceList, item: url.absoluteString, name: repositoryName(url) ?? Self.title(of: url), error) {
                    failures.append(failure)
                }
            }
        }
        var checked = Set<String>(), attempted = Set<String>()
        for source in due {
            guard !Task.isCancelled, root == profile else { break }
            let key = source.updateKey
            guard attempted.insert(key).inserted, installed(source.key) == source, let origin = source.origin else { continue }
            let entry = listings[key]?.first {
                guard ($0.address.pathExtension.lowercased() == "jar") == source.isTachiyomi else { return false }
                if let repository = source.repository { return $0.repository == repository }
                return $0.address == origin || (source.isTachiyomi && $0.address.host() == origin.host())
            }
            do {
                if let entry {
                    if hasUpdate(entry) {
                        guard SourceSync.fetchable(entry.address) != nil else { throw TVError.invalidURL }
                        try await install(from: entry.address, entry: entry, replacing: source, http: http)
                    }
                } else if source.repository.map(unavailable.contains) ?? !unavailable.isEmpty {
                    // Its list is reported above, once for all the sources it serves.
                    continue
                } else if source.repository.map(repositories.contains) != true {
                    // A standalone Venera script carries its own version. Python spiders have only their text.
                    // JARs have no comparable version outside their repository.
                    guard !source.isTachiyomi else { continue }
                    try await install(from: origin, replacing: source, http: http)
                }
                checked.insert(key)
            } catch {
                if let failure = SourceRefresh.failure(.comicSource, item: source.key, name: source.name, error) { failures.append(failure) }
            }
        }
        recordChecks(checked, profile: profile)
        return failures
    }

    private func recordChecks(_ keys: Set<String>, profile: URL) {
        lock.withLock {
            guard profile == root, !keys.isEmpty else { return }
            let now = Date()
            for index in list.indices where keys.contains(list[index].updateKey) && list[index].origin != nil {
                list[index].checked = now
            }
            save()
        }
    }

    /// A manual update from the installed row also counts as a check, including an unchanged script.
    public func update(_ source: MangaInstalledSource) async throws {
        // A Komga source's origin is its server, not a script to fetch again.
        guard !source.isKomga, let origin = SourceSync.fetchable(source.origin) else { throw TVError.invalidURL }
        let profile = root
        try await install(from: origin, replacing: source, manual: true)
        recordChecks([source.updateKey], profile: profile)
    }

    // MARK: Sources

    /// Downloads a source and installs it, replacing an installed source with the same key: a
    /// Venera script, a TVBox Python spider, or a Tachiyomi/Mihon extension's JAR, whose sources
    /// each become an entry (the first of them is answered). An APK cannot run here; its
    /// repository's JAR can. A source list's entry names a Python spider, which does not describe
    /// itself: its key, name and version are the entry's, so the list recognises it installed and updated.
    @discardableResult
    public func install(from address: URL, entry: MangaRepositoryEntry? = nil, profile: URL? = nil) async throws -> MangaInstalledSource {
        let current = entry?.key.flatMap { address.pathExtension.lowercased() == "jar" ? installedExtension($0) : installed($0) }
        return try await install(from: address, entry: entry, replacing: current, profile: profile ?? root)
    }

    @discardableResult
    private func install(from address: URL, entry: MangaRepositoryEntry? = nil, replacing current: MangaInstalledSource?,
                         manual: Bool = false, http: HTTPClient = HTTPClient(), profile: URL? = nil) async throws -> MangaInstalledSource {
        let profile = profile ?? root
        guard profile == root else { throw CancellationError() }
        if address.pathExtension.lowercased() == "apk" {
            throw TVError.unsupported(L10n.text("This is a Tachiyomi/Mihon extension package (APK). Yingxia installs the JAR build of an extension; add its repository and install from there, or paste the JAR address."))
        }
        // Fresh: a host serving the script with a long max-age would otherwise lock installs and
        // updates to the cached copy for days, so an updated source never arrives.
        // A comic file runs far past a script's size; it is streamed to a staging file in
        // chunks, up to 512 MB, and never held whole in memory.
        let limit = ComicNames.isComicFile(address.lastPathComponent) ? 512_000_000 : 20_000_000
        let staged = try stagingFile()
        var consumed = false
        defer { if !consumed { try? FileManager.default.removeItem(at: staged) } }
        let downloaded = try await http.download(address, to: staged, fresh: true, limit: limit)
        try Task.checkCancellation()
        let landed = downloaded.landed
        // A comic file's own address (a ZIP, CBZ, RAR, CBR, 7z, CB7 or EPUB direct link,
        // after any redirect): kept as a source of its own and read as a comic, instead of
        // being read as a script and refused. An address that doesn't answer fails above,
        // with the connection's own reason.
        if entry == nil, ComicNames.isComicFile(landed.lastPathComponent) {
            if let current, current.isFile, downloaded.sha256 == current.revision,
               FileManager.default.fileExists(atPath: file(current.key, kind: "file").path) { return current }
            consumed = true
            return try await install(staged: staged, name: landed.lastPathComponent.removingPercentEncoding ?? landed.lastPathComponent,
                                     origin: address, replacing: current,
                                     revision: downloaded.sha256, bytes: downloaded.bytes, profile: profile)
        }
        // Anything else is a script, a list or an extension archive, read whole as before;
        // an address that promised a comic file and landed elsewhere is held to a script's size.
        guard downloaded.bytes <= 20_000_000 else {
            throw TVError.unsupported(L10n.text("The file is larger than %lld MB.", 20))
        }
        let data = try Data(contentsOf: staged)
        // A source list's address pasted here (a Tachiyomi repository's `index.pb`/`index.json`,
        // a Venera `index.json`) is not one source: add it as a list, where its sources are
        // chosen, instead of failing to read the index as a script.
        if entry == nil, current == nil, let count = Self.listedCount(data) {
            guard addRepository(address, profile: profile) else { throw CancellationError() }
            throw TVError.unsupported(L10n.text("This address is a comic source list (%lld sources), not one source. It was added under Install From — choose the sources to install there.", count))
        }
        if let current, entry == nil, PluginChecksum.sha256(data) == current.revision { return current }
        if address.pathExtension.lowercased() == "jar" {
            return try await install(data: data, entry: entry, origin: address, replacing: current, profile: profile)
        }
        try PluginDownloads.refuseWebPageScript(data)
        return try await install(code: String(decoding: data, as: UTF8.self), origin: address, entry: entry, replacing: current, manual: manual, profile: profile)
    }

    /// Installs a Tachiyomi/Mihon extension archive already downloaded, as a repository entry
    /// names it. The host is asked which sources the archive holds before anything is kept, so
    /// an archive with none Yingxia can run installs nothing.
    @discardableResult
    public func install(data: Data, entry: MangaRepositoryEntry?) async throws -> MangaInstalledSource {
        try await install(data: data, entry: entry, origin: entry?.address)
    }

    @discardableResult
    func install(data: Data, entry: MangaRepositoryEntry?, origin: URL?, replacing current: MangaInstalledSource? = nil, profile: URL? = nil) async throws -> MangaInstalledSource {
        let probed = try await PluginQueue.retrying { try await TachiyomiHost.probe(data: data) }
        guard let packageName = probed.first?.packageName else {
            throw TVError.unsupported(L10n.text("This Tachiyomi/Mihon extension has no sources Yingxia can run."))
        }
        let infos = probed.filter { $0.packageName == packageName }
        if let current, !current.isTachiyomi || Self.packageName(of: current.key) != packageName { throw TVError.invalidConfiguration }
        let revision = PluginChecksum.sha256(data)
        let sources = infos.map { info in
            MangaInstalledSource(key: info.key,
                                 name: infos.count > 1 && !info.lang.isEmpty ? "\(info.name) (\(info.lang))" : info.name,
                                 version: entry?.version ?? current?.version ?? "", origin: origin, installed: Date(),
                                 repository: entry?.repository ?? current?.repository, revision: revision, kind: "tachiyomi")
        }
        var stale: [String] = []
        try lock.withLock {
            try Task.checkCancellation()
            if let profile, profile != root { throw CancellationError() }
            if let current, !list.contains(current) { throw CancellationError() }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(packageName + ".jar"), options: .atomic)
            // A source the new archive no longer holds goes with the old one.
            let keys = Set(sources.map(\.key))
            stale = list.filter { $0.isTachiyomi && Self.packageName(of: $0.key) == packageName
                && !keys.contains($0.key) }.map(\.key)
            list.removeAll { stale.contains($0.key) }
            for source in sources {
                if let index = list.firstIndex(where: { $0.key == source.key }) { list[index] = source } else { list.append(source) }
            }
            save()
        }
        for key in stale + sources.map(\.key) { await MangaRuntime.shared.reset(key) }
        Diagnostics.shared.record(.info, "manga.install",
                                  "extension=\(packageName) sources=\(sources.count) version=\(entry?.version ?? "")")
        return sources[0]
    }

    /// Installs one comic file (ZIP, CBZ, RAR, CBR, 7z, CB7 or EPUB) as a source of its
    /// own: the file is kept as it came and read through the comic archive reader, its
    /// volumes as chapters and its first page as the cover. It is copied to a staging file
    /// in chunks, however large it is, and opened there before anything is kept, so a file
    /// with no readable page in it installs nothing and says why. Added by address, its key
    /// is the address's, so adding or updating the same address replaces it; added from a
    /// file, its key is the file's own, so the same file twice is one source.
    @discardableResult
    public func install(fileAt file: URL, name: String) async throws -> MangaInstalledSource {
        guard ComicNames.isComicFile(name) else {
            throw TVError.unsupported(L10n.text("This is not a comic file (ZIP, CBZ, RAR, CBR, 7z, CB7 or EPUB)."))
        }
        let profile = root
        let staged = try stagingFile()
        do {
            let copied = try Self.copyChunked(file, to: staged)
            return try await install(staged: staged, name: name, origin: nil, replacing: nil,
                                     revision: copied.sha256, bytes: copied.bytes, profile: profile)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
    }

    /// A staging file beside the kept sources, so replacing a kept copy with it is a rename
    /// on the same volume, never a second copy of a large file.
    func stagingFile() throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        // Left when the app was closed in the middle of one: up to 512 MB each.
        for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(".staging-") {
            let file = folder.appendingPathComponent(name)
            guard let changed = (try? manager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
                  changed.timeIntervalSinceNow < -86_400 else { continue }
            try? manager.removeItem(at: file)
        }
        return folder.appendingPathComponent(".staging-" + UUID().uuidString)
    }

    /// Copies a file chunk by chunk, hashing as it goes: a local comic file is never read whole.
    private static func copyChunked(_ source: URL, to destination: URL) throws -> (bytes: Int64, sha256: String) {
        let reading = try FileHandle(forReadingFrom: source)
        defer { try? reading.close() }
        try? FileManager.default.removeItem(at: destination)
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let writing = try FileHandle(forWritingTo: destination)
        do {
            var hash = SHA256(), total: Int64 = 0
            while let chunk = try reading.read(upToCount: 1 << 20), !chunk.isEmpty {
                try Task.checkCancellation()
                hash.update(data: chunk)
                try writing.write(contentsOf: chunk)
                total += Int64(chunk.count)
            }
            try writing.close()
            return (total, hash.finalize().map { String(format: "%02x", $0) }.joined())
        } catch {
            try? writing.close()
            throw error
        }
    }

    /// Keeps a staged comic file as its source's copy. The staged file is verified first,
    /// on its own bytes and bypassing the old copy's cached index (`ComicFiles.verifyReadable`);
    /// only then does it replace the kept copy, in one rename. A file that fails verification
    /// is removed and the old copy, and the list, are exactly as they were.
    @discardableResult
    func install(staged: URL, name: String, origin: URL?, replacing current: MangaInstalledSource?,
                 revision: String, bytes: Int64, profile: URL? = nil) async throws -> MangaInstalledSource {
        let ext = (name as NSString).pathExtension.lowercased()
        guard ComicNames.archiveExtensions.contains(ext) || ext == "epub" else {
            try? FileManager.default.removeItem(at: staged)
            throw TVError.unsupported(L10n.text("This is not a comic file (ZIP, CBZ, RAR, CBR, 7z, CB7 or EPUB)."))
        }
        if let current, !current.isFile {
            try? FileManager.default.removeItem(at: staged)
            throw TVError.invalidConfiguration
        }
        let seed = origin?.absoluteString ?? revision
        let key = current?.key ?? "file." + String(PluginChecksum.sha256(Data(seed.utf8)).prefix(16)) + "." + ext
        let title = ComicNames.title(name)
        let source = MangaInstalledSource(key: key, name: title.isEmpty ? name : title, version: "",
                                          origin: origin ?? current?.origin, installed: current?.installed ?? Date(),
                                          repository: nil, revision: revision, kind: "file")
        let kept = file(key, kind: "file")
        let replacedSize = (try? kept.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        // The folders either copy derives, named while both are still here: keyed by location
        // and size, a same-size replacement would inherit the old copy's nested and unpacked
        // caches, and the old copy's inner archives are gone once it is replaced.
        let location = ComicFiles.fileLocation(source)
        var derived: [URL] = []
        do {
            try await ComicFiles.verifyReadable(staged, name: name)
            derived = await ComicFiles.derivedCacheFolders(location, file: staged)
            if FileManager.default.fileExists(atPath: kept.path) {
                derived += await ComicFiles.derivedCacheFolders(location, file: kept)
            }
            try lock.withLock {
                try Task.checkCancellation()
                if let profile, profile != root { throw CancellationError() }
                if let current, !list.contains(current) { throw CancellationError() }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: kept.path) {
                    _ = try FileManager.default.replaceItemAt(kept, withItemAt: staged)
                } else {
                    try FileManager.default.moveItem(at: staged, to: kept)
                }
                if let index = list.firstIndex(where: { $0.key == key }) { list[index] = source } else { list.append(source) }
                save()
            }
        } catch {
            try? FileManager.default.removeItem(at: staged)
            // Naming the derived folders may have unpacked the staged copy into some of
            // them; none of them may be read for the copy that stays.
            for folder in derived { try? FileManager.default.removeItem(at: folder) }
            throw error
        }
        // What was read from the old copy must not be read for the new one.
        await ComicFiles.forgetFileCaches(source, sizes: [replacedSize, bytes], folders: derived)
        await MangaRuntime.shared.reset(key)
        Diagnostics.shared.record(.info, "manga.install", "file=\(name) bytes=\(bytes)")
        return source
    }

    @discardableResult
    public func install(code: String, origin: URL?, entry: MangaRepositoryEntry? = nil,
                        fileName: String? = nil) async throws -> MangaInstalledSource {
        try await install(code: code, origin: origin, entry: entry, replacing: nil, manual: false, fileName: fileName)
    }

    private func install(code: String, origin: URL?, entry: MangaRepositoryEntry?,
                         replacing current: MangaInstalledSource?, manual: Bool, profile: URL? = nil,
                         fileName: String? = nil) async throws -> MangaInstalledSource {
        // A Python spider does not describe itself; its name and key are read off the script
        // and where it came from (`ComicPythonSource.identity`), and it is kept as `.py`.
        // A script picked from a file has no origin, so its file name stands in for the
        // address when telling Python from JavaScript: a bare `class Spider:` that never
        // imports `base.spider` is only known to be Python by its `.py` name.
        let named = origin ?? fileName.map { URL(fileURLWithPath: $0) }
        let python = ComicPythonSource.isPython(code: code, origin: named)
        let described: (key: String, name: String, version: String)
        if let current, current.isTachiyomi || current.isPython != python { throw TVError.invalidConfiguration }
        if python {
            if let current {
                let reply = try await ComicPythonHost.shared.request(key: current.key, script: code, origin: origin, params: [:])
                _ = try ComicPythonHost.result(reply)
            }
            let identity = ComicPythonSource.identity(code: code, origin: named)
            let listed = entry?.key.flatMap { $0.isEmpty || $0.contains("/") || $0 == "." || $0 == ".." ? nil : $0 }
            let earlier = lock.withLock {
                list.first { $0.isPython && $0.name == identity.name && ComicPythonSource.isEarlierKey($0.key, of: identity.name) }?.key
            }
            described = (current?.key ?? listed ?? earlier ?? identity.key,
                         entry.flatMap { $0.name.isEmpty ? nil : $0.name } ?? identity.name,
                         entry?.version ?? current?.version ?? "")
        } else {
            let info = try await MangaRuntime.shared.inspect(code: code)
            if let current {
                guard info.key == current.key else { throw TVError.invalidConfiguration }
                // No newer script to put in its place. A list may name a version its script doesn't carry yet (or a CDN
                // still serves the last one), which is no failure either.
                if !manual, Self.compare(info.version, current.version) != .orderedDescending { return current }
            }
            described = (info.key, info.name, info.version)
        }
        let key = described.key
        let source = MangaInstalledSource(key: key, name: described.name, version: described.version,
                                          origin: origin, installed: Date(), repository: entry?.repository ?? current?.repository,
                                          revision: PluginChecksum.sha256(Data(code.utf8)),
                                          kind: python ? "py" : nil)
        try lock.withLock {
            try Task.checkCancellation()
            if let profile, profile != root { throw CancellationError() }
            if let current, !list.contains(current) { throw CancellationError() }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(code.utf8).write(to: file(key, kind: python ? "py" : nil), options: .atomic)
            // Replacing a source of the other kind under the same key leaves no script behind
            // for a later read to pick up by mistake.
            try? FileManager.default.removeItem(at: file(key, kind: python ? nil : "py"))
            if let index = list.firstIndex(where: { $0.key == source.key }) { list[index] = source } else { list.append(source) }
            save()
        }
        await MangaRuntime.shared.reset(key)
        Diagnostics.shared.record(.info, "manga.install", "source=\(key) version=\(source.version)")
        return source
    }

    /// A Komga server address as typed (`KomgaSource.address`): no scheme means HTTPS.
    public static func komgaAddress(from text: String) -> URL? { KomgaSource.address(from: text) }

    /// Adds a Komga server as a comic source in the open profile, or updates that
    /// profile's account for the one already added at that address. The server is asked
    /// for its libraries first, so a wrong address or account adds nothing. `secret` is
    /// the password, or an API key when `username` is empty; it is kept in the Keychain
    /// (`KomgaAccounts`, where no script can read it) under this profile and this
    /// server alone (`KomgaSource.credentialKey`), so
    /// another profile adding the same server keeps its own account.
    @discardableResult
    public func addKomga(name: String, address: URL, username: String, secret: String) async throws -> MangaInstalledSource {
        guard let address = KomgaSource.address(from: address.absoluteString) else { throw TVError.invalidURL }
        let profile = root
        let server = KomgaSource.Server(address: address, username: username, secret: secret)
        _ = try await KomgaSource.libraries(server)
        // The profile may have changed while the server answered; the account belongs
        // to the profile that asked, so it is not written into another one's list.
        guard root == profile else { throw TVError.unsupported(L10n.text("This comic source is no longer installed.")) }
        let key = KomgaSource.key(for: address)
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = MangaInstalledSource(key: key,
                                          name: cleaned.isEmpty ? (address.host() ?? "Komga") : cleaned,
                                          version: "", origin: address, installed: Date(),
                                          revision: PluginChecksum.sha256(Data(KomgaSource.normalized(address).utf8)),
                                          kind: "komga")
        // Without its account the server would be listed and never answer.
        guard KomgaAccounts.set(KomgaSource.credentialKey(profileRoot: profile, address: address),
                                username: username, secret: secret) else {
            throw TVError.unsupported(L10n.text("The Keychain couldn't be used (%@).", "Komga"))
        }
        lock.withLock {
            if let index = list.firstIndex(where: { $0.key == key }) { list[index] = source } else { list.append(source) }
            save()
        }
        // The account changed: cover headers already kept, and any still being
        // asked for under the old one, are dropped rather than answered with it.
        await MangaImages.shared.forgetThumbnailRequests()
        await MangaRuntime.shared.reset(key)
        Diagnostics.shared.record(.info, "manga.install", "komga=\(address.host() ?? "")")
        return source
    }

    /// Whether the open profile holds an account for this source: a Komga server's is
    /// kept per profile and server, another source's under its own key.
    public func hasAccount(_ source: MangaInstalledSource) -> Bool {
        if source.isKomga, let address = source.origin {
            return KomgaAccounts.has(KomgaSource.credentialKey(profileRoot: root, address: address))
        }
        return MangaSourceData.shared.isSignedIn(source.key)
    }

    @MainActor public func remove(_ key: String, profile: URL? = nil) async {
        // A batch must not remove a source from a different profile after an earlier removal awaits.
        guard profile == nil || profile == root else { return }
        let removed = installed(key)
        var archive: URL?
        lock.withLock {
            list.removeAll { $0.key == key }
            save()
            // An extension's archive goes only with its last source.
            if removed?.isTachiyomi == true,
               !list.contains(where: { $0.isTachiyomi && Self.packageName(of: $0.key) == Self.packageName(of: key) }) {
                archive = file(key, kind: "tachiyomi")
            }
        }
        try? FileManager.default.removeItem(at: file(key, kind: nil))
        try? FileManager.default.removeItem(at: file(key, kind: "py"))
        if removed?.isFile == true { try? FileManager.default.removeItem(at: file(key, kind: "file")) }
        if let archive { try? FileManager.default.removeItem(at: archive) }
        if let removed, removed.isKomga, let address = removed.origin {
            // This profile's account for the server goes with the source, whether or
            // not another profile has the same server: theirs is a different entry.
            KomgaAccounts.remove(KomgaSource.credentialKey(profileRoot: root, address: address))
            await MangaImages.shared.forgetThumbnailRequests()
        } else {
            forgetData(key)
        }
        await MangaRuntime.shared.reset(key)
    }

    public func move(fromOffsets: IndexSet, toOffset: Int) {
        lock.withLock {
            var moved = list
            let items = fromOffsets.map { moved[$0] }
            for index in fromOffsets.sorted(by: >) { moved.remove(at: index) }
            let target = toOffset - fromOffsets.filter { $0 < toOffset }.count
            moved.insert(contentsOf: items, at: max(0, min(target, moved.count)))
            list = moved
            save()
        }
    }

    /// Whether `entry` is newer than what is installed under its key. A Tachiyomi entry's key
    /// is its package, so any of the extension's installed sources answers for it.
    public func hasUpdate(_ entry: MangaRepositoryEntry) -> Bool {
        guard let key = entry.key else { return false }
        let current = ["jar", "apk"].contains(entry.address.pathExtension.lowercased())
            ? installedExtension(key) : installed(key)
        guard let current, !current.isKomga, SourceSync.fetchable(current.origin) != nil else { return false }
        return Self.compare(entry.version, current.version) == .orderedDescending
    }

    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(x.count, y.count) {
            let l = index < x.count ? x[index] : 0, r = index < y.count ? y[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}

/// A Tachiyomi/Mihon extension repository index (`index.pb`, or the same index as `index.json`),
/// as keiyoushi publishes. Its extensions are Android packages (APK, and a JAR for desktop
/// clients) written against the Tachiyomi source API, which the embedded JVM provides beside
/// the TVBox spider API (`TachiyomiHost`): the JAR build installs, each of its sources as an
/// entry. An extension with only an APK is still listed, so a viewer who pastes such an
/// address can see what the repository holds instead of a bare "not a Venera source list".
enum TachiyomiRepository {
    struct Extension {
        var name: String
        var packageName: String
        var packageURL: URL
        /// Whether `packageURL` is the JAR build, the one that installs; an APK-only
        /// extension is listed but not installable.
        var isJar: Bool
        var version: String
        var languages: [String]
        var home: String
        /// The sources the extension holds, as the index names them.
        var sourceNames: [String] = []
        /// The extension's icon (`iconUrl` in the index, #10807), when the index names one.
        var icon: URL?

        var entry: MangaRepositoryEntry {
            // A one-source extension's source is the site itself, and its name is often the
            // site's own (a Chinese site's Chinese name, #10807) where the extension's is not:
            // it leads the detail line, so the row can be found by it as the filter reads the
            // description. Several sources are listed as before, unless the extension already
            // goes by the one source's name.
            let own = sourceNames.filter { $0 != name }
            let parts = [Self.cappedLine(own), Self.cappedLine(languages), home]
            let detail = parts.filter { !$0.isEmpty }.joined(separator: " · ")
            return MangaRepositoryEntry(name: name, key: packageName, address: packageURL, version: version,
                                        description: detail, installable: isJar, languages: languages, icon: icon)
        }

        /// Names or languages, spelled out only as far as a row can hold (#10852): a source that
        /// reads in dozens named every language (and every one of its sources) and filled the
        /// row. The first few, then how many more; the language filter still reads the whole
        /// list in `languages`, and the filter's text search the names shown here.
        static func cappedLine(_ items: [String]) -> String {
            guard items.count > 4 else { return items.joined(separator: ", ") }
            return items.prefix(3).joined(separator: ", ") + " +\(items.count - 3)"
        }
    }

    /// The extensions an index holds, or nil when the data is not one.
    static func extensions(in data: Data) -> [Extension]? {
        if let json = jsonExtensions(in: data) { return json }
        guard let raw = gunzipped(data) else { return nil }
        return protobufExtensions(in: raw)
    }

    // MARK: index.json

    private static func jsonExtensions(in data: Data) -> [Extension]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = root["extensionList"] as? [String: Any],
              let items = list["extensions"] as? [[String: Any]], !items.isEmpty else { return nil }
        let extensions = items.compactMap { item -> Extension? in
            let resources = item["resources"] as? [String: Any]
            let jar = MangaValue.string(resources?["jarUrl"]).flatMap { URL(string: $0) }
            guard let name = MangaValue.string(item["name"]),
                  let packageName = MangaValue.string(item["packageName"]),
                  let package = jar ?? MangaValue.string(resources?["apkUrl"]).flatMap({ URL(string: $0) }) else { return nil }
            let sources = item["sources"] as? [[String: Any]] ?? []
            var languages: [String] = []
            for source in sources {
                if let language = MangaValue.string(source["language"]), !languages.contains(language) { languages.append(language) }
            }
            return Extension(name: name, packageName: packageName, packageURL: package, isJar: jar != nil,
                             version: MangaValue.string(item["versionName"]) ?? "",
                             languages: languages,
                             home: MangaValue.string(sources.first?["homeUrl"]) ?? "",
                             sourceNames: sources.compactMap { MangaValue.string($0["name"]) },
                             icon: MangaValue.string(resources?["iconUrl"]).flatMap { URL(string: $0) })
        }
        return extensions.count * 2 >= items.count ? extensions : nil
    }

    // MARK: index.pb (gzip-compressed protobuf)

    /// The index message: field 101 is the extension list, whose field 1 repeats per extension
    /// (1 name, 2 package name, 3 resources {1 apkUrl, 2 iconUrl, 501 jarUrl}, 6 version name,
    /// 8 sources {2 name, 3 language, 4 homeUrl}). Only those fields are read; the rest is skipped.
    private static func protobufExtensions(in data: Data) -> [Extension]? {
        var top = Reader(data)
        var list: Data?
        while let field = top.next() {
            if field.number == 101 { list = field.bytes }
        }
        guard let list else { return nil }
        var reader = Reader(list)
        var extensions: [Extension] = []
        while let field = reader.next() {
            guard field.number == 1, let bytes = field.bytes, let ext = protobufExtension(bytes) else { continue }
            extensions.append(ext)
        }
        return extensions.isEmpty ? nil : extensions
    }

    private static func protobufExtension(_ data: Data) -> Extension? {
        var reader = Reader(data)
        var name = "", packageName = "", version = "", home = ""
        var apk: URL?
        var jar: URL?
        var icon: URL?
        var languages: [String] = []
        var sourceNames: [String] = []
        while let field = reader.next() {
            switch field.number {
            case 1: name = field.text ?? name
            case 2: packageName = field.text ?? packageName
            case 6: version = field.text ?? version
            case 3:
                guard let bytes = field.bytes else { continue }
                var resources = Reader(bytes)
                while let resource = resources.next() {
                    if resource.number == 1 { apk = resource.text.flatMap { URL(string: $0) } }
                    if resource.number == 2 { icon = resource.text.flatMap { URL(string: $0) } }
                    if resource.number == 501 { jar = resource.text.flatMap { URL(string: $0) } }
                }
            case 8:
                guard let bytes = field.bytes else { continue }
                var source = Reader(bytes)
                while let part = source.next() {
                    if part.number == 2, let sourceName = part.text, !sourceName.isEmpty { sourceNames.append(sourceName) }
                    if part.number == 3, let language = part.text, !languages.contains(language) { languages.append(language) }
                    if part.number == 4, home.isEmpty { home = part.text ?? "" }
                }
            default: continue
            }
        }
        guard !name.isEmpty, !packageName.isEmpty, let packageURL = jar ?? apk else { return nil }
        return Extension(name: name, packageName: packageName, packageURL: packageURL, isJar: jar != nil,
                         version: version, languages: languages, home: home, sourceNames: sourceNames, icon: icon)
    }

    /// Just enough protobuf to walk length-delimited and varint fields; anything else ends the walk.
    private struct Reader {
        let bytes: [UInt8]
        var index = 0
        init(_ data: Data) { bytes = [UInt8](data) }

        struct Field {
            var number: Int
            var bytes: Data?
            var text: String? { bytes.map { String(decoding: $0, as: UTF8.self) } }
        }

        mutating func varint() -> UInt64? {
            var value: UInt64 = 0, shift: UInt64 = 0
            while index < bytes.count, shift < 64 {
                let byte = bytes[index]; index += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }

        mutating func next() -> Field? {
            guard let tag = varint() else { return nil }
            let number = Int(tag >> 3)
            switch tag & 7 {
            case 0:
                return varint() == nil ? nil : Field(number: number, bytes: nil)
            case 2:
                guard let length = varint(), length <= UInt64(bytes.count - index) else { return nil }
                defer { index += Int(length) }
                return Field(number: number, bytes: Data(bytes[index..<(index + Int(length))]))
            case 5:
                guard index + 4 <= bytes.count else { return nil }
                index += 4
                return Field(number: number, bytes: nil)
            case 1:
                guard index + 8 <= bytes.count else { return nil }
                index += 8
                return Field(number: number, bytes: nil)
            default:
                return nil
            }
        }
    }

    /// A gzip member's payload, inflated with the system Compression framework. The index is
    /// served as a gzip file (not a content encoding), so the header and trailer are walked here.
    private static func gunzipped(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var index = 10
        if flags & 0x04 != 0 {
            guard index + 2 <= bytes.count else { return nil }
            index += 2 + Int(bytes[index]) + (Int(bytes[index + 1]) << 8)
        }
        if flags & 0x08 != 0 { while index < bytes.count, bytes[index] != 0 { index += 1 }; index += 1 }
        if flags & 0x10 != 0 { while index < bytes.count, bytes[index] != 0 { index += 1 }; index += 1 }
        if flags & 0x02 != 0 { index += 2 }
        guard index < bytes.count - 8 else { return nil }
        let size = Int(bytes[bytes.count - 4]) | Int(bytes[bytes.count - 3]) << 8
            | Int(bytes[bytes.count - 2]) << 16 | Int(bytes[bytes.count - 1]) << 24
        guard size > 0, size <= 64 * 1024 * 1024 else { return nil }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { destination in
            bytes.withUnsafeBufferPointer { source in
                compression_decode_buffer(destination.baseAddress!.assumingMemoryBound(to: UInt8.self), size,
                                          source.baseAddress! + index, bytes.count - 8 - index,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { return nil }
        return out
    }
}
