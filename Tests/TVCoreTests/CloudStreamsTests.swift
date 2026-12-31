import AVFoundation
import Foundation
import Testing
@testable import TVCore

struct CloudStreamsTests {
    /// A file the size of a few chunks whose bytes encode their own offset, behind a Range server.
    private func served(_ name: String, size: Int) async throws -> (url: URL, bytes: Data) {
        var bytes = Data(count: size)
        bytes.withUnsafeMutableBytes { raw in for i in 0..<size { raw[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i >> 9) } }
        bytes.replaceSubrange(0..<12, with: Data([0, 0, 0, 0x20, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D]))
        return (RangeServer.add(name, bytes), bytes)
    }

    /// A zero-byte drive file (an interrupted upload, a save that left a shell) is reported empty,
    /// not crashed on: reading its first chunk built the range 0...-1.
    @Test func aZeroByteFileIsReportedEmptyNotCrashedOn() async {
        let stream = CloudByteStream(source: .init(url: URL(string: "https://example.com/empty.mkv")!, headers: [:], length: 0, name: "empty.mkv")) { nil }
        await #expect(throws: TVError.self) { try await stream.contentType() }
    }

    @Test func hevcThatPlaysOnlyItsSoundIsRetagged() {
        func entry(_ tag: String, size: UInt32 = 120, reference: UInt8 = 1) -> Data {
            Data([UInt8(size >> 24), UInt8(size >> 16 & 0xff), UInt8(size >> 8 & 0xff), UInt8(size & 0xff)])
                + Data(tag.utf8) + Data(repeating: 0, count: 6) + Data([0, reference]) + Data(repeating: 7, count: 20)
        }
        let header = Data([0, 0, 0, 0x7a]) + Data("stsd".utf8) + Data([0, 0, 0, 0, 0, 0, 0, 1])
        #expect(CloudStreams.playableSampleEntries(header + entry("hev1")) == header + entry("hvc1"))
        #expect(CloudStreams.playableSampleEntries(entry("dvhe")) == entry("dvh1"))
        // Bytes that merely contain the letters stay as they are.
        for other in [entry("hev1", size: 40), entry("hev1", reference: 2), Data("hev1 in some text".utf8), entry("avc1"), Data("hev1".utf8)] {
            #expect(CloudStreams.playableSampleEntries(other) == other)
        }
        // A slice keeps its own indices.
        let slice = (Data(repeating: 9, count: 5) + entry("hev1")).dropFirst(5)
        #expect(CloudStreams.playableSampleEntries(slice) == entry("hvc1"))
    }

    @Test func containerComesFromTheBytesNotTheName() throws {
        let mp4 = Data([0, 0, 0, 0x20, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D])
        #expect(try CloudStreams.contentType(mp4, name: "4KXIN 192.mp3") == AVFileType.mp4.rawValue)
        let quickTime = Data([0, 0, 0, 0x14, 0x66, 0x74, 0x79, 0x70, 0x71, 0x74, 0x20, 0x20])
        #expect(try CloudStreams.contentType(quickTime, name: "a.mp4") == AVFileType.mov.rawValue)
        #expect(throws: TVError.self) { try CloudStreams.contentType(Data([0x1A, 0x45, 0xDF, 0xA3, 0, 0, 0, 0]), name: "a.mp4") }
        // A drive CDN's verification page or JSON error body is not a video (#2728).
        #expect(throws: TVError.self) { try CloudStreams.contentType(Data("<!doctype html><html>".utf8), name: "a.mp4") }
        #expect(throws: TVError.self) { try CloudStreams.contentType(Data("<html><body>verify</body>".utf8), name: "a.mp4") }
        #expect(throws: TVError.self) { try CloudStreams.contentType(Data("{\"error\": \"not found\"}".utf8), name: "a.mp4") }
        #expect(throws: TVError.self) { try CloudStreams.contentType(Data([0xEF, 0xBB, 0xBF] + Array("<head>".utf8)), name: "a.mp4") }
        #expect(try CloudStreams.contentType(Data(repeating: 0x47, count: 16), name: "a.bin") == "public.mpeg-2-transport-stream")
        #expect(try CloudStreams.contentType(Data(repeating: 1, count: 16), name: "a.mov") == AVFileType.mov.rawValue)
    }

