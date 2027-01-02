import AVFoundation
import Foundation
import Network
import Testing
@testable import TVCore

/// Senplayer-style precaching: the beginning of the next episode's link is fetched while the current one
/// plays, and the relay answers from the copies at once, passing the rest through from the source.
@Suite struct StreamPrecacheTests {
    @Test func cancellingAWarmKeepsTheExistingCopy() async throws {
        let source = try await PrecacheOrigin.start(routes: ["/first.mp3": .bytes(1 << 20), "/second.mp3": .bytes(1 << 20)])
        defer { source.stop() }
        let precache = StreamPrecache()
        let first = source.url.appending(path: "first.mp3"), second = source.url.appending(path: "second.mp3")
        await precache.warm(first, headers: [:], megabytes: 1)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await precache.warm(second, headers: [:], megabytes: 1)
        }
        await cancelled.value
        #expect(await precache.served(first) != nil)
        #expect(await precache.served(second) == nil)
    }

    @Test func thePrefixAnswersAtOnceAndTheRestPassesThrough() async throws {
        let source = try await PrecacheOrigin.start(routes: ["/E01.mp4": .bytes(8 << 20)])
        defer { source.stop() }
        let precache = StreamPrecache()
        let url = source.url.appending(path: "E01.mp4")
        await precache.warm(url, headers: [:], megabytes: 4)
        let local = try #require(await precache.served(url), "no local address served for a precached link")

        // A span that crosses the prefix: the copy answers its first part, the source the rest.
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: local)
        request.setValue("bytes=0-5000000", forHTTPHeaderField: "Range")
        let (data, response) = try await session.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 206)
        #expect(data.count == 5000001)
        #expect(data == source.body("/E01.mp4")[0...5000000])

        // A span inside the prefix is answered from the copy alone.
        var inner = URLRequest(url: local)
        inner.setValue("bytes=100-299", forHTTPHeaderField: "Range")
        let (small, smallResponse) = try await session.data(for: inner)
        #expect((smallResponse as? HTTPURLResponse)?.statusCode == 206)
        #expect(small == source.body("/E01.mp4")[100...299])
    }

    /// The next episode of a drive streams from the drive itself, its beginning read from the copy: through the plugin's
    /// proxy it stood still every few seconds at 2x.
    @Test func aDriveStreamBeginsWithTheCopy() async throws {
        let source = try await PrecacheOrigin.start(routes: ["/E01.mp4": .bytes(8 << 20)])
        defer { source.stop() }
        let precache = StreamPrecache(), url = source.url.appending(path: "E01.mp4")
        await precache.warm(url, headers: [:], megabytes: 4)
        let local = try #require(await precache.served(url))
        let copy = try #require(await precache.opening(at: local)?.copy)
        for _ in 0..<100 where copy.bytes(0...(4 << 20) - 1, of: 8 << 20) == nil { try await Task.sleep(for: .milliseconds(50)) }
        // Nothing answers at the drive: what is read can only be the copy.
        let drive = CloudStreams.Source(url: URL(string: "http://127.0.0.1:9/E01")!, headers: [:], length: 8 << 20, name: "E01.bin")
        let stream = CloudByteStream(source: drive, opening: copy, refresh: { nil })
        #expect(try await stream.read(at: 3 << 20, count: 4096) == source.body("/E01.mp4")[3 << 20..<(3 << 20) + 4096])
        await stream.clear()
        #expect(copy.bytes(0...10, of: 9 << 20) == nil, "a file of another length")
        #expect(await precache.opening(at: url) == nil)
    }

    /// The bar's buffered part fell by seconds and grew back each time the player took bytes it hadn't counted yet.
    @Test func theBufferedPartDoesNotShrinkWhilePlaying() {
        #expect(PlaybackBuffer.steady([10..<74], after: [10..<78], at: 20, duration: 100) == [10..<78])
        #expect(PlaybackBuffer.steady([10..<80], after: [10..<78], at: 20, duration: 100) == [10..<80])
        #expect(PlaybackBuffer.steady([50..<60], after: [10..<40], at: 51, duration: 100) == [50..<60], "another place after a jump")
    }

    /// A plugin's proxy that sends 1 MB of any range: AVPlayer refuses the short answer (-12939), and the rescue handed
    /// it the same short answer again.
    @Test func aRescuedFileOfAServerThatCapsRangesIsSentInFull() async throws {
        let file = Data("\0\0\0\u{18}ftypmp42\0\0\0\0mp42isom".utf8) + Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })
        let origin = try await PrecacheOrigin.start(routes: ["/file.mp4": .data(file, "video/mp4")], rangeCap: 300_000)
        defer { origin.stop() }
        let rescued = try await PlaybackRescue.open(origin.url.appending(path: "file.mp4"), headers: [:], trouble: .ignoredRange)
        defer { PlaybackRescue.stop(rescued.url) }
        #expect(rescued.rung == "rescue-file")
        for (range, bytes) in [("bytes=0-", 0..<file.count), ("bytes=0-1", 0..<2), ("bytes=250000-899999", 250_000..<900_000)] {
            var request = URLRequest(url: rescued.url)
            request.setValue(range, forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession.shared.data(for: request)
            let answer = try #require(response as? HTTPURLResponse)
            #expect(answer.statusCode == 206)
            #expect(answer.value(forHTTPHeaderField: "Content-Range") == "bytes \(bytes.lowerBound)-\(bytes.upperBound - 1)/\(file.count)")
            #expect(data == file.subdata(in: bytes))
        }
    }

    @Test func aPlaylistsFirstSegmentsAreCopiedWhole() async throws {
        let first = Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 &+ 11) })
        let second = Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 &+ 97) })
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2500000\nvariant.m3u8\n"
        let media = "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\nseg0.ts\n#EXTINF:4.0,\nseg1.ts\n#EXT-X-ENDLIST\n"
        let source = try await PrecacheOrigin.start(routes: [
            "/index.m3u8": .text(master, "application/vnd.apple.mpegurl"),
            "/variant.m3u8": .text(media, "application/vnd.apple.mpegurl"),
            "/seg0.ts": .data(first, "video/mp2t"),
            "/seg1.ts": .data(second, "video/mp2t"),
        ])
        defer { source.stop() }
        let precache = StreamPrecache()
        let url = source.url.appending(path: "index.m3u8")
        await precache.warm(url, headers: [:])
        let local = try #require(await precache.served(url), "no local address served for a precached playlist")

        await precache.warm(url, headers: [:], megabytes: StreamPrecache.defaultMegabytes + 1)
        #expect(await precache.served(url) == local)
        // The relay serves the playlist with its addresses rewritten back through itself.
        let (data, response) = try await URLSession.shared.data(from: local)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("#EXT-X-STREAM-INF"))
        // Each address is a route name relative to the playlist's own relay address, never the origin's.
        #expect(!text.contains("variant.m3u8") && !text.contains(source.url.absoluteString))

        // The best variant's playlist, also served through the relay.
        let variant = try #require(text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty && !$0.hasPrefix("#") }))
        let variantAddress = local.deletingLastPathComponent().appending(path: variant)
        let (mediaData, mediaResponse) = try await URLSession.shared.data(from: variantAddress)
        #expect((mediaResponse as? HTTPURLResponse)?.statusCode == 200)

        // The first segment is answered from the copy the precache made of it.
        let mediaText = String(decoding: mediaData, as: UTF8.self)
        let segment = try #require(mediaText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty && !$0.hasPrefix("#") }))
        let address = local.deletingLastPathComponent().appending(path: segment)
        let (segmentData, segmentResponse) = try await URLSession.shared.data(from: address)
        #expect((segmentResponse as? HTTPURLResponse)?.statusCode == 200)
        #expect(segmentData == first)
    }

    /// After an auto-advance the episode plays from its warmed copy for its whole length: warming the next link, a
    /// failed warm, or the next copy queued behind it must not close it under the player (#3942).
    @Test func aCopyThePlayerTookOutlivesTheNextWarms() async throws {
        var routes: [String: PrecacheOrigin.Route] = [:]
        for number in 1...4 { routes["/E0\(number).mp4"] = .bytes(1 << 20) }
        let source = try await PrecacheOrigin.start(routes: routes)
        defer { source.stop() }
        let precache = StreamPrecache()
        let episode = (1...4).map { source.url.appending(path: "E0\($0).mp4") }

        await precache.warm(episode[0], headers: [:], megabytes: 1)
        let playing = try #require(await precache.served(episode[0]))
        // The next link is warmed while it plays; then a warm that fails at the source.
        await precache.warm(episode[1], headers: [:], megabytes: 1)
        #expect(try await Self.status(of: playing) == 206)
        await precache.warm(source.url.appending(path: "gone.mp4"), headers: [:], megabytes: 1)
        #expect(try await Self.status(of: playing) == 206)

        // The gapless queue takes the next copy while this one still plays its last seconds.
        await precache.warm(episode[2], headers: [:], megabytes: 1)
        let queued = try #require(await precache.served(episode[2]))
        #expect(try await Self.status(of: playing) == 206)
        // Two copies later, the first one's episode has long ended: it closes.
        await precache.warm(episode[3], headers: [:], megabytes: 1)
        let after = try #require(await precache.served(episode[3]))
        #expect(try await Self.status(of: playing) == 404)
        #expect(try await Self.status(of: queued) == 206)
        #expect(try await Self.status(of: after) == 206)
    }

    /// A server that ignores byte ranges sends the whole file for every span: a long file is not copied from it.
    @Test func aLongFileOfAServerWithoutRangesIsNotCopied() async throws {
        let source = try await PrecacheOrigin.start(routes: ["/long": .data(Data(count: 2 << 20), "application/octet-stream")])
        defer { source.stop() }
        let precache = StreamPrecache()
        let link = source.url.appending(path: "long")
        await precache.warm(link, headers: [:], megabytes: 1)
        #expect(await precache.served(link) == nil)
    }

    private static func status(of local: URL) async throws -> Int? {
        var request = URLRequest(url: local)
        request.setValue("bytes=0-99", forHTTPHeaderField: "Range")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode
    }
}

