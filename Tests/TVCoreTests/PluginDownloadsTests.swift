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
        DispatchQueue.global().asyncAfter(deadline: .now() + (url.path.contains("slow") ? 1 : 0.02)) {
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

// Cancelling one waiter on a slow download throws for that waiter at once, and the download
// itself goes on: the next caller joins the same flight and gets what came down (#11813).
@Test func cancellingAPluginWaiterLeavesTheDownloadRunning() async throws {
    let cache = PluginDownloads()
    let http = downloadHTTP()
    let url = URL(string: "https://example.com/\(UUID())-slow.js")!
    let waiter = Task { try await cache.data(at: url, http: http) }
    try await Task.sleep(for: .milliseconds(100))
    let began = ContinuousClock.now
    waiter.cancel()
    await #expect(throws: CancellationError.self) { try await waiter.value }
    #expect(began.duration(to: .now) < .milliseconds(800))
    let data = try await cache.data(at: url, http: http)
    #expect(data == Data("plugin".utf8))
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

private func eventually(_ condition: () async throws -> Bool) async throws {
    let deadline = Date().addingTimeInterval(5)
    while try await !condition() {
        guard Date() < deadline else { Issue.record("Condition not met in time"); return }
        try await Task.sleep(for: .milliseconds(20))
    }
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

#if os(macOS)
#endif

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
