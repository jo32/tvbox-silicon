import Foundation
import Testing
@testable import TVCore

private actor Hosts {
    var list: [String] = []
    func add(_ url: URL) { list.append(url.host() ?? "-") }
}

@Test func gitHubFilesMapToMirrorsAndKeepPrivateAddressesAway() throws {
    let file = URL(string: "https://raw.githubusercontent.com/o/r/refs/heads/main/lib/%E8%99%8E.js")!
    #expect(GitHubMirrors.mirrors(of: file).map(\.absoluteString) == [
        "https://gcore.jsdelivr.net/gh/o/r@main/lib/%E8%99%8E.js", "https://fastly.jsdelivr.net/gh/o/r@main/lib/%E8%99%8E.js",
        "https://gh-proxy.org/\(file.absoluteString)", "https://gh-proxy.com/\(file.absoluteString)",
        "https://ghfast.top/\(file.absoluteString)"])
    // A configuration's own GitHub proxy (饭太硬 uses git.yylx.win) still names the GitHub file.
    #expect(GitHubMirrors.gitHubFile(URL(string: "https://git.yylx.win/https://raw.githubusercontent.com/o/r/main/a.js")!)?.absoluteString
            == "https://raw.githubusercontent.com/o/r/main/a.js")
    // Proxies that take the GitHub address without its scheme (ghp.ci, gh.llkk.cc), and github.com file pages.
    #expect(GitHubMirrors.gitHubFile(URL(string: "https://ghp.ci/raw.githubusercontent.com/o/r/master/live.txt")!)?.absoluteString
            == "https://raw.githubusercontent.com/o/r/master/live.txt")
    #expect(GitHubMirrors.gitHubFile(URL(string: "https://ghfast.top/https://github.com/o/r/blob/main/tv/a.m3u")!)?.absoluteString
            == "https://raw.githubusercontent.com/o/r/main/tv/a.m3u")
    #expect(GitHubMirrors.gitHubFile(URL(string: "https://github.com/o/r/raw/refs/heads/main/a.txt")!)?.absoluteString
            == "https://raw.githubusercontent.com/o/r/refs/heads/main/a.txt")
    #expect(GitHubMirrors.gitHubFile(URL(string: "https://github.com/o/r/releases/download/v1/a.txt")!) == nil)
    #expect(GitHubMirrors.gitHubFile(URL(string: "https://raw.githubusercontent.com/o/r/main/a.json?token=secret")!) == nil)
    #expect(GitHubMirrors.gitHubFile(URL(string: "https://example.com/o/r/main/a.json")!) == nil)
}

@Test func unreachableGitHubFallsBackToAMirrorAndRemembersIt() async throws {
    let mirrors = GitHubMirrors(), hosts = Hosts()
    let load: @Sendable (URL, TimeInterval) async throws -> String = { url, timeout in
        await hosts.add(url)
        #expect(timeout == GitHubMirrors.patience)
        switch url.host() {
        case "raw.githubusercontent.com": throw URLError(.timedOut)
        case "gcore.jsdelivr.net": throw URLError(.cannotConnectToHost)
        default: return url.absoluteString
        }
    }
    #expect(try await mirrors.fetch(URL(string: "https://raw.githubusercontent.com/o/r/main/tv.json")!, timeout: 25, load)
            == "https://fastly.jsdelivr.net/gh/o/r@main/tv.json")
    // The next file skips GitHub for now and starts with the mirror that worked.
    #expect(try await mirrors.fetch(URL(string: "https://raw.githubusercontent.com/o/r/main/a.js")!, timeout: 25, load)
            == "https://fastly.jsdelivr.net/gh/o/r@main/a.js")
    #expect(await hosts.list == ["raw.githubusercontent.com", "gcore.jsdelivr.net", "fastly.jsdelivr.net", "fastly.jsdelivr.net"])
}

