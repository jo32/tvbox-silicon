import Foundation
import Testing
@testable import TVCore

private final class DownloadCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Int] = [:]
    func increment(_ key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        values[key, default: 0] += 1
        return values[key]!
    }
    func count(_ key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return values[key, default: 0]
    }
}

private final class DownloadProtocol: URLProtocol, @unchecked Sendable {
    static let counts = DownloadCounts()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let count = Self.counts.increment(url.absoluteString)
        let conditional = url.path.contains("conditional") && request.value(forHTTPHeaderField: "If-None-Match") == "\"v1\""
        let status = url.host() == "blocked.example" ? 503 : conditional ? 304 : (url.path.contains("retry") && count == 1 ? 503 : 200)
        let archive = "PK\u{3}\u{4}plugin PK\u{5}\u{6}end"
        let body = url.path.contains("spoiled") ? (count == 1 ? archive : url.path.contains("page") ? "<html>" : "{\"code\":500}") : url.path.contains("bytes") ? String(repeating: "p", count: 131_072) : (url.path.contains("changed") && count > 1 ? "plugin-v2" : "plugin")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.02) {
            self.client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["ETag": "\"v1\"", "Content-Length": String(status == 304 ? 0 : body.utf8.count)])!, cacheStoragePolicy: .notAllowed)
            if status != 304, url.path.contains("bytes") {
                self.client?.urlProtocol(self, didLoad: Data(body.utf8.prefix(65_536)))
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                    self.client?.urlProtocol(self, didLoad: Data(body.utf8.dropFirst(65_536)))
                    self.client?.urlProtocolDidFinishLoading(self)
                }
            } else {
                if status != 304 { self.client?.urlProtocol(self, didLoad: Data(body.utf8)) }
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
    }
    override func stopLoading() {}
}

private func downloadHTTP() -> HTTPClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [DownloadProtocol.self]
    return HTTPClient(session: URLSession(configuration: configuration))
}

@Test func simultaneousSourcesShareOnePluginDownload() async throws {
    let cache = PluginDownloads()
    let http = downloadHTTP()
    let url = URL(string: "https://example.com/\(UUID()).jar")!
    try await withThrowingTaskGroup(of: Data.self) { group in
        for _ in 0..<8 { group.addTask { try await cache.data(at: url, http: http) } }
        for try await data in group { #expect(data == Data("plugin".utf8)) }
    }
    _ = try await cache.data(at: url, http: http)
    #expect(DownloadProtocol.counts.count(url.absoluteString) == 1)
}

// The hosts name a bundle's copy by the MD5 PluginDownloads already knows, instead of hashing a
// bundle past 25 MB on every call; a cached copy answers with the same MD5 and no new download.
@Test func pluginAnswersWithItsMD5() async throws {
    let cache = PluginDownloads()
    let http = downloadHTTP()
    let url = URL(string: "https://example.com/\(UUID()).js")!
    let first = try await cache.plugin(at: url, http: http)
    #expect(first.data == Data("plugin".utf8))
    #expect(first.md5 == PluginChecksum.md5(first.data))
    let again = try await cache.plugin(at: url, http: http)
    #expect(again.md5 == first.md5)
    #expect(DownloadProtocol.counts.count(url.absoluteString) == 1)
}

@Test func pluginDownloadFailureCanBeRetried() async throws {
    let cache = PluginDownloads()
    let http = downloadHTTP()
    let url = URL(string: "https://example.com/retry/\(UUID()).jar")!
    await #expect(throws: (any Error).self) { try await cache.data(at: url, http: http) }
    #expect(try await cache.data(at: url, http: http) == Data("plugin".utf8))
    #expect(DownloadProtocol.counts.count(url.absoluteString) == 2)
}

@Test func pluginDownloadCacheExpiresAndEvicts() async throws {
    let http = downloadHTTP()
    let expired = PluginDownloads(lifetime: 0)
    let url = URL(string: "https://example.com/\(UUID()).jar")!
    _ = try await expired.data(at: url, http: http)
    _ = try await expired.data(at: url, http: http)
    #expect(DownloadProtocol.counts.count(url.absoluteString) == 2)
    let bounded = PluginDownloads()
    let urls = (0..<9).map { _ in URL(string: "https://example.com/\(UUID()).jar")! }
    for item in urls { _ = try await bounded.data(at: item, http: http) }
    _ = try await bounded.data(at: urls[0], http: http)
    #expect(DownloadProtocol.counts.count(urls[0].absoluteString) == 2)
}


@Test func pluginDiskCacheSurvivesRestartAndRepairsCorruption() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = URL(string: "https://example.com/\(UUID()).jar")!
    let first = PluginDownloads(directory: folder)
    let data = try await first.data(at: url, http: downloadHTTP())
    #expect(PluginChecksum.sha256(data) == "5e689e2b01672bf33996e75d5e372ff60c536ce1599a1458e867cd8f4bef5160")
    let restarted = PluginDownloads(directory: folder)
    #expect(try await restarted.data(at: url, http: downloadHTTP()) == data)
    #expect(DownloadProtocol.counts.count(url.absoluteString) == 1)
    let artifact = folder.appendingPathComponent(PluginChecksum.sha256(data) + ".bin")
    try Data("broken".utf8).write(to: artifact)
    let repaired = PluginDownloads(directory: folder)
    #expect(try await repaired.data(at: url, http: downloadHTTP()) == data)
    #expect(try Data(contentsOf: artifact) == data)
    #expect(DownloadProtocol.counts.count(url.absoluteString) == 2)
}

