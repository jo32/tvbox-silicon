import Foundation
import Testing
@testable import TVCore

/// A server's backup address (#2552), with hosts that answer or not as each test says.
@Suite(.serialized) struct ServerAddressesTests {
    final class Hosts: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var down: [String: URLError.Code] = [:]
        nonisolated(unsafe) static var status = 200
        nonisolated(unsafe) static var asked: [String] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let url = request.url!, host = url.host() ?? ""
            Self.asked.append(host)
            if let code = Self.down[host] { client?.urlProtocol(self, didFailWithError: URLError(code)); return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: Self.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(url.absoluteString.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Hosts.self]
        return URLSession(configuration: configuration)
    }()
    private let server: AListServer = {
        var server = AListServer(name: "Emby", address: "https://away.example/emby", kind: .emby)
        server.backupAddress = "http://home.example:8096"
        return server
    }()

    private func ask(_ server: AListServer) async throws -> String {
        let request = URLRequest(url: URL(string: server.address + "/Items/1?a=%2Fb")!)
        return String(decoding: try await ServerAddresses.data(for: request, of: server, session: session).0, as: UTF8.self)
    }
    private func reset(_ down: [String: URLError.Code] = [:]) { Hosts.down = down; Hosts.status = 200; Hosts.asked = [] }

    @Test func movesToTheAddressThatAnswersAndStaysThere() async throws {
        reset(["away.example": .cannotConnectToHost])
        #expect(try await ask(server) == "http://home.example:8096/Items/1?a=%2Fb")
        #expect(try await ask(server) == "http://home.example:8096/Items/1?a=%2Fb")
        #expect(Hosts.asked == ["away.example", "home.example", "home.example"])
        let poster = URL(string: "https://away.example/emby/Items/1/Images/Primary")!
        #expect(MediaServerArtwork.live(poster, servers: [server]).absoluteString == "http://home.example:8096/Items/1/Images/Primary")
        // And back, once the backup is the one that doesn't answer.
        reset(["home.example": .timedOut])
        #expect(try await ask(server) == "https://away.example/emby/Items/1?a=%2Fb")
        #expect(MediaServerArtwork.live(poster, servers: [server]) == poster)
    }

    @Test func neitherAnsweringLeavesTheFirstInUse() async {
        reset(["away.example": .cannotFindHost, "home.example": .timedOut])
        await #expect { try await ask(server) } throws: { ($0 as? URLError)?.code == .cannotFindHost }
        #expect(!ServerAddresses.usesBackup(server))
    }

    @Test func anAnswerOrACancelledRequestStaysAtItsAddress() async throws {
        reset(); Hosts.status = 401
        _ = try await ask(server)
        reset(["away.example": .cancelled])
        await #expect(throws: (any Error).self) { try await ask(server) }
        reset(["away.example": .serverCertificateUntrusted])
        await #expect(throws: (any Error).self) { try await ask(server) }
        #expect(!Hosts.asked.contains("home.example"))
    }

    @Test func aServerWithoutABackupAsksOnce() async {
        reset(["away.example": .timedOut])
        var plain = server
        plain.backupAddress = nil
        await #expect(throws: URLError.self) { try await ask(plain) }
        plain.backupAddress = plain.address
        await #expect(throws: URLError.self) { try await ask(plain) }
        #expect(Hosts.asked == ["away.example", "away.example"])
    }

    @Test func aBackupKeepsBothAddresses() {
        #expect(BackupServer(server).server.backupAddress == "http://home.example:8096")
    }
}