    @Test func readsEveryByteAcrossChunksAndSeeks() async throws {
        let size = CloudByteStream.chunkSize * 5 + 12345
        let (url, bytes) = try await served("192.mp3", size: size)
        let stream = CloudByteStream(source: .init(url: url, headers: ["X-Test": "1"], length: size, name: "192.mp3"), session: RangeServer.session) { nil }
        #expect(try await stream.contentType() == AVFileType.mp4.rawValue)
        // Sequential reads, as AVPlayer delivers a to-the-end request chunk by chunk.
        var at = 0, copy = Data()
        while at < size {
            let part = try await stream.read(at: at, count: size - at)
            #expect(!part.isEmpty && part.count <= CloudByteStream.chunkSize)
            copy.append(part); at += part.count
        }
        #expect(copy == bytes)
        #expect(stream.counter.value >= Int64(size))
        // Seeks back and forth, including a read that starts just before a chunk boundary.
        for offset in [size - 7, 3, CloudByteStream.chunkSize - 2, CloudByteStream.chunkSize * 3 + 99] {
            let part = try await stream.read(at: offset, count: 64)
            #expect(part == bytes[offset..<min(size, offset + 64, (offset / CloudByteStream.chunkSize + 1) * CloudByteStream.chunkSize)])
        }
        await stream.clear()
    }

    /// A file whose audio sits far from its video is read in two places at once. Neither reader
    /// may cancel the other's chunks (the sound dropped out on Apple TV when they did).
    @Test func twoDistantReadersBothFinish() async throws {
        let chunk = CloudByteStream.chunkSize
        let size = chunk * 30
        let (url, bytes) = try await served("interleaved.mp4", size: size)
        let stream = CloudByteStream(source: .init(url: url, headers: [:], length: size, name: "interleaved.mp4"), session: RangeServer.session) { nil }
        func sequential(from start: Int, chunks: Int) async throws -> Data {
            var at = start, copy = Data()
            while at < start + chunks * chunk { let part = try await stream.read(at: at, count: start + chunks * chunk - at); copy.append(part); at += part.count }
            return copy
        }
        async let video = sequential(from: 0, chunks: 12)
        async let audio = sequential(from: chunk * 18, chunks: 12)
        #expect(try await video == bytes[0..<chunk * 12])
        #expect(try await audio == bytes[chunk * 18..<chunk * 30])
        await stream.clear()
    }

    /// Reports from 2026-10: a drive answered a range 2.5 GB into an episode with 206 and no bytes, which stopped it.
    @Test func aRangeAnsweredWithNoBytesIsAskedAgain() async throws {
        let size = CloudByteStream.chunkSize * 2 + 77
        var bytes = Data(count: size)
        bytes.withUnsafeMutableBytes { raw in for i in 0..<size { raw[i] = UInt8(truncatingIfNeeded: i &* 7 &+ i >> 11) } }
        let name = "empty-\(UUID().uuidString).mkv"
        let url = RangeServer.add(name, bytes, empty: 2)
        let stream = CloudByteStream(source: .init(url: url, headers: [:], length: size, name: name), session: RangeServer.session, parallel: 1) { nil }
        // The last chunk, so nothing is read ahead.
        #expect(try await stream.read(at: size - 16, count: 16) == bytes.suffix(16))
        #expect(RangeServer.requests(name) == 3)
        await stream.clear()
    }

    /// A CDN that ignores Range answers 200 with the whole (multi-GB) file: the read fails at the headers
    /// and the download is cancelled, not drained to the end first.
    @Test func aRangeIgnoredWithTheWholeFileIsCancelledAtOnce() async throws {
        let size = CloudByteStream.chunkSize * 4
        let name = "whole-\(UUID().uuidString).mkv"
        let url = RangeServer.add(name, Data(count: size), wholeFile: true)
        let stream = CloudByteStream(source: .init(url: url, headers: [:], length: size, name: name), session: RangeServer.session, parallel: 1) { nil }
        await #expect(throws: (any Error).self) { try await stream.read(at: 0, count: 16) }
        // The cancellation reaches the server just after the read fails, later on a busy computer.
        for _ in 0..<200 where RangeServer.cancels(name) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(RangeServer.cancels(name) >= 1)
        await stream.clear()
    }