@Test func pluginDiskCacheRevalidatesAndDetectsSameURLChanges() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let conditional = URL(string: "https://example.com/conditional/\(UUID()).jar")!
    let first = PluginDownloads(lifetime: 0, directory: folder)
    let data = try await first.data(at: conditional, http: downloadHTTP())
    let restarted = PluginDownloads(lifetime: 0, directory: folder)
    // An expired disk copy is used at once and revalidated in the background.
    #expect(try await restarted.data(at: conditional, http: downloadHTTP()) == data)
    try await eventually { DownloadProtocol.counts.count(conditional.absoluteString) == 2 }
    let changed = URL(string: "https://example.com/changed/\(UUID()).jar")!
    let original = try await first.data(at: changed, http: downloadHTTP())
    #expect(try await restarted.data(at: changed, http: downloadHTTP()) == original)
    // The background refresh stores the new content for the next request.
    let later = PluginDownloads(lifetime: 0, directory: folder)
    var update = Data()
    try await eventually {
        update = (try? await later.data(at: changed, http: downloadHTTP())) ?? Data()
        return update == Data("plugin-v2".utf8)
    }
    #expect(PluginChecksum.sha256(update) != PluginChecksum.sha256(original))
    // The old immutable content remains available; existing sessions are not modified in place.
    #expect(try Data(contentsOf: folder.appendingPathComponent(PluginChecksum.sha256(original) + ".bin")) == original)
}

// #5072: the expired copy served while the background refresh runs must not then sit in memory for
// another lifetime, hiding the refreshed plugin until the app relaunches.
@Test func backgroundPluginRefreshIsNotHiddenByMemoryCache() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = URL(string: "https://example.com/changed/\(UUID()).jar")!
    let first = PluginDownloads(lifetime: 0, directory: folder)
    #expect(try await first.data(at: url, http: downloadHTTP()) == Data("plugin".utf8))
    let cache = PluginDownloads(directory: folder)
    #expect(try await cache.data(at: url, http: downloadHTTP()) == Data("plugin".utf8))
    var update = Data()
    try await eventually {
        update = (try? await cache.data(at: url, http: downloadHTTP())) ?? Data()
        return update == Data("plugin-v2".utf8)
    }
    #expect(DownloadProtocol.counts.count(url.absoluteString) == 2)
}

