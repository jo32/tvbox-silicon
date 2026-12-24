import Foundation
import Network
import os
import SMBClient

/// SMB shares in Cloud Files: the file sharing a NAS (Synology, QNAP, 极空间, 绿联, 飞牛), a Windows PC or a Mac turns
/// on, at `smb://host/share/folder`. Its top folder lists the server's shares. Files play through `CloudStreams` from
/// a loopback address (`SMBRelay`) that reads the bytes asked for from the share, so ranged reads, read-ahead and
/// `Remux` work as for any drive. Vendor/SMBClient speaks SMB 2.0.2 and 2.1; `SMB1Client` speaks SMB 1 to servers that
/// have nothing newer (older NAS and router firmware, Windows XP).
public actor SMB {
    public static let shared = SMB()
    /// One connection per server, account and share; a broken one is replaced on the next call.
    private var connections: [String: SMBConnection] = [:]
    private var opening: [String: Task<SMBConnection, Error>] = [:]

    /// The share at an `smb://` address, checked with the account given. The address's first folder is the share
    /// and the rest is where browsing starts; with no share, browsing starts at the list of shares. Nil for an
    /// address that isn't `smb:`.
    public func probe(_ url: URL, username: String = "", password: String = "") async throws -> AListServer? {
        guard let (address, root) = Self.split(url), let host = url.host(percentEncoded: false) else { return nil }
        let server = AListServer(name: host, address: address, root: root,
                                 username: username, password: password, kind: .smb)
        try await check(server)
        return server
    }

    /// Checks a share before it is saved: its first folder lists with the account given.
    public func check(_ server: AListServer) async throws {
        _ = try await list(server, path: server.root)
    }

    func list(_ server: AListServer, path: String) async throws -> [CloudFile] {
        let folder = AListServer.folder(path)
        guard let (share, inside) = Self.share(of: folder) else {
            return try await run(server, share: nil) { client in
                // Disk shares only: not printers, IPC$, or hidden admin shares such as C$. Some servers end names with a NUL.
                try await client.shares().compactMap { share in
                    let name = share.name.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                    guard share.type & 0x0FFF_FFFF == 0, share.type & 0x8000_0000 == 0, !name.isEmpty, !name.hasSuffix("$") else { return nil }
                    return CloudFile(id: "/" + name, name: name, isFolder: true)
                }
            }
        }
        return try await run(server, share: share) { client in
            try await client.list(inside).compactMap { file in
                // "." and "..", and what Finder and Windows keep out of sight (.DS_Store, $RECYCLE.BIN, desktop.ini).
                guard file.name != ".", file.name != "..", !file.name.hasPrefix("."), !file.isHidden, !file.isSystem else { return nil }
                return CloudFile(id: folder + "/" + file.name, name: file.name, isFolder: file.isFolder,
                                 size: Int64(clamping: file.size), modified: file.modified)
            }
        }
    }

    func stream(_ server: AListServer, path: String, name: String) async throws -> URL {
        guard CloudFile.playsOriginal(name) else { throw CloudFilesError.unsupportedFormat((name as NSString).pathExtension) }
        let source = try await source(server, path: path, name: name)
        // Two reads at a time: they take turns on the share's one connection anyway.
        return CloudStreams.register(source, parallel: 2) { [self] in try? await self.source(server, path: path, name: name) }
    }

    func source(_ server: AListServer, path: String, name: String) async throws -> CloudStreams.Source {
        guard let (share, inside) = Self.share(of: AListServer.folder(path)), !inside.isEmpty else { throw TVError.invalidURL }
        let size = try await run(server, share: share) { try await $0.size(inside) }
        let url = try await SMBRelay.shared.address(server: server, path: AListServer.folder(path), length: Int64(clamping: size), name: name)
        return CloudStreams.Source(url: url, headers: [:], length: Int(clamping: size), name: name)
    }

    /// Up to `length` bytes of the file at `path` from `offset`; fewer at its end.
    func read(_ server: AListServer, path: String, offset: Int64, length: Int) async throws -> Data {
        guard let (share, inside) = Self.share(of: path), !inside.isEmpty else { throw TVError.invalidURL }
        return try await using(server, share: share) { try await $0.read(inside, offset: UInt64(offset), length: UInt32(length)) }
    }

    private nonisolated func run<T: Sendable>(_ server: AListServer, share: String?, _ body: sending @escaping (any SMBShareClient) async throws -> T) async throws -> T {
        do {
            return try await using(server, share: share) { try await $0.run(body) }
        } catch {
            throw Self.failure(error, server: server, share: share)
        }
    }

    /// `work` on the share's connection. One kept from earlier that fails other than by the server's refusal (servers
    /// close sessions idle for some minutes) is replaced, and `work` tried once more on the new one.
    private nonisolated func using<T: Sendable>(_ server: AListServer, share: String?,
                                                _ work: sending @escaping (SMBConnection) async throws -> T) async throws -> T {
        let (current, fresh) = try await connection(server, share: share)
        do {
            return try await work(current)
        } catch where !fresh && !Self.refused(error) && !Task.isCancelled {
            Diagnostics.shared.record(.info, "files", "smb connection dropped; again on a new one")
            return try await work(connection(server, share: share).connection)
        }
    }

    /// Closes every connection's socket, as a server does to sessions left idle (tests).
    func dropConnections() {
        connections.values.forEach { $0.drop() }
    }

    /// The share's connection, and whether it was opened just now.
    private func connection(_ server: AListServer, share: String?) async throws -> (connection: SMBConnection, fresh: Bool) {
        let key = [server.address, server.username, server.password, share ?? ""].joined(separator: "\u{1}")
        if let connection = connections[key], !connection.isBroken { return (connection, false) }
        if let task = opening[key] { return (try await task.value, true) }
        let task = Task { try await SMBConnection.open(server, share: share) }
        opening[key] = task
        defer { opening[key] = nil }
        do {
            let connection = try await task.value
            connections[key] = connection
            return (connection, true)
        } catch {
            throw Self.failure(error, server: server, share: share)
        }
    }

    /// Whether the server answered with a status (a refused account, a missing file), as opposed to the connection failing.
    nonisolated static func refused(_ error: Error) -> Bool { error is ErrorResponse || (error is SMB1Status && error as? SMB1Status != .malformed) }

    /// Whether the share's connection speaks SMB 1 (tests).
    func speaksSMB1(_ server: AListServer, share: String?) async throws -> Bool {
        try await connection(server, share: share).connection.isSMB1
    }

    /// What the viewer is told: a refused account or share in words, anything else as the network said it.
    nonisolated static func failure(_ error: Error, server: AListServer, share: String?) -> Error {
        guard let code = (error as? ErrorResponse)?.header.status ?? (error as? SMB1Status).flatMap({ $0 == .malformed ? nil : $0.code }) else {
            if error is TVError || error is CloudFilesError { return error }
            Diagnostics.shared.record(.warning, "files", "smb failed \(String(describing: error).prefix(120))")
            // Nothing listening, no route, no such name, or no answer in time (`SMBConnection.run` let it go).
            if error is ConnectionError || error is NWError {
                return TVError.unsupported(L10n.text("No SMB server answered at %@. Check the address, and that the server has SMB file sharing turned on.", server.name))
            }
            return error
        }
        let status = NTStatus(code)
        Diagnostics.shared.record(.warning, "files", "smb status=\(String(code, radix: 16))")
        switch status {
        case .logonFailure where !server.username.isEmpty:
            return TVError.unsupported(L10n.text("%@ didn't accept the user name and password.", server.name))
        case .logonFailure: return CloudFilesError.signInRequired(server.name)
        case .accessDenied where server.username.isEmpty: return CloudFilesError.signInRequired(server.name)
        case .accessDenied:
            return TVError.unsupported(L10n.text("This account can't open this folder on %@.", server.name))
        case .badNetworkName:
            return TVError.unsupported(L10n.text("%@ has no share named %@.", server.name, share ?? ""))
        case .objectNameNotFound, .objectPathNotFound:
            return TVError.http(404)
        default:
            return error
        }
    }

    /// `smb://host[:port]` and the folder browsing starts in, from an address such as `smb://nas.local/video/films`.
    /// Windows' `\\host\share` form is taken too.
    nonisolated static func split(_ url: URL) -> (address: String, root: String)? {
        guard url.scheme?.lowercased() == "smb", let host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        let address = "smb://" + (host.contains(":") ? "[\(host)]" : host) + (url.port.map { ":\($0)" } ?? "")
        return (address, AListServer.folder(url.path(percentEncoded: false)))
    }

    /// An address the viewer typed as `smb://...` or `\\host\share\folder`, or nil for any other.
    public nonisolated static func address(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix(#"\\"#) { text = "smb:" + text.replacingOccurrences(of: #"\"#, with: "/") }
        guard text.lowercased().hasPrefix("smb://") else { return nil }
        let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.union(CharacterSet(charactersIn: "@:[]"))) ?? text
        return URL(string: encoded)
    }

    /// The share a path is in and the path inside it ("" for its top), or nil at the list of shares.
    nonisolated static func share(of path: String) -> (share: String, inside: String)? {
        let parts = path.split(separator: "/").map(String.init)
        guard let share = parts.first else { return nil }
        return (share, parts.dropFirst().joined(separator: "/"))
    }
}

