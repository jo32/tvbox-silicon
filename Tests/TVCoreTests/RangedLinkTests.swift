import Foundation
import Testing
@testable import TVCore

/// A server that ignores Range and answers every request with the whole file, as some WebDAV and NAS servers do.
/// Each test uses its own host, so tests running side by side each see only their own server and request count.
private final class NoRangeProtocol: URLProtocol, @unchecked Sendable {
    static let body = Data((0..<100_000).map { UInt8($0 % 251) })

    private struct Server: Sendable {
        var declared = true
        var delay: TimeInterval = 0
    }

    /// The servers by host and how many requests each has had: an immutable static, its contents guarded by a lock.
    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var servers: [String: Server] = [:]
        private var counts: [String: Int] = [:]

        func serve(_ host: String, declared: Bool = true, delay: TimeInterval = 0) {
            lock.withLock {
                servers[host] = Server(declared: declared, delay: delay)
                counts[host] = 0
            }
        }

        func next(_ host: String) -> Server {
            lock.withLock {
                counts[host, default: 0] += 1
                return servers[host] ?? Server()
            }
        }

        func count(_ host: String) -> Int { lock.withLock { counts[host] ?? 0 } }
    }

    private static let requests = Requests()

    static func serve(_ host: String, declared: Bool = true, delay: TimeInterval = 0) {
        requests.serve(host, declared: declared, delay: delay)
    }

    static func requestCount(_ host: String) -> Int { requests.count(host) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let server = Self.requests.next(request.url?.host() ?? "")
        if server.delay > 0 { Thread.sleep(forTimeInterval: server.delay) }
        let headers = server.declared ? ["Content-Length": "\(Self.body.count)"] : nil
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // In pieces, as a real server sends it, so a copy is streamed rather than handed over whole.
        var sent = 0
        while sent < Self.body.count {
            let piece = Self.body.subdata(in: sent..<min(Self.body.count, sent + 8_192))
            client?.urlProtocol(self, didLoad: piece)
            sent += piece.count
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func noRangeLink(_ host: String, wholeFileLimit: Int64 = RangedLink.defaultWholeFileLimit) -> RangedLink {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [NoRangeProtocol.self]
    let source = CloudStreams.Source(url: URL(string: "https://\(host)/comic.cbz")!, headers: [:], length: 0,
                                     name: "comic.cbz")
    return RangedLink(source, session: URLSession(configuration: configuration),
                      wholeFileLimit: wholeFileLimit) { source }
}

@Test func anArchiveOnAServerWithoutRangesIsReadFromTheWholeFileItSent() async throws {
    NoRangeProtocol.serve("nas.example")
    let link = noRangeLink("nas.example")
    let body = NoRangeProtocol.body
    #expect(try await link.length() == Int64(body.count))
    // The directory at the end and a page in the middle, read from the one temporary copy.
    #expect(try await link.read(Int64(body.count - 22), 22) == body.subdata(in: body.count - 22..<body.count))
    #expect(try await link.read(40_000, 1_000) == body.subdata(in: 40_000..<41_000))
    #expect(try await link.read(0, 4) == body.subdata(in: 0..<4))
    #expect(try await link.read(Int64(body.count), 10).isEmpty)
    #expect(try await link.whole() == body)
    #expect(NoRangeProtocol.requestCount("nas.example") == 1)
}

@Test func concurrentFirstReadsShareTheOneWholeFileDownload() async throws {
    // Slow enough that all eight reads are out before the first answer comes back.
    NoRangeProtocol.serve("concurrent.example", delay: 0.1)
    let link = noRangeLink("concurrent.example")
    let body = NoRangeProtocol.body
    let reads = try await withThrowingTaskGroup(of: Data.self) { group in
        for index in 0..<8 {
            group.addTask { try await link.read(Int64(index * 10_000), 1_000) }
        }
        var results: [Data] = []
        for try await result in group { results.append(result) }
        return results
    }
    #expect(reads.count == 8)
    for index in 0..<8 {
        #expect(reads.contains(body.subdata(in: index * 10_000..<index * 10_000 + 1_000)))
    }
    #expect(NoRangeProtocol.requestCount("concurrent.example") == 1)
}

@Test func aWholeFileOverTheLimitIsRefusedFromItsDeclaredSize() async throws {
    NoRangeProtocol.serve("declared.example")
    // A small injected limit, so the refusal is tested without a quarter-gigabyte body.
    let link = noRangeLink("declared.example", wholeFileLimit: 10_000)
    await #expect(throws: ComicArchiveError.noRanges) { try await link.length() }
    #expect(NoRangeProtocol.requestCount("declared.example") == 1)
}

@Test func aWholeFileOverTheLimitIsRefusedAsItArrives() async throws {
    // No declared size: the actual bytes passing the limit are what stops it, part copy deleted.
    NoRangeProtocol.serve("undeclared.example", declared: false)
    let link = noRangeLink("undeclared.example", wholeFileLimit: 10_000)
    await #expect(throws: ComicArchiveError.noRanges) { try await link.read(0, 4) }
    #expect(NoRangeProtocol.requestCount("undeclared.example") == 1)
}

/// A capped drive (115): many links read at once, never more connections than the cap.
private final class CappedProtocol: URLProtocol, @unchecked Sendable {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var active = 0
        private(set) var peak = 0
        func enter() { lock.withLock { active += 1; peak = max(peak, active) } }
        func leave() { lock.withLock { active -= 1 } }
        func reset() { lock.withLock { active = 0; peak = 0 } }
    }
    private static let counter = Counter()
    static var peak: Int { counter.peak }
    static func reset() { counter.reset() }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.counter.enter()
        Thread.sleep(forTimeInterval: 0.05)
        let body = Data(repeating: 7, count: 1_000)
        let response = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Range": "bytes 0-999/1000"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        Self.counter.leave()
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func cappedLinksNeverExceedTheDrivesConnections() async throws {
    CappedProtocol.reset()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [CappedProtocol.self]
    let session = URLSession(configuration: configuration)
    // Six archives of one capped drive, as a comic library's covers ask at once.
    let links = (0..<6).map { index in
        let source = CloudStreams.Source(url: URL(string: "https://capped.example/comic\(index).cbz")!,
                                         headers: [:], length: 1_000, name: "comic\(index).cbz", maxConnections: 2)
        return RangedLink(source, session: session) { source }
    }
    let reads = try await withThrowingTaskGroup(of: Data.self) { group in
        for link in links { group.addTask { try await link.read(0, 1_000) } }
        var results: [Data] = []
        for try await result in group { results.append(result) }
        return results
    }
    #expect(reads.count == 6)
    #expect(CappedProtocol.peak <= 2)
}