private func eventually(_ condition: () async throws -> Bool) async throws {
    let deadline = Date().addingTimeInterval(5)
    while try await !condition() {
        guard Date() < deadline else { Issue.record("Condition not met in time"); return }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@Test func pluginBuildProgressIsRequestScopedAndHasNoInventedPercentage() async throws {
    let origin = URL(string: "https://example.com/progress")!
    let site = Site(key: UUID().uuidString, name: "Test", type: 3, api: "csp_Test", raw: [:])
    let progress = PluginPreparation(site: site, origin: origin)
    progress.report(.downloading, received: 25, expected: 100)
    #expect(PluginPreparation.snapshot(site: site, origin: origin)?.fraction == 0.25)
    progress.report(.converting, converted: 8, reused: 10)
    #expect(PluginPreparation.snapshot(site: site, origin: origin)?.fraction == nil)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("progress.json")
    let monitor = progress.observe(file)
    defer { monitor.cancel(); progress.finish() }
    try Data(#"{"stage":"converting","converted":12,"reused":30}"#.utf8).write(to: file, options: .atomic)
    let deadline = Date().addingTimeInterval(2)
    while PluginPreparation.snapshot(site: site, origin: origin)?.converted != 12, Date() < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(PluginPreparation.snapshot(site: site, origin: origin)?.reused == 30)
    progress.finish()
    progress.report(.loading)
    #expect(PluginPreparation.snapshot(site: site, origin: origin) == nil)
}

private final class TransferSamples: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [(PluginPreparation.Stage, Int64, Int64?)] = []
    func add(_ stage: PluginPreparation.Stage, _ received: Int64, _ expected: Int64?) {
        lock.lock(); defer { lock.unlock() }; samples.append((stage, received, expected))
    }
    var hasBytes: Bool {
        lock.lock(); defer { lock.unlock() }
        return samples.contains { $0.0 == .downloading && $0.1 > 0 && $0.1 < 131_072 && $0.2 == 131_072 }
    }
}

@Test func pluginDownloadReportsActualByteProgress() async throws {
    let cache = PluginDownloads()
    let samples = TransferSamples()
    let url = URL(string: "https://example.com/bytes/\(UUID()).jar")!
    _ = try await cache.data(at: url, http: downloadHTTP()) { stage, received, expected in
        samples.add(stage, received, expected)
    }
    #expect(samples.hasBytes)
}

@Test func pluginProgressObservesUpdatesAfterAnExistingStaleFile() async throws {
    let origin = URL(string: "https://example.com/stale-progress")!
    let site = Site(key: UUID().uuidString, name: "Test", type: 3, api: "csp_Test", raw: [:])
    let progress = PluginPreparation(site: site, origin: origin)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("progress.json")
    try Data(#"{"stage":"converting","converted":99,"reused":0}"#.utf8).write(to: file)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: file.path)
    progress.report(.queued)
    let monitor = progress.observe(file)
    defer { monitor.cancel(); progress.finish() }
    try await Task.sleep(for: .milliseconds(100))
    #expect(PluginPreparation.snapshot(site: site, origin: origin)?.stage == .queued)
    try Data(#"{"stage":"loading","converted":0,"reused":0,"host":"uop.quark.cn"}"#.utf8).write(to: file, options: .atomic)
    try await eventually { PluginPreparation.snapshot(site: site, origin: origin)?.host == "uop.quark.cn" }
    #expect(PluginPreparation.snapshot(site: site, origin: origin)?.stage == .loading)
    #expect(PluginPreparation.snapshot(site: site, origin: origin)?.converted == 0)
}

/// Hosts that answer a missing `./py/x.py` with their home page made Python sources fail with
/// "SyntaxError: invalid syntax (<digest>.py, line 1)" (report d4cb1f05eaec and its family).
@Test func aWebPageIsNotRunAsAScript() throws {
    for page in ["<!DOCTYPE html>\n<html lang=\"zh-CN\">", "\u{FEFF}\n  <html><head>", "<!doctype html><title>404</title>"] {
        #expect(throws: TVError.self) { try PluginDownloads.refuseWebPageScript(Data(page.utf8)) }
    }
    // Scripts that only mention a page further in still run.
    for script in ["# coding=utf-8\nhtml = '<html>'\n", "\"\"\"<!DOCTYPE html> template\"\"\"\n", "from base.spider import Spider\n", ""] {
        #expect(throws: Never.self) { try PluginDownloads.refuseWebPageScript(Data(script.utf8)) }
    }
}

// Adding a script's address again hands the store what came down for it: from then on that runs, at once and after a
// relaunch, not the older stored copy first (#1431).
@Test func aScriptAddedAgainReplacesTheStoredCopy() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "plugins-\(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let http = downloadHTTP()
    let url = URL(string: "https://example.com/\(UUID()).py")!
    let cache = PluginDownloads(directory: directory)
    #expect(try await cache.data(at: url, http: http) == Data("plugin".utf8))
    await cache.store(Data("plugin-v2".utf8), for: url)
    #expect(try await cache.data(at: url, http: http) == Data("plugin-v2".utf8))
    #expect(try await PluginDownloads(directory: directory).data(at: url, http: http) == Data("plugin-v2".utf8))
    #expect(DownloadProtocol.counts.count(url.absoluteString) == 1)
}

// #3455: a declared MD5 names the plugin's current version. A stored copy that doesn't match is downloaded again; a
// fresh download that still doesn't match runs (a stale MD5 in the subscription) and isn't downloaded again for it.
@Test func declaredPluginChecksumsReplaceStaleStoredCopies() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let origin = URL(string: "https://example.com/config.json")!
    let jar = "https://example.com/changed/\(UUID()).jar"
    let url = URL(string: jar)!
    #expect(try await PluginDownloads(directory: folder).data(at: url, http: downloadHTTP()) == Data("plugin".utf8))
    let declared = PluginChecksum.md5(Data("plugin-v2".utf8))
    let site = Site(key: "a", name: "A", type: 3, api: "csp_A", raw: ["jar": .string(jar + ";md5;" + declared.uppercased())])
    #expect(try site.pluginURL(origin: origin, fallback: nil) == url)
    #expect(DeclaredChecksums.shared.md5(for: url) == declared)
    #expect(try await PluginDownloads(directory: folder).data(at: url, http: downloadHTTP()) == Data("plugin-v2".utf8))
    #expect(DownloadProtocol.counts.count(jar) == 2)
    #expect(try await PluginDownloads(directory: folder).data(at: url, http: downloadHTTP()) == Data("plugin-v2".utf8))
    #expect(DownloadProtocol.counts.count(jar) == 2)

    let stale = "https://example.com/\(UUID()).jar"
    let config = try Subscription.parse(Data(#"{"spider":"\#(stale);md5;0123456789abcdef0123456789abcdef","sites":[{"key":"a","name":"A","type":3,"api":"csp_A"}]}"#.utf8), origin: origin)
    let spider = try #require(config.spiderURL)
    #expect(DeclaredChecksums.shared.md5(for: spider) == "0123456789abcdef0123456789abcdef")
    let cache = PluginDownloads(lifetime: 0, directory: folder)
    #expect(try await cache.data(at: spider, http: downloadHTTP()) == Data("plugin".utf8))
    #expect(try await PluginDownloads(directory: folder).data(at: spider, http: downloadHTTP()) == Data("plugin".utf8))
    #expect(DownloadProtocol.counts.count(stale) == 1)
}

@Test func catPawOpenChecksumsAreDeclaredForTheirBundles() throws {
    let checksum = PluginChecksum.md5(Data("bundle".utf8))
    let address = URL(string: "https://example.com/\(UUID())/index.js.md5")!
    let bundle = try #require(CatPawOpen.bundle(Data(checksum.utf8), at: address))
    #expect(bundle.lastPathComponent == "index.js")
    #expect(DeclaredChecksums.shared.md5(for: bundle) == checksum)
}

// #3456: a module that can't be refreshed stands in however old it is, and using it keeps it from being trimmed; only
// the least recently downloaded or used beyond the limits are deleted.
@Test func scriptModuleCacheIsBoundedAndCleaned() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let now = Date()
    func stored(_ address: String, daysAgo: Double) throws -> URL {
        let file = ScriptModuleCache.file(for: address, in: folder)
        ScriptModuleCache.save("// " + address, to: file)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: file.path)
        return file
    }
    let old = try stored("https://example.com/old.js", daysAgo: 400)
    let recent = try stored("https://example.com/recent.js", daysAgo: 1)
    #expect(ScriptModuleCache.source(recent, within: ScriptModuleCache.fresh, now: now) == nil)
    ScriptModuleCache.trim(folder)
    #expect(FileManager.default.fileExists(atPath: old.path))
    // The year-old copy stands in for a failed download, and is now the most recently used.
    #expect(ScriptModuleCache.fallback(old, now: now) == "// https://example.com/old.js")
    #expect(ScriptModuleCache.source(old, within: ScriptModuleCache.fresh, now: now) == "// https://example.com/old.js")
    ScriptModuleCache.trim(folder, fileLimit: 1)
    #expect(FileManager.default.fileExists(atPath: old.path))
    #expect(!FileManager.default.fileExists(atPath: recent.path))
    #expect(ScriptModuleCache.fallback(recent) == nil)
    let size = try #require(try old.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    ScriptModuleCache.trim(folder, byteLimit: size - 1)
    #expect(!FileManager.default.fileExists(atPath: old.path))
}

/// Clearing the plugin cache also takes the downloaded JavaScript modules: a source updated at the same address
/// otherwise kept serving its stored copy (fresh for five minutes, then standing in for any failed download), and
/// its running session kept the old code until the app was killed.
@Test func scriptModuleCacheClearRemovesStoredModules() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = ScriptModuleCache.file(for: "https://example.com/spider.js", in: folder)
    ScriptModuleCache.save("// spider", to: file)
    #expect(ScriptModuleCache.fallback(file) == "// spider")
    ScriptModuleCache.clear(folder)
    #expect(ScriptModuleCache.fallback(file) == nil)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
}

/// Settings › Local Cache › Plugin Cache (#4721, #4890): the stored packages are measured and cleared, and a package
/// cleared from disk comes down again on the next launch's request.
@Test func pluginCacheClearsStoredPackagesAndTheyComeBack() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = URL(string: "https://example.com/\(UUID()).jar")!
    let first = PluginDownloads(directory: folder)
    let data = try await first.data(at: url, http: downloadHTTP())
    #expect(await first.diskBytes() > 0)
    await first.clearDisk()
    #expect(await first.diskBytes() == 0)
    #expect(FileManager.default.fileExists(atPath: folder.path))
    let restarted = PluginDownloads(directory: folder)
    #expect(try await restarted.data(at: url, http: downloadHTTP()) == data)
    #expect(DownloadProtocol.counts.count(url.absoluteString) == 2)
    #expect(await restarted.diskBytes() > 0)
}