/// What a share's connection does, in SMB 2 (`SMB2Share`) or SMB 1 (`SMB1Client`).
protocol SMBShareClient: AnyObject {
    /// Signs in and opens the share (with no share, the server's IPC$ for its list of shares). False when the server
    /// answered in another dialect.
    func login(user: String?, password: String?, domain: String?, share: String?) async throws -> Bool
    func shares() async throws -> [(name: String, type: UInt32)]
    func list(_ path: String) async throws -> [SMBEntry]
    func size(_ path: String) async throws -> UInt64
    /// Up to `length` bytes from `offset`; fewer at the file's end.
    func read(_ path: String, offset: UInt64, length: UInt32) async throws -> Data
    /// Closes the socket and nothing else: the next call finds out.
    func disconnect()
}

struct SMBEntry: Sendable {
    let name: String
    let isFolder: Bool
    let isHidden: Bool
    let isSystem: Bool
    let size: UInt64
    let modified: Date?
}

/// One signed-in connection to a share, or to the server's list of shares. Its session numbers messages as it makes
/// them, so calls take turns. A call that hangs (a NAS gone to sleep) is cut off and the connection let go.
final class SMBConnection: @unchecked Sendable {
    private let turn = Semaphore(value: 1)
    private let lock = NSLock()
    private var broken = false
    private var current: any SMBShareClient
    /// Servers that answered in SMB 2, asked in it straight away from then on.
    private static let speakSMB2 = OSAllocatedUnfairLock(initialState: Set<String>())

