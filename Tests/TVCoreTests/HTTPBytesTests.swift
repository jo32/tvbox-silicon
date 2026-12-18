import Foundation
import Network
import Testing
@testable import TVCore

/// `HTTPBytes`: a body reads as `URLSession.AsyncBytes` does, and nothing uses the API that leaks. The leak itself was
/// measured with `heap` on a separate process (200 of 200 requests kept without the wrapper, none with it): from inside
/// the test process neither `allTasks` nor weak references tell a leaked request from a finished one.
@Suite(.serialized) struct HTTPBytesTests {
    /// A server on this Mac that answers at once and then sends its body until the client goes, as a live stream does.
    /// A real connection: a URLProtocol stand-in finishes its tasks another way and never showed the leak.
    final class EndlessServer: @unchecked Sendable {
        let port: UInt16
        private let listener: NWListener
        private init(_ listener: NWListener, port: UInt16) { self.listener = listener; self.port = port }

        static func start() async throws -> EndlessServer {
            let listener = try NWListener(using: .tcp)
            let queue = DispatchQueue(label: "endless.server")
            listener.newConnectionHandler = { connection in
                connection.start(queue: queue)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                    let head = Data("HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nConnection: close\r\n\r\n".utf8)
                    func send(_ data: Data) {
                        connection.send(content: data, completion: .contentProcessed { error in
                            guard error == nil, connection.state == .ready else { connection.cancel(); return }
                            queue.asyncAfter(deadline: .now() + 0.02) { send(Data(repeating: 0x47, count: 4096)) }
                        })
                    }
                    send(head)
                }
            }
            let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
                final class Flag: @unchecked Sendable { var done = false }
                let resumed = Flag()
                listener.stateUpdateHandler = { state in
                    guard !resumed.done else { return }
                    if case .ready = state, let port = listener.port?.rawValue { resumed.done = true; continuation.resume(returning: port) }
                    if case .failed(let error) = state { resumed.done = true; continuation.resume(throwing: error) }
                }
                listener.start(queue: queue)
            }
            return EndlessServer(listener, port: port)
        }

        var url: URL { URL(string: "http://127.0.0.1:\(port)/live.ts")! }
        func stop() { listener.cancel() }
    }

    private func session() -> URLSession { URLSession(configuration: .ephemeral) }

    @Test func aBodyReadInPartStillReads() async throws {
        let server = try await EndlessServer.start(), session = session()
        defer { session.invalidateAndCancel(); server.stop() }
        let (bytes, _) = try await session.httpBytes(for: URLRequest(url: server.url))
        var count = 0
        for try await byte in bytes {
            #expect(byte == 0x47)
            count += 1
            if count == 10_000 { break }
        }
        bytes.task.cancel()
        #expect(count == 10_000)
    }

    /// `URLSession.bytes(for:)` keeps a body nobody read: everything goes through `httpBytes(for:)`.
    @Test func nothingCallsTheLeakingAPI() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var offenders: [String] = []
        for folder in ["Sources", "App"] {
            let enumerator = FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)
            while let url = enumerator?.nextObject() as? URL {
                guard url.pathExtension == "swift", url.lastPathComponent != "HTTPBytes.swift" else { continue }
                let text = try String(contentsOf: url, encoding: .utf8)
                if text.contains(".bytes(for:") || text.contains(".bytes(from:") { offenders.append(url.lastPathComponent) }
            }
        }
        #expect(offenders.isEmpty, "use httpBytes(for:) instead of bytes(for:) in \(offenders)")
    }
}
