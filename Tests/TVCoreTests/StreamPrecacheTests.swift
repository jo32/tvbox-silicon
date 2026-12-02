import Foundation
import Network
import Testing
@testable import TVCore

/// Senplayer-style precaching: the first bytes of the next episode's link are fetched while the current one
/// plays, and the relay answers from the copy at once, passing the rest through from the source.
@Suite struct StreamPrecacheTests {
    @Test func aPlaylistIsNeverPrecached() {
        #expect(!StreamPrecache.precachable(URL(string: "https://drive.example/video/index.m3u8")!))
        #expect(!StreamPrecache.precachable(URL(string: "https://drive.example/video/playlist.m3u")!))
        #expect(!StreamPrecache.precachable(URL(string: "https://drive.example/video/stream.mpd")!))
        #expect(StreamPrecache.precachable(URL(string: "https://drive.example/video/E01.mp4")!))
        #expect(StreamPrecache.precachable(URL(string: "https://drive.example/play?file=E01.mkv")!))
    }

    @Test func thePrefixAnswersAtOnceAndTheRestPassesThrough() async throws {
        let source = try await RangeServer.start(size: 8 << 20)
        defer { source.stop() }
        let precache = StreamPrecache()
        let url = source.url.appending(path: "E01.mp4")
        await precache.warm(url, headers: [:])
        let local = try #require(await precache.served(url), "no local address served for a precached link")

        // A span that crosses the prefix: the copy answers its first part, the source the rest.
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: local)
        request.setValue("bytes=0-5000000", forHTTPHeaderField: "Range")
        let (data, response) = try await session.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 206)
        #expect(data.count == 5000001)
        #expect(data == source.file[0...5000000])

        // A span inside the prefix is answered from the copy alone.
        var inner = URLRequest(url: local)
        inner.setValue("bytes=100-299", forHTTPHeaderField: "Range")
        let (small, smallResponse) = try await session.data(for: inner)
        #expect((smallResponse as? HTTPURLResponse)?.statusCode == 206)
        #expect(small == source.file[100...299])
    }

    @Test func warmingAnotherLinkTakesOverTheOneCopy() async throws {
        let source = try await RangeServer.start(size: 1 << 20)
        defer { source.stop() }
        let precache = StreamPrecache()
        let first = source.url.appending(path: "E01.mp4")
        let second = source.url.appending(path: "E02.mp4")
        await precache.warm(first, headers: [:])
        await #expect(await precache.served(first) != nil)
        await precache.warm(second, headers: [:])
        await #expect(await precache.served(second) != nil)
        await #expect(await precache.served(first) == nil)
    }
}

/// A source whose server answers byte ranges, the way a cloud drive's direct link does.
private final class RangeServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "precache.fixture")
    private let lock = NSLock()
    private let file: Data
    private var connections: [NWConnection] = []

    var file: Data { file }
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/")! }

    private init(_ listener: NWListener, file: Data) {
        self.listener = listener
        self.file = file
    }

    static func start(size: Int) async throws -> RangeServer {
        let listener = try NWListener(using: .tcp, on: .any)
        let server = RangeServer(listener, file: Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }))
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
        let range = lines.first { $0.lowercased().hasPrefix("range:") }?
            .dropFirst(6).trimmingCharacters(in: .whitespaces)
        var head = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\nContent-Length: \(file.count)\r\nConnection: close\r\n\r\n"
        var body = file[...]
        if let range, range.hasPrefix("bytes=") {
            let spec = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            if spec.count == 2, let low = Int64(spec[0].trimmingCharacters(in: .whitespaces)), low >= 0 {
                let end = min(Int64(spec[1].trimmingCharacters(in: .whitespaces)) ?? Int64(file.count) - 1, Int64(file.count) - 1)
                if low <= end {
                    head = "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(low)-\(end)/\(file.count)\r\nContent-Length: \(end - low + 1)\r\nConnection: close\r\n\r\n"
                    body = file[Int(low)...Int(end)]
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