/// DNS that answers 0.0.0.0 for GitHub: URLSession calls the good address a bad URL.
@Test func gitHubBlockedByDNSFallsBackToAMirror() async throws {
    let file = URL(string: "https://raw.githubusercontent.com/o/r/main/tv.json")!
    #expect(try await GitHubMirrors().fetch(file, timeout: 25) { url, _ in
        if url.host() == "raw.githubusercontent.com" { throw URLError(.badURL) }
        return url.absoluteString
    } == "https://gcore.jsdelivr.net/gh/o/r@main/tv.json")
    // With every mirror down too, the address isn't blamed.
    do {
        _ = try await GitHubMirrors().fetch(file, timeout: 25) { url, _ -> String in
            throw URLError(url.host() == "raw.githubusercontent.com" ? .badURL : .timedOut)
        }
        Issue.record("every address failed")
    } catch let error as URLError {
        #expect(error.code == .timedOut)
    }
}

@Test func gitHubAnswersAndPrivateAddressesNeverReachMirrors() async throws {
    let hosts = Hosts()
    let load: @Sendable (URL, TimeInterval) async throws -> String = { url, _ in
        await hosts.add(url)
        if url.host() == "raw.githubusercontent.com" && url.query == nil { throw TVError.http(404) }
        throw URLError(.timedOut)
    }
    await #expect(throws: TVError.self) { try await GitHubMirrors().fetch(URL(string: "https://raw.githubusercontent.com/o/r/main/gone.json")!, timeout: 25, load) }
    await #expect(throws: URLError.self) { try await GitHubMirrors().fetch(URL(string: "https://raw.githubusercontent.com/o/r/main/a.json?token=x")!, timeout: 25, load) }
    #expect(await hosts.list == ["raw.githubusercontent.com", "raw.githubusercontent.com"])
}

@Test func aConfigurationsOwnGitHubProxyFallsBackToGitHub() async throws {
    let hosts = Hosts()
    let load: @Sendable (URL, TimeInterval) async throws -> String = { url, _ in
        await hosts.add(url)
        if url.host() == "git.example.net" { throw TVError.http(404) }
        return url.absoluteString
    }
    let wrapped = URL(string: "https://git.example.net/https://raw.githubusercontent.com/o/r/refs/heads/main/a.js")!
    #expect(try await GitHubMirrors().fetch(wrapped, timeout: 25, load) == "https://raw.githubusercontent.com/o/r/refs/heads/main/a.js")
    #expect(await hosts.list == ["git.example.net", "raw.githubusercontent.com"])
}

/// GitHub times out; gcore.jsdelivr.net answers.
private final class BlockedGitHubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.host() == "gcore.jsdelivr.net" else { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
        let body = url.path.hasSuffix(".json") ? #"{"spider":"./jar/a.jar","sites":[{"key":"a","type":3,"api":"csp_A"}]}"# : "plugin bytes"
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func subscriptionsAndPluginsFromAnUnreachableGitHubLoadThroughAMirror() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [BlockedGitHubProtocol.self]
    let http = HTTPClient(session: URLSession(configuration: configuration), mirrors: GitHubMirrors())
    let url = URL(string: "https://raw.githubusercontent.com/o/r/main/tv.json")!
    let sub = try await http.subscription(url)
    #expect(sub.sites.map(\.key) == ["a"])
    #expect(sub.origin == url)
    let jar = try #require(sub.spiderURL)
    #expect(jar.absoluteString == "https://raw.githubusercontent.com/o/r/main/jar/a.jar")
    let plugin = try await PluginDownloads(directory: nil).data(at: jar, http: http)
    #expect(String(decoding: plugin, as: UTF8.self) == "plugin bytes")
}

@Test func aGitHubFilePageIsFetchedAsTheRawFileNotThePage() async throws {
    // A `blob` page answers 200 with HTML; taken as the file, a Tachiyomi repository's
    // `index.json` pasted from the browser never imports. A `raw` page only redirects.
    let hosts = Hosts()
    let load: @Sendable (URL, TimeInterval) async throws -> String = { url, _ in
        await hosts.add(url)
        return url.absoluteString
    }
    #expect(try await GitHubMirrors().fetch(URL(string: "https://github.com/keiyoushi/extensions/blob/repo/index.json")!, timeout: 25, load)
            == "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.json")
    #expect(try await GitHubMirrors().fetch(URL(string: "https://github.com/keiyoushi/extensions/raw/repo/index.pb")!, timeout: 25, load)
            == "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb")
    #expect(await hosts.list == ["raw.githubusercontent.com", "raw.githubusercontent.com"])
}