    var isBroken: Bool { lock.withLock { broken } }
    var isSMB1: Bool { client is SMB1Client }
    private var client: any SMBShareClient { lock.withLock { current } }

    private init(client: any SMBShareClient) { current = client }

    static func open(_ server: AListServer, share: String?) async throws -> SMBConnection {
        guard let url = URL(string: server.address), let host = url.host(percentEncoded: false) else { throw TVError.invalidURL }
        let port = url.port ?? 445
        // DOMAIN\user, as Windows takes it.
        let parts = server.username.split(separator: "\\", maxSplits: 1).map(String.init)
        let (domain, user) = parts.count == 2 ? (parts[0], parts[1]) : (nil, server.username)
        let password = user.isEmpty ? nil : server.password
        // Asked in SMB 1 first, offering SMB 2 as well, as Windows asks: a server that answers in SMB 2 is signed in to
        // with Vendor/SMBClient instead.
        let smb2 = speakSMB2.withLock { $0.contains(server.address) }
        let connection = SMBConnection(client: smb2 ? SMB2Share(host: host, port: port) : SMB1Client(host: host, port: port))
        let login = { (client: any SMBShareClient) in
            try await client.login(user: user.isEmpty ? nil : user, password: password, domain: domain, share: share)
        }
        if try await connection.run(timeout: .seconds(15), login) { return connection }
        speakSMB2.withLock { _ = $0.insert(server.address) }
        connection.lock.withLock { connection.current = SMB2Share(host: host, port: port) }
        _ = try await connection.run(timeout: .seconds(15), login)
        return connection
    }