/// A source that answers byte ranges, the way a cloud drive's direct link does, with named files for the
/// playlists and segments of an HLS stream.
private final class PrecacheOrigin: @unchecked Sendable {
    enum Route {
        case bytes(Int)
        case text(String, String)
        case data(Data, String)
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "precache.fixture")
    private let lock = NSLock()
    private let routes: [String: (body: Data, type: String)]
    private var connections: [NWConnection] = []

    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/")! }

    private init(_ listener: NWListener, routes: [String: (body: Data, type: String)]) {
        self.listener = listener
        self.routes = routes
    }

    func body(_ path: String) -> Data { routes[path]?.body ?? Data() }
    /// Connections the source has taken: one per request, each closed after its answer.
    var requests: Int { lock.withLock { connections.count } }

    /// At most this many bytes per range, however many are asked for.
    private var rangeCap: Int64?

    static func start(routes: [String: Route], rangeCap: Int64? = nil) async throws -> PrecacheOrigin {
        let listener = try NWListener(using: .tcp, on: .any)
        let built = routes.mapValues { route -> (body: Data, type: String) in
            switch route {
            case .bytes(let size): return (Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }), "video/mp4")
            case .text(let text, let type): return (Data(text.utf8), type)
            case .data(let data, let type): return (data, type)
            }
        }
        let server = PrecacheOrigin(listener, routes: built)
        server.rangeCap = rangeCap
        listener.newConnectionHandler = { connection in
            server.lock.withLock { server.connections.append(connection) }
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { request, _, _, _ in
                server.serve(request ?? Data(), to: connection)
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class Flag: @unchecked Sendable { var done = false }
            let flag = Flag()
            listener.stateUpdateHandler = { state in
                guard !flag.done else { return }
                if case .ready = state { flag.done = true; continuation.resume() }
                if case .failed(let error) = state { flag.done = true; continuation.resume(throwing: error) }
            }
            listener.start(queue: server.queue)
        }
        return server
    }

    private func serve(_ request: Data, to connection: NWConnection) {
        let lines = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return connection.cancel() }
        let path = String(parts[1].components(separatedBy: "?")[0])
        guard let route = routes[path] else {
            connection.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        let range = lines.first { $0.lowercased().hasPrefix("range:") }?
            .dropFirst(6).trimmingCharacters(in: .whitespaces)
        var head = "HTTP/1.1 200 OK\r\nContent-Type: \(route.type)\r\nAccept-Ranges: bytes\r\nContent-Length: \(route.body.count)\r\nConnection: close\r\n\r\n"
        var body = route.body[...]
        if route.type.hasPrefix("video/"), let range, range.hasPrefix("bytes=") {
            let spec = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            if spec.count == 2, let low = Int64(spec[0].trimmingCharacters(in: .whitespaces)), low >= 0 {
                let end = min(Int64(spec[1].trimmingCharacters(in: .whitespaces)) ?? Int64(route.body.count) - 1, Int64(route.body.count) - 1,
                              rangeCap.map { low + $0 - 1 } ?? .max)
                if low <= end {
                    head = "HTTP/1.1 206 Partial Content\r\nContent-Type: \(route.type)\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(low)-\(end)/\(route.body.count)\r\nContent-Length: \(end - low + 1)\r\nConnection: close\r\n\r\n"
                    body = route.body[Int(low)...Int(end)]
                }
            }
        }
        var data = Data(head.utf8)
        data.append(body)
        connection.send(content: data, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }

    func stop() {
        listener.cancel()
        lock.withLock { connections.forEach { $0.cancel() }; connections = [] }
    }
}