#if os(macOS)
/// Clearing the plugin cache takes only the session folders no plugin process owns: a starting or running session's
/// stays, and one whose process ended becomes clearable.
@Test func pluginCacheKeepsRunningSessionFolders() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let running = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let left = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    JarHostSessions.started(running)
    for folder in [running, left] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("plugin.jar"))
    }
    #expect(JarHostSessions.leftovers(in: root).map(\.lastPathComponent) == [left.lastPathComponent])
    JarHostSessions.removeLeftovers(in: root)
    #expect(FileManager.default.fileExists(atPath: running.appendingPathComponent("plugin.jar").path))
    #expect(!FileManager.default.fileExists(atPath: left.path))
    JarHostSessions.ended(running)
    #expect(JarHostSessions.leftovers(in: root).count == 1)
    JarHostSessions.removeLeftovers(in: root)
    #expect(!FileManager.default.fileExists(atPath: running.path))
}
#endif

/// Node asked for a bundle's settings by their own address alone, so a blocked proxy left every source of it failing.
@Test func catPawOpenSettingsComeFromTheBundlesMirrors() async throws {
    let bundle = URL(string: "https://blocked.example/https://raw.githubusercontent.com/o/\(UUID())/main/index.js")!
    let settings = try #require(PluginDownloads.settingsURL(beside: bundle))
    #expect(settings.absoluteString.hasSuffix("/main/index.config.js"))
    #expect(PluginDownloads.settingsURL(beside: URL(string: "https://a.example/index.js?v=2")!)?.absoluteString == "https://a.example/index.config.js?v=2")
    #expect(PluginDownloads.settingsURL(beside: URL(string: "file:///index.js")!) == nil)
    let cache = PluginDownloads()
    #expect(await cache.settings(beside: bundle, http: downloadHTTP()) == Data("plugin".utf8))
    #expect(DownloadProtocol.counts.count(settings.absoluteString) == 1)
    #expect(DownloadProtocol.counts.count(String(settings.absoluteString.dropFirst("https://blocked.example/".count))) == 1)
}

