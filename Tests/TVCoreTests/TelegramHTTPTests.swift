import Darwin
import Foundation
import Testing
@testable import TVCore

struct TelegramHTTPTests {
    private actor Source: RemuxSource {
        nonisolated let length: Int64 = 100_000
        nonisolated var transfer: (received: Int64, host: String?)? { nil }
        let stall: Bool
        var started = false
        var cancelled = false
        init(stall: Bool = false) { self.stall = stall }
        func read(at offset: Int64, count: Int) async throws -> Data {
            started = true
            if stall {
                do { try await Task.sleep(for: .seconds(60)) }
                catch { cancelled = true; throw error }
            }
            return Data((0..<count).map { UInt8((Int(offset) + $0) % 251) })
        }
        func close() async {}
    }
    @Test func originalSourceReturnsExactRange() async throws {
        let server = LocalMediaServer()
        let url = try await server.address(of: Source())
        defer { Task { await server.release(url) } }
        var request = URLRequest(url: url); request.timeoutInterval = 3
        request.setValue("bytes=1-1234", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 206)
        #expect(data == Data((1...1234).map { UInt8($0 % 251) }))
    }
    @Test func abandonedHTTPReadCancelsOldestDownloadWaiter() async throws {
        let server = LocalMediaServer(), source = Source(stall: true)
        let url = try await server.address(of: source)
        defer { Task { await server.release(url) } }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(url.port!).bigEndian
        inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }
        let request = Data("GET \(url.path) HTTP/1.1\r\nHost: localhost\r\nRange: bytes=0-99999\r\n\r\n".utf8)
        let sent = request.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
        guard sent == request.count else { throw POSIXError(.EIO) }
        for _ in 0..<100 { if await source.started { break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(await source.started)
        // AVPlayer abandons a probe/old range before its pending download completes.
        shutdown(fd, SHUT_RDWR)
        for _ in 0..<100 { if await source.cancelled { break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(await source.cancelled)
    }
}