@Test func proxiedBlobPagesSkipHTMLButRawAndPrivateAddressesKeepTheirProxy() async throws {
    let proxy = "https://proxy.example/https://github.com/o/r/"
    for path in ["blob/main/index.json", "raw/main/index.json", "blob/main/index.json?token=x", "blob/main/index.json#private"] {
        let url = try #require(URL(string: proxy + path))
        let first = try await GitHubMirrors().fetch(url, timeout: 25) { candidate, _ in candidate }
        #expect(first.absoluteString == (path == "blob/main/index.json" ? "https://raw.githubusercontent.com/o/r/main/index.json" : url.absoluteString))
    }
}

/// A fresh fetch (#10650) is the viewer asking for the file as it is now: the proxies, which fetch
/// GitHub as they answer, go before jsDelivr's edge copy of a branch file, held for up to 12 hours.
@Test func aFreshFetchPrefersLiveMirrorsOverTheCDNCopy() async throws {
    let hosts = Hosts()
    let load: @Sendable (URL, TimeInterval) async throws -> String = { url, _ in
        await hosts.add(url)
        if url.host() == "raw.githubusercontent.com" { throw URLError(.timedOut) }
        return url.absoluteString
    }
    #expect(try await GitHubMirrors().fetch(URL(string: "https://raw.githubusercontent.com/o/r/main/index.json")!,
                                            timeout: 25, fresh: true, load)
            == "https://gh-proxy.org/https://raw.githubusercontent.com/o/r/main/index.json")
    #expect(await hosts.list == ["raw.githubusercontent.com", "gh-proxy.org"])
}

/// Records the requests a fresh fetch makes, and answers each with the same small body.
private final class FreshCaptureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        let url = request.url!
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("[]".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Ignoring this device's cache is not enough on a refresh: a shared cache in front of the file
/// must be asked to revalidate too, or it answers with its old copy (#10650). An ordinary fetch
/// asks for neither.
@Test func aFreshFetchAsksSharedCachesToRevalidate() async throws {
    FreshCaptureProtocol.requests = []
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FreshCaptureProtocol.self]
    let http = HTTPClient(session: URLSession(configuration: configuration), mirrors: GitHubMirrors())
    let list = URL(string: "https://example.com/comics/index.json")!
    _ = try await http.get(list, fresh: true)
    let staged = FileManager.default.temporaryDirectory.appendingPathComponent("fresh-\(UUID().uuidString).js")
    defer { try? FileManager.default.removeItem(at: staged) }
    _ = try await http.download(URL(string: "https://example.com/comics/source.js")!, to: staged, fresh: true, limit: 1_000_000)
    _ = try await http.get(list)
    let requests = FreshCaptureProtocol.requests
    #expect(requests.count == 3)
    for request in requests.prefix(2) {
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
        #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-cache")
        #expect(request.value(forHTTPHeaderField: "Pragma") == "no-cache")
    }
    #expect(requests.last?.value(forHTTPHeaderField: "Cache-Control") == nil)
    #expect(requests.last?.value(forHTTPHeaderField: "Pragma") == nil)
}

/// With every proxy silent, the first fresh fetch finds that out for the ones after it: they go to jsDelivr at once.
@Test func freshFetchesDoNotWaitOnDeadProxiesTwice() async throws {
    let hosts = Hosts()
    let mirrors = GitHubMirrors()
    let load: @Sendable (URL, TimeInterval) async throws -> String = { url, _ in
        await hosts.add(url)
        guard url.host()?.hasSuffix("jsdelivr.net") == true else { throw URLError(.timedOut) }
        return url.absoluteString
    }
    let file = URL(string: "https://raw.githubusercontent.com/o/r/main/index.json")!
    _ = try await mirrors.fetch(file, timeout: 25, fresh: true, load)
    let first = await hosts.list.count
    _ = try await mirrors.fetch(file, timeout: 25, fresh: true, load)
    let second = await Array(hosts.list.dropFirst(first))
    #expect(first == 5)
    #expect(second.count <= 2 && second.last?.hasSuffix("jsdelivr.net") == true)
}