    @Test func aDriveThatSendsPartOfARangeIsAskedForTheRest() async throws {
        let size = CloudByteStream.chunkSize + 999
        var bytes = Data(count: size)
        bytes.withUnsafeMutableBytes { raw in for i in 0..<size { raw[i] = UInt8(truncatingIfNeeded: i &* 13 &+ i >> 7) } }
        let name = "capped-\(UUID().uuidString).mkv"
        let url = RangeServer.add(name, bytes, cap: 700_000)
        let stream = CloudByteStream(source: .init(url: url, headers: [:], length: size, name: name), session: RangeServer.session, parallel: 1) { nil }
        let chunk = try await stream.read(at: 0, count: CloudByteStream.chunkSize)
        #expect(chunk == bytes.prefix(CloudByteStream.chunkSize))
        #expect(try await stream.read(at: size - 10, count: 10) == bytes.suffix(10))
        await stream.clear()
    }

    /// Issue #7306: a burst of reads refused together (115 behind an Emby server answers "115 pmt 4-2" past two) left
    /// the stream on one connection, each refusal one fewer, though the drive serves two. It reads on what the drive took.
    @Test func refusalsTogetherLeaveTheConnectionsTheDriveServes() async throws {
        let chunk = CloudByteStream.chunkSize
        let size = chunk * 24
        let bytes = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ $0 >> 9) })
        let url = RangeServer.add("two-at-once.mkv", bytes, connections: 2)
        let stream = CloudByteStream(source: .init(url: url, headers: [:], length: size, name: "two-at-once.mkv"), session: RangeServer.session) { nil }
        var at = 0, copy = Data()
        while at < chunk * 16 { let part = try await stream.read(at: at, count: chunk * 16 - at); copy.append(part); at += part.count }
        #expect(copy == bytes[0..<chunk * 16])
        #expect(RangeServer.refusals("two-at-once.mkv") > 0)
        #expect(await stream.readingConnections == 2)
        await stream.clear()
    }

    /// #9958: an MPEG-TS file named .mp4 is repackaged from the start; AVPlayer opens that container only inside HLS.
    @Test func aTransportStreamNamedMP4IsRepackaged() async throws {
        var packets = Data(count: 188 * 40)
        for packet in 0..<40 { packets[packet * 188] = 0x47 }
        let url = RangeServer.add("ts-inside.mp4", packets)
        let stream = CloudStreams.register(.init(url: url, headers: [:], length: packets.count, name: "ts-inside.mp4"), session: RangeServer.session) { nil }
        #expect(await CloudStreams.needsRemux(stream))
        CloudStreams.stop(stream)
    }

    @Test func anExpiredAddressIsResolvedAgain() async throws {
        let size = CloudByteStream.chunkSize + 10
        let (url, bytes) = try await served("a.mp4", size: size)
        let expired = url.deletingLastPathComponent().appending(path: "expired.mp4")
        let calls = CloudCounter()
        let stream = CloudByteStream(source: .init(url: expired, headers: [:], length: size, name: "a.mp4"), session: RangeServer.session) {
            calls.add(1)
            return .init(url: url, headers: [:], length: size, name: "a.mp4")
        }
        #expect(try await stream.read(at: size - 4, count: 4) == bytes[(size - 4)...])
        #expect(calls.value == 1)
        await stream.clear()
    }

    /// #10840: the piece the video needed crawled on its connection while every later one arrived, and nothing asked again.
    @Test(.timeLimit(.minutes(1))) func aCrawlingPieceIsAskedForAgain() async throws {
        let chunk = CloudByteStream.chunkSize, size = chunk * 8
        let bytes = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 / 977) })
        let url = RangeServer.add("crawl.mkv", bytes, trickle: true, pause: 40, crawl: chunk * 3)
        let stream = CloudByteStream(source: .init(url: url, headers: [:], length: size, name: "crawl.mkv"), session: RangeServer.session) { nil }
        await stream.setPatience(0.3)
        var read = Data()
        while read.count < chunk * 5 { read += try await stream.read(at: read.count, count: chunk) }
        #expect(read == bytes.prefix(read.count))
        #expect(RangeServer.starts("crawl.mkv").filter { $0 >= chunk * 3 && $0 < chunk * 4 }.count > 1)
        await stream.clear()
    }

    /// Issue #485: iOS took back the suspended app's sockets, so a bundle's proxy refuses connections on its old port.
    /// The stream asks where the proxy listens now and reads on from there, instead of failing every read.
    @Test func aRefusedLoopbackProxyMovesToItsNewPort() async throws {
        let size = CloudByteStream.chunkSize + 10
        let (url, bytes) = try await served("moved.mp4", size: size)
        // Nothing listens on the discard port here, so connecting is refused (NSURLErrorCannotConnectToHost).
        let stale = URL(string: "http://127.0.0.1:9/spider/wogg/3/proxy/quark/moved.mp4")!
        let calls = CloudCounter()
        let stream = CloudByteStream(source: .init(url: stale, headers: [:], length: size, name: "moved.mp4"), session: RangeServer.session, parallel: 1) {
            calls.add(1)
            return .init(url: url, headers: [:], length: size, name: "moved.mp4")
        }
        #expect(try await stream.read(at: size - 4, count: 4) == bytes[(size - 4)...])
        #expect(calls.value == 1)
        #expect(RangeServer.requests("moved.mp4") == 1)
        await stream.clear()
    }

}