@Test func missingCatPawOpenSettingsAreNotAskedForOnEveryCall() async throws {
    let bundle = URL(string: "https://example.com/retry/\(UUID())/index.js")!
    let settings = try #require(PluginDownloads.settingsURL(beside: bundle))
    let cache = PluginDownloads(), http = downloadHTTP()
    for _ in 0..<3 { #expect(await cache.settings(beside: bundle, http: http) == nil) }
    #expect(DownloadProtocol.counts.count(settings.absoluteString) == 1)
}

// A plugin's host in trouble may answer 200 with an error text or a web page. The working copy stays, in memory and on
// disk, also when the subscription declares an MD5 it doesn't have; the bad answer never runs.
@Test func anErrorTextDoesNotReplaceAWorkingPlugin() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    for kind in ["text", "page"] {
        let url = URL(string: "https://example.com/spoiled/\(kind)/\(UUID()).jar")!
        let plugin = try await PluginDownloads(lifetime: 0, directory: folder).data(at: url, http: downloadHTTP())
        #expect(PluginDownloads.isArchive(plugin))
        let restarted = PluginDownloads(lifetime: 0, directory: folder)
        for asked in 2...4 {
            #expect(try await restarted.data(at: url, http: downloadHTTP()) == plugin)
            try await eventually { DownloadProtocol.counts.count(url.absoluteString) >= asked }
            try await Task.sleep(for: .milliseconds(60))
        }
        #expect(try await PluginDownloads(directory: folder).data(at: url, http: downloadHTTP()) == plugin)
        let site = Site(key: "a", name: "A", type: 3, api: "csp_A", raw: ["jar": .string(url.absoluteString + ";md5;0123456789abcdef0123456789abcdef")])
        _ = try site.pluginURL(origin: url, fallback: nil)
        #expect(try await PluginDownloads(directory: folder).data(at: url, http: downloadHTTP()) == plugin)
    }
}

@Test func onlyArchivesRunAsJarPlugins() throws {
    let end = Data([0x50, 0x4B, 0x05, 0x06]) + Data(count: 18)
    // An archive, one behind a picture, one with a long comment, and a bare DEX file.
    for good in [Data([0x50, 0x4B, 0x03, 0x04]) + end, Data([0x89, 0x50, 0x4E, 0x47]) + Data(count: 90_000) + end, end + Data(count: 65_535), Data("dex\n035".utf8)] {
        #expect(throws: Never.self) { try EmbeddedJarHost.refuseNonArchive(good) }
    }
    for bad in [Data(), Data("404: Not Found".utf8), Data("<html>".utf8), Data([0x50, 0x4B, 0x03, 0x04]) + Data(count: 500)] {
        #expect(throws: PluginIncompatible.self) { try EmbeddedJarHost.refuseNonArchive(bad) }
    }
}
