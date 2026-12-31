import Foundation
import os

/// Which of a server's two addresses answers (#2552). Everything names a server by `AListServer.address`: requests are
/// built with it, and history, favorites and covers keep it. Only what goes out is moved to the backup address, once the
/// first didn't answer, and back when the backup stops answering, so each request waits for a dead address at most once.
enum ServerAddresses {
    /// The servers on their backup address, by id and both addresses, so an edited server starts over.
    private static let onBackup = OSAllocatedUnfairLock(initialState: Set<String>())
    private static func key(_ server: AListServer, _ backup: String) -> String { [server.id, server.address, backup].joined(separator: "\n") }

    /// Nothing answered: another address may. Not a cancelled request, a refused account or a certificate, which another
    /// address wouldn't put right or shouldn't get around.
    static let unanswered: Set<URLError.Code> = [
        .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost, .secureConnectionFailed,
    ]

    static func backup(_ server: AListServer) -> String? {
        guard !server.isSMB, let backup = server.backupAddress, !backup.isEmpty, backup != server.address else { return nil }
        return backup
    }

    static func usesBackup(_ server: AListServer) -> Bool {
        guard let backup = backup(server) else { return false }
        return onBackup.withLock { $0.contains(key(server, backup)) }
    }

    private static func use(backup on: Bool, _ server: AListServer) {
        guard let backup = backup(server) else { return }
        let key = key(server, backup)
        onBackup.withLock { if on { $0.insert(key) } else { $0.remove(key) } }
        Diagnostics.shared.record(.info, "files", "server on its \(on ? "backup" : "first") address")
    }

    /// `url`, built on the server's first address, at the address in use.
    static func live(_ url: URL, _ server: AListServer) -> URL {
        guard usesBackup(server), let backup = backup(server), url.absoluteString.hasPrefix(server.address) else { return url }
        return URL(string: backup + url.absoluteString.dropFirst(server.address.count)) ?? url
    }

    /// Sends a request built on the server's first address to the one in use, and to the other when nothing answers there.
    /// The answer is bounded (`maximumBytes`, the subscription limit by default): everything asked through here is a
    /// server's JSON or XML listing, and a server answering with a stream or a file instead is refused while it is
    /// read, not held whole in memory first. An answer past the limit throws `URLError(.dataLengthExceedsMaximum)`,
    /// which is not an unanswered address, so it never sends the request to the other address.
    static func data(for request: URLRequest, of server: AListServer, session: URLSession,
                     delegate: (any URLSessionTaskDelegate)? = nil,
                     maximumBytes: Int = HTTPClient.subscriptionLimit) async throws -> (Data, URLResponse) {
        func send() async throws -> (Data, URLResponse) {
            var request = request
            request.url = request.url.map { live($0, server) }
            return try await BoundedHTTPData.load(request, session: session, maximumBytes: maximumBytes, delegate: delegate)
        }
        let before = usesBackup(server)
        do { return try await send() } catch let error as URLError where backup(server) != nil && unanswered.contains(error.code) {
            try Task.checkCancellation()
            // Another request may have found out meanwhile.
            if usesBackup(server) == before { use(backup: !before, server) }
            do { return try await send() } catch let second as URLError where unanswered.contains(second.code) {
                // Neither answers: this device is likely offline, which says nothing about the addresses.
                if usesBackup(server) != before { use(backup: before, server) }
                throw error
            }
        }
    }
}