/// Serves registered bytes for https://cloud.test/<name> with HTTP Range, in memory, so these
/// tests share no server or port with other suites. Unknown names answer 404 (an expired link).
final class RangeServer: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var files: [String: Data] = [:]
    nonisolated(unsafe) private static var restOfFile: Set<String> = []
    /// Files whose CDN ignores Range (200, whole file) or answers `Content-Range: bytes a-b/*`.
    nonisolated(unsafe) private static var wholeFile: Set<String> = []
    nonisolated(unsafe) private static var starTotal: Set<String> = []
    nonisolated(unsafe) private static var counts: [String: Int] = [:]
    /// Answers a drive gives now and then: `empty` ranges with no bytes, then at most `cap` bytes per range.
    nonisolated(unsafe) private static var faults: [String: (empty: Int, cap: Int?)] = [:]
    /// Files whose bytes come in small pieces, a little apart, and how many of their connections still break off halfway.
    nonisolated(unsafe) private static var trickles: [String: Int] = [:]
    /// Milliseconds between those pieces, for files slower than the usual 3.
    nonisolated(unsafe) private static var pauses: [String: Int] = [:]
    /// The start of the range whose first request brings a byte at a time.
    nonisolated(unsafe) private static var crawls: [String: Int] = [:]
    /// Files that answer at most this many requests at once, each a little later, and refuse the rest with 403 (115's CDN).
    nonisolated(unsafe) private static var limits: [String: Int] = [:]
    nonisolated(unsafe) private static var active: [String: Int] = [:]
    nonisolated(unsafe) private static var refused: [String: Int] = [:]
    nonisolated(unsafe) private static var cancelled: [String: Int] = [:]
    nonisolated(unsafe) private static var rangeStarts: [String: [Int]] = [:]
    /// Whether this request was answered, so a stop before that is a cancel.
    private var answered = false
    static let configuration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RangeServer.self]
        return configuration
    }()
    static let session = URLSession(configuration: configuration)
    /// `restOfFile` answers every range with everything from its start, as a plugin's drive proxy does.
    static func add(_ name: String, _ data: Data, restOfFile: Bool = false, empty: Int = 0, cap: Int? = nil, connections: Int? = nil,
                    trickle: Bool = false, breaks: Int = 0, wholeFile: Bool = false, starTotal: Bool = false, pause: Int? = nil, crawl: Int? = nil) -> URL {
        lock.withLock {
            crawls[name] = crawl
            pauses[name] = pause
            if trickle { trickles[name] = breaks }
            files[name] = data
            if wholeFile { Self.wholeFile.insert(name); trickles[name] = 0 }
            if starTotal { Self.starTotal.insert(name) }
            if restOfFile { Self.restOfFile.insert(name) }
            if empty > 0 || cap != nil { faults[name] = (empty, cap) }
            if let connections { limits[name] = connections }
        }
        return URL(string: "https://cloud.test/\(name)")!
    }
    /// Where each range asked of a file began.
    static func starts(_ name: String) -> [Int] { lock.withLock { rangeStarts[name, default: []] } }
    /// How many requests a file was asked for.
    static func requests(_ name: String) -> Int { lock.withLock { counts[name, default: 0] } }
    /// How many requests a file with a connection limit refused.
    static func refusals(_ name: String) -> Int { lock.withLock { refused[name, default: 0] } }
    /// How many requests to a file with a connection limit were cancelled before their answer.
    static func cancels(_ name: String) -> Int { lock.withLock { cancelled[name, default: 0] } }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "cloud.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let client else { return }
        let name = url.lastPathComponent
        let (file, toEnd, fault, limited, refuse, whole, star) = Self.lock.withLock {
            Self.counts[name, default: 0] += 1
            let fault = Self.faults[name]
            if let fault, fault.empty > 0 { Self.faults[name]?.empty -= 1 }
            let limit = Self.limits[name]
            let refuse = limit.map { Self.active[name, default: 0] >= $0 } ?? false
            if refuse { Self.refused[name, default: 0] += 1 } else if limit != nil { Self.active[name, default: 0] += 1 }
            return (Self.files[name], Self.restOfFile.contains(name), fault, limit != nil, refuse,
                    Self.wholeFile.contains(name), Self.starTotal.contains(name))
        }
        if refuse {
            let body = Data("{\"state\":false,\"msg\":\"too many connections\"}".utf8)
            client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "\(body.count)"])!, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: body)
            client.urlProtocolDidFinishLoading(self); return
        }
        guard let data = file else {
            client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: [:])!, cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(self); return
        }
        var range = 0..<data.count, status = 200
        if !whole, let header = request.value(forHTTPHeaderField: "Range"), let match = header.firstMatch(of: /^bytes=(\d+)-(\d*)$/),
           let first = Int(match.1), first < data.count {
            let last = toEnd ? data.count - 1 : Int(match.2) ?? data.count - 1
            range = first..<min(data.count, last + 1, fault?.cap.map { first + $0 } ?? Int.max); status = 206
            Self.lock.withLock { Self.rangeStarts[name, default: []].append(first) }
        }
        if status == 206, let fault, fault.empty > 0 {
            let headers = ["Content-Length": "0", "Content-Range": "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(data.count)"]
            client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            client.urlProtocolDidFinishLoading(self); return
        }
        var headers = ["Content-Length": "\(range.count)", "Content-Type": "application/octet-stream"]
        if status == 206 { headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(star ? "*" : String(data.count))" }
        let breaks = Self.lock.withLock {
            guard let left = Self.trickles[name] else { return Int?.none }
            if left > 0 { Self.trickles[name] = left - 1 }
            return left
        }
        if let breaks {
            client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            let body = data.subdata(in: range)
            let crawls = Self.lock.withLock { () -> Bool in
                guard Self.crawls[name] == range.lowerBound else { return false }
                Self.crawls[name] = nil; return true
            }
            let piece = crawls ? 1 : 128 * 1024
            let end = breaks > 0 ? body.count / 2 : body.count
            let pause = Self.lock.withLock { Self.pauses[name] ?? 3 }
            let release = { if limited { RangeServer.lock.withLock { RangeServer.active[name, default: 1] -= 1 } } }
            func send(_ at: Int) {
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(pause)) { [self] in
                    guard let client = self.client else { release(); return }
                    if at >= end {
                        release()
                        if breaks > 0 { client.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)) }
                        else { RangeServer.lock.withLock { self.answered = true }; client.urlProtocolDidFinishLoading(self) }
                        return
                    }
                    client.urlProtocol(self, didLoad: body.subdata(in: at..<min(end, at + piece)))
                    send(at + piece)
                }
            }
            send(0); return
        }
        guard limited else {
            client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: data.subdata(in: range))
            client.urlProtocolDidFinishLoading(self); return
        }
        // Held open for a while, so the stream's other connections overlap it.
        let body = data.subdata(in: range)
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(40)) { [self, status, headers] in
            RangeServer.lock.withLock { self.answered = true }
            if let client = self.client {
                client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
                client.urlProtocol(self, didLoad: body)
                client.urlProtocolDidFinishLoading(self)
            }
            RangeServer.lock.withLock { RangeServer.active[name, default: 1] -= 1 }
        }
    }
    override func stopLoading() {
        guard let name = request.url?.lastPathComponent else { return }
        Self.lock.withLock { if (Self.limits[name] != nil || Self.wholeFile.contains(name)), !answered { Self.cancelled[name, default: 0] += 1 } }
    }
}