    /// Runs `body` when no other call is using the connection. A failure other than the server's refusal (a dropped or
    /// timed-out connection) breaks it for good.
    func run<T>(timeout: Duration = .seconds(30), _ body: (any SMBShareClient) async throws -> T) async throws -> T {
        await turn.wait()
        let watchdog = Task { [self] in
            try await Task.sleep(for: timeout)
            breakOff()
        }
        do {
            guard !isBroken else { throw ConnectionError.disconnected }
            let value = try await body(client)
            watchdog.cancel()
            await turn.signal()
            return value
        } catch {
            watchdog.cancel()
            if !SMB.refused(error) { breakOff() }
            await turn.signal()
            throw error
        }
    }

    func read(_ path: String, offset: UInt64, length: UInt32) async throws -> Data {
        try await run { try await $0.read(path, offset: offset, length: length) }
    }

    /// Closes the socket and nothing else: the next call finds out.
    func drop() { client.disconnect() }

    private func breakOff() {
        lock.withLock { broken = true }
        client.disconnect()
    }
}

/// SMB 2.0.2 and 2.1, through Vendor/SMBClient.
final class SMB2Share: SMBShareClient {
    private let client: SMBClient
    /// Files open for reading, newest last: a video's reads keep its handle instead of opening it per read.
    private var readers: [(path: String, reader: FileReader)] = []

    init(host: String, port: Int) { client = SMBClient(host: host, port: port) }

    func login(user: String?, password: String?, domain: String?, share: String?) async throws -> Bool {
        try await client.login(username: user, password: password, domain: domain)
        if let share { try await client.connectShare(share) }
        return true
    }

    func shares() async throws -> [(name: String, type: UInt32)] {
        try await client.listShares().map { ($0.name, $0.type.rawValue) }
    }

    func list(_ path: String) async throws -> [SMBEntry] {
        try await client.listDirectory(path: path).map {
            SMBEntry(name: $0.name, isFolder: $0.isDirectory, isHidden: $0.isHidden, isSystem: $0.isSystem, size: $0.size, modified: $0.lastWriteTime)
        }
    }

    func size(_ path: String) async throws -> UInt64 { try await client.fileStat(path: path).size }

    func read(_ path: String, offset: UInt64, length: UInt32) async throws -> Data {
        let reader: FileReader
        if let index = readers.firstIndex(where: { $0.path == path }) {
            reader = readers.remove(at: index).reader
        } else {
            reader = client.fileReader(path: path)
            if readers.count >= 4 { try? await readers.removeFirst().reader.close() }
        }
        readers.append((path, reader))
        return try await reader.read(offset: offset, length: length)
    }

    func disconnect() { client.session.disconnect() }
}

