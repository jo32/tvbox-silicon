import Foundation

/// A source listed by a Venera repository (`index.json` of github.com/venera-app/venera-configs or a copy).
public struct MangaRepositoryEntry: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var key: String?
    public var address: URL
    public var version: String
    public var description: String
    public var id: String { key ?? address.absoluteString }
}

/// A source the viewer installed.
public struct MangaInstalledSource: Codable, Hashable, Sendable, Identifiable {
    public var key: String
    public var name: String
    public var version: String
    /// Where its script came from, for updates; nil when pasted or imported.
    public var origin: URL?
    public var installed: Date
    /// The script's checksum: a changed script restarts the source's runtime.
    public var revision: String
    /// `"py"` for a TVBox Python spider read as a comic source (`ComicPythonSource`); nil for
    /// a Venera script, as every source installed before Python spiders were read was.
    public var kind: String? = nil
    public var isPython: Bool { kind == "py" }
    public var id: String { key }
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
        list = Self.savedSources(in: root)
        repositoryList = Self.savedRepositories(in: root)
    }

    /// The sources a comic folder lists, as `save()` wrote them.
    static func savedSources(in root: URL) -> [MangaInstalledSource] {
        (try? JSONDecoder().decode([MangaInstalledSource].self, from: Data(contentsOf: root.appendingPathComponent("sources.json")))) ?? []
    }

    static func savedRepositories(in root: URL) -> [MangaRepository] {
        (try? JSONDecoder().decode([MangaRepository].self, from: Data(contentsOf: root.appendingPathComponent("repositories.json")))) ?? []
    }

    /// Shows another profile's sources and source lists from now on (#7700): what this one installed stays in its own
    /// folder, so a source added in one profile is never listed in another.
    public func open(root: URL) {
        guard root.standardizedFileURL != self.root.standardizedFileURL else { return }
        let sources = Self.savedSources(in: root), repositories = Self.savedRepositories(in: root)
        lock.withLock {
            rootLock.withLock { openRoot = root }
            list = sources
            repositoryList = repositories
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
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
        try String(contentsOf: file(key), encoding: .utf8)
    }

    func file(_ key: String) -> URL { file(key, kind: installed(key)?.kind) }

    func file(_ key: String, kind: String?) -> URL {
        folder.appendingPathComponent(key + (kind == "py" ? ".py" : ".js"))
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
        lock.withLock {
            if let index = repositoryList.firstIndex(where: { $0.address == url }) {
                guard let cleaned = Self.cleaned(name), repositoryList[index].name != cleaned else { return }
                repositoryList[index].name = cleaned
            } else {
                repositoryList.append(MangaRepository(address: url, name: Self.cleaned(name)))
            }
            save()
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
    public func entries(of repository: URL) async throws -> [MangaRepositoryEntry] {
        let (data, origin) = try await HTTPClient().get(repository)
        guard let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            throw TVError.unsupported(L10n.text("This address is not a Venera source list."))
        }
        return items.compactMap { item in
            let file = MangaValue.string(item["fileName"]) ?? MangaValue.string(item["filename"])
            let link = MangaValue.string(item["url"])
            guard let address = (link.flatMap { URL(string: $0) }) ?? file.flatMap({ URL(string: $0, relativeTo: origin)?.absoluteURL }) else { return nil }
            return MangaRepositoryEntry(name: MangaValue.string(item["name"]) ?? file ?? "", key: MangaValue.string(item["key"]), address: address,
                                        version: MangaValue.string(item["version"]) ?? "", description: MangaValue.string(item["description"]) ?? "")
        }
    }

    // MARK: Sources

    /// Downloads a source script and installs it, replacing an installed source with the same key.
    /// A source list's entry names a Python spider, which does not describe itself: its key,
    /// name and version are the entry's, so the list recognises it installed and updated.
    @discardableResult
    public func install(from address: URL, entry: MangaRepositoryEntry? = nil) async throws -> MangaInstalledSource {
        let (data, _) = try await HTTPClient().get(address)
        try PluginDownloads.refuseWebPageScript(data)
        return try await install(code: String(decoding: data, as: UTF8.self), origin: address, entry: entry)
    }

    @discardableResult
    public func install(code: String, origin: URL?, entry: MangaRepositoryEntry? = nil) async throws -> MangaInstalledSource {
        // A Python spider does not describe itself; its name and key are read off the script
        // and where it came from (`ComicPythonSource.identity`), and it is kept as `.py`.
        let python = ComicPythonSource.isPython(code: code, origin: origin)
        let described: (key: String, name: String, version: String)
        if python {
            let identity = ComicPythonSource.identity(code: code, origin: origin)
            let listed = entry?.key.flatMap { $0.isEmpty || $0.contains("/") || $0 == "." || $0 == ".." ? nil : $0 }
            described = (listed ?? identity.key,
                         entry.flatMap { $0.name.isEmpty ? nil : $0.name } ?? identity.name,
                         entry?.version ?? "")
        } else {
            let info = try await MangaRuntime.shared.inspect(code: code)
            described = (info.key, info.name, info.version)
        }
        let key = described.key
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(code.utf8).write(to: file(key, kind: python ? "py" : nil), options: .atomic)
        // Replacing a source of the other kind under the same key leaves no script behind
        // for a later read to pick up by mistake.
        try? FileManager.default.removeItem(at: file(key, kind: python ? nil : "py"))
        let source = MangaInstalledSource(key: key, name: described.name, version: described.version,
                                          origin: origin, installed: Date(),
                                          revision: PluginChecksum.sha256(Data(code.utf8)),
                                          kind: python ? "py" : nil)
        lock.withLock {
            if let index = list.firstIndex(where: { $0.key == source.key }) { list[index] = source } else { list.append(source) }
            save()
        }
        await MangaRuntime.shared.reset(key)
        Diagnostics.shared.record(.info, "manga.install", "source=\(key) version=\(source.version)")
        return source
    }

    public func remove(_ key: String) async {
        lock.withLock {
            list.removeAll { $0.key == key }
            save()
        }
        try? FileManager.default.removeItem(at: file(key, kind: nil))
        try? FileManager.default.removeItem(at: file(key, kind: "py"))
        await forgetData(key)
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

    /// Whether `entry` is newer than what is installed under its key.
    public func hasUpdate(_ entry: MangaRepositoryEntry) -> Bool {
        guard let key = entry.key, let current = installed(key) else { return false }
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