/// Serves SMB files to the player over loopback, behind a per-launch token, with ranges: `CloudStreams` reads them as
/// it reads a drive's links. iOS takes a suspended app's listening sockets; the stream's refresh then asks for the
/// file's address again, which listens anew.
actor SMBRelay {
    static let shared = SMBRelay()
    private let token = UUID().uuidString.lowercased()
    private let queue = DispatchQueue(label: "tvbox.smb.relay")
    private var listener: NWListener?
    private var base: URL?
    private var starting: Task<URL, Error>?
    /// The files served, by number; one number per server and path.
    private var files: [Int: (server: AListServer, path: String, length: Int64)] = [:]
    private var numbers: [String: Int] = [:]

    func address(server: AListServer, path: String, length: Int64, name: String) async throws -> URL {
        let key = server.id + "\n" + server.address + "\n" + path
        let number = numbers[key] ?? (files.count + 1)
        numbers[key] = number; files[number] = (server, path, length)
        let base = try await start()
        // The name goes last, for its extension.
        return base.appending(path: "\(number)").appending(path: name.isEmpty ? "file" : name)
    }

    private func file(_ number: Int) -> (server: AListServer, path: String, length: Int64)? { files[number] }

    private func start() async throws -> URL {
        // iOS takes back a suspended app's listening sockets, and the listener may still say it is ready while its port
        // refuses: a stream opened after a pause in the background got the dead address (#9470).
        if let base, let current = listener, current.state == .ready {
            guard await PlaybackFailure.loopbackPortRefuses(base) else { return base }
            // Another caller may have replaced it meanwhile.
            guard listener === current else { return try await start() }
        }
        if let starting { return try await starting.value }
        listener?.cancel(); listener = nil; base = nil
        let task = Task { try await self.listen() }
        starting = task
        defer { starting = nil }
        let address = try await task.value
        base = address
        return address
    }

    private func listen() async throws -> URL {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: parameters)
        listener = server
        let token = token
        server.newConnectionHandler = { connection in
            connection.start(queue: .global(qos: .userInitiated))
            Self.receive(connection, buffer: Data(), token: token)
        }
        let ready = OneShot<URL>()
        return try await withCheckedThrowingContinuation { continuation in
            ready.set(continuation)
            server.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard let port = server.port else { return }
                    ready.resume(.success(URL(string: "http://127.0.0.1:\(port.rawValue)/\(token)/")!))
                case .failed(let error): ready.resume(.failure(error))
                case .cancelled: ready.resume(.failure(CancellationError()))
                default: break
                }
            }
            server.start(queue: queue)
        }
    }

    private nonisolated static func receive(_ connection: NWConnection, buffer: Data, token: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, complete, error in
            var bytes = buffer
            if let data { bytes.append(data) }
            if bytes.range(of: Data("\r\n\r\n".utf8)) != nil { Task { await serve(connection, request: bytes, token: token) } }
            else if error != nil || complete || bytes.count > 16384 { connection.cancel() }
            else { receive(connection, buffer: bytes, token: token) }
        }
    }

    private static func serve(_ connection: NWConnection, request: Data, token: String) async {
        defer { connection.cancel() }
        let lines = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
        let fields = (lines.first ?? "").split(separator: " ")
        guard fields.count >= 2, fields[0] == "GET" || fields[0] == "HEAD" else { _ = await send(connection, status: 405); return }
        let parts = fields[1].split(separator: "?")[0].split(separator: "/")
        guard parts.count >= 2, parts[0] == token, let number = Int(parts[1]), let file = await shared.file(number) else {
            _ = await send(connection, status: 404); return
        }
        let header = lines.first { $0.lowercased().hasPrefix("range: bytes=") }?.lowercased()
        let size = file.length
        guard let (range, status) = LocalMediaServer.span(header, size: size) else {
            _ = await send(connection, status: 416, extra: "Content-Range: bytes */\(size)\r\n"); return
        }
        let extra = status == 206 ? "Content-Range: bytes \(range.lowerBound)-\(range.upperBound)/\(size)\r\n" : ""
        guard await send(connection, status: status, length: size == 0 ? 0 : range.count, extra: extra), fields[0] == "GET", size > 0 else { return }
        var position = range.lowerBound
        while position <= range.upperBound {
            // 1 MB at a time: a player that jumps elsewhere closes the connection, and the next write says so.
            let count = Int(min(range.upperBound - position + 1, 1 << 20))
            guard let data = try? await SMB.shared.read(file.server, path: file.path, offset: position, length: count), !data.isEmpty,
                  await write(connection, data) else { return }
            position += Int64(data.count)
        }
    }

    private static func send(_ connection: NWConnection, status: Int, length: Int = 0, extra: String = "") async -> Bool {
        let reason = [200: "OK", 206: "Partial Content", 404: "Not Found", 405: "Method Not Allowed", 416: "Range Not Satisfiable"][status] ?? "Error"
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/octet-stream\r\nContent-Length: \(length)\r\nAccept-Ranges: bytes\r\n\(extra)Connection: close\r\n\r\n"
        return await write(connection, Data(header.utf8))
    }

    private static func write(_ connection: NWConnection, _ data: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { error in continuation.resume(returning: error == nil) })
        }
    }
}
