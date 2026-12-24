import CryptoKit
import Foundation
import Network
import SMBClient

/// A status an SMB 1 server answered with, in NT form (old DOS-style codes are translated).
struct SMB1Status: Error, Equatable {
    let code: UInt32
    /// An answer that doesn't read as SMB 1.
    static let malformed = SMB1Status(code: 0xC000_0001)
}

/// SMB 1 ("NT LM 0.12", also called CIFS), for servers that speak nothing newer: router and older NAS firmware,
/// Windows XP, Samba set to `server max protocol = NT1`. Vendor/SMBClient speaks only SMB 2, so this asks first: its
/// NEGOTIATE offers SMB 1 and SMB 2, as Windows' does, and a server that answers in SMB 2 is left to Vendor/SMBClient.
/// It does what Cloud Files needs: NTLMv2 sign-in (signed where the server requires it), the list of shares (srvsvc
/// NetrShareEnum through the IPC$ pipe), folder listings (TRANS2 FIND_FIRST2/FIND_NEXT2) and reads (READ_ANDX).
/// Calls take turns (`SMBConnection`), so one request is out at a time.
final class SMB1Client: SMBShareClient, @unchecked Sendable {
    private let host: String
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "tvbox.smb1", qos: .userInitiated)
    private var mid: UInt16 = 0
    private var uid: UInt16 = 0
    private var tid: UInt16 = 0
    /// Unicode, NT status codes, long names, extended security (cleared for a server without it).
    private var flags2: UInt16 = 0xC841
    private var maxBuffer = 4356
    private var sessionKey: UInt32 = 0
    private var signingKey: Data?
    private var sequence: UInt32 = 0
    /// Bytes per READ_ANDX: up to 1 MB where the server takes large reads, else what fits in its buffer.
    private var readSize = 61440
    /// Files open for reading, newest last: a video's reads keep its handle instead of opening it per read.
    private var files: [(path: String, fid: UInt16, size: UInt64)] = []

    init(host: String, port: Int) {
        self.host = host
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? 445, using: .tcp)
    }

    func login(user: String?, password: String?, domain: String?, share: String?) async throws -> Bool {
        try await connect()
        guard let server = await negotiate() else {
            disconnect()
            return false
        }
        try await sessionSetup(server, user: user ?? "", password: password ?? "", domain: domain)
        try await treeConnect(share ?? "IPC$")
        return true
    }

    func disconnect() { connection.cancel() }

    // MARK: Sign-in

    private struct Server {
        let securityMode: UInt8
        let challenge: Data
        let domain: String
    }

    /// The server's terms, or nil when it answered in SMB 2, didn't take SMB 1, or didn't answer in 5 s.
    private func negotiate() async -> Server? {
        var dialects = Data()
        for dialect in ["NT LM 0.12", "SMB 2.002", "SMB 2.???"] {
            dialects.append(2)
            dialects.append(contentsOf: Data(dialect.utf8))
            dialects.append(0)
        }
        let timer = Task { [self] in
            try await Task.sleep(for: .seconds(5))
            connection.cancel()
        }
        defer { timer.cancel() }
        guard let mid = try? await send(Command.negotiate, words: Data(), bytes: dialects),
              let reply = try? await reply(mid), reply.words.count == 34, u16(reply.words, 0) == 0 else { return nil }
        let words = reply.words
        let capabilities = u32(words, 19)
        // NT_SMBS: the server takes NT_CREATE_ANDX and TRANS2, which everything here uses.
        guard capabilities & 0x10 != 0 else { return nil }
        maxBuffer = Int(u32(words, 7))
        sessionKey = u32(words, 15)
        if capabilities & 0x8000_0000 == 0 { flags2 &= ~0x0800 }
        readSize = capabilities & 0x4000 != 0 ? 1 << 20 : max(1024, min(maxBuffer - 64, 61440))
        // Without extended security: the challenge, then the server's domain (workgroup).
        let length = Int(words[words.startIndex + 33])
        let bytes = reply.bytes
        let challenge = capabilities & 0x8000_0000 == 0 && bytes.count >= length ? Data(bytes.prefix(length)) : Data()
        let domain = challenge.isEmpty ? "" : string(Data(bytes.dropFirst(length)), unicode: u16(reply.raw, 10) & 0x8000 != 0)
        return Server(securityMode: words[words.startIndex + 2], challenge: challenge, domain: domain)
    }

    private func sessionSetup(_ server: Server, user: String, password: String, domain: String?) async throws {
        let signing = server.securityMode & 0x08 != 0
        if signing { flags2 |= 0x0004 }
        // Unicode, large files, NT SMBs, NT status codes, large reads, and extended security when the server has it.
        let extended = flags2 & 0x0800 != 0
        let capabilities: UInt32 = 0x4 | 0x8 | 0x10 | 0x40 | 0x4000 | (extended ? 0x8000_0000 : 0)
        var words = SMB1Writer()
        words.u8(0xFF); words.u8(0); words.u16(0)
        words.u16(61440); words.u16(1); words.u16(1); words.u32(sessionKey)
        guard extended else {
            // NTLMv2 against the negotiated challenge; with no account (or share-level security), no response: a guest.
            let account = !user.isEmpty && server.securityMode & 0x01 != 0 && server.challenge.count == 8
            let key = Self.ntowfv2(user: user, password: password, domain: domain ?? server.domain)
            let client = NTLMCrypto.randomBytes(count: 8)
            let blob = Self.ntlmv2Blob(targetInfo: Data(count: 4))
            let proof = NTLMCrypto.hmacMD5(key: key, data: server.challenge + blob)
            let lm = account ? NTLMCrypto.hmacMD5(key: key, data: server.challenge + client) + client : Data()
            let nt = account ? proof + blob : Data()
            words.u16(UInt16(lm.count)); words.u16(UInt16(nt.count)); words.u32(0); words.u32(capabilities)
            var bytes = lm + nt
            if (32 + 1 + words.data.count + 2 + bytes.count) % 2 == 1 { bytes.append(0) }
            bytes += utf16z(account ? user : "") + utf16z(account ? domain ?? server.domain : "") + utf16z("") + utf16z("")
            let reply = try await call(Command.sessionSetup, words: words.data, bytes: bytes)
            uid = reply.uid
            // [MS-CIFS] 3.2.5.3: the signing key is the session key and the NT response.
            if signing, account, u16(reply.words, 4) & 1 == 0 { startSigning(NTLMCrypto.hmacMD5(key: key, data: proof) + nt) }
            return
        }
        // NTLMSSP, as Vendor/SMBClient signs in over SMB 2.
        let negotiate = NTLM.NegotiateMessage().encoded()
        let first = try await call(Command.sessionSetup, words: setupWords(words, blob: negotiate, capabilities: capabilities),
                                   bytes: setupBytes(negotiate), allowing: [Status.moreProcessing])
        uid = first.uid
        let blob = Data(first.bytes.prefix(Int(u16(first.words, 6))))
        guard let start = blob.range(of: Data("NTLMSSP\0".utf8))?.lowerBound else { throw SMB1Status.malformed }
        let challenge = NTLM.ChallengeMessage(data: Data(blob[start...]))
        var serverChallenge = SMB1Writer()
        serverChallenge.u64(challenge.serverChallenge)
        let key = Self.ntowfv2(user: user, password: password, domain: domain ?? "")
        let response = Self.ntlmv2Blob(targetInfo: challenge.targetInfo)
        let proof = NTLMCrypto.hmacMD5(key: key, data: serverChallenge.data + response)
        let baseKey = NTLMCrypto.hmacMD5(key: key, data: proof)
        let exchange = challenge.negotiateFlags.contains(.negotiateKeyExchange)
        let exported = exchange ? NTLMCrypto.randomBytes(count: 16) : baseKey
        let authenticate = NTLM.AuthenticateMessage(ntChallengeResponse: proof + response, domainName: domain, userName: user.isEmpty ? nil : user,
                                                    encryptedRandomSessionKey: exchange ? NTLMCrypto.rc4(key: baseKey, data: exported) : nil).encoded()
        let second = try await call(Command.sessionSetup, words: setupWords(words, blob: authenticate, capabilities: capabilities), bytes: setupBytes(authenticate))
        uid = second.uid
        if signing, !user.isEmpty, u16(second.words, 4) & 1 == 0 { startSigning(exported) }
    }

    private func setupWords(_ words: SMB1Writer, blob: Data, capabilities: UInt32) -> Data {
        var words = words
        words.u16(UInt16(blob.count)); words.u32(0); words.u32(capabilities)
        return words.data
    }

    /// The security blob, then empty native OS and LAN manager names, aligned for Unicode.
    private func setupBytes(_ blob: Data) -> Data {
        var bytes = blob
        if (32 + 1 + 24 + 2 + bytes.count) % 2 == 1 { bytes.append(0) }
        return bytes + utf16z("") + utf16z("")
    }

    /// Signing from the next request on; the session setup's answer took sequence number 1.
    private func startSigning(_ key: Data) {
        signingKey = key
        sequence = 2
        readSize = min(readSize, 61440)
    }

    private func treeConnect(_ share: String) async throws {
        var words = SMB1Writer()
        words.u8(0xFF); words.u8(0); words.u16(0); words.u16(0); words.u16(1)
        // An empty password (the session's account is what counts), then the path, aligned at byte 44.
        let bytes = Data([0]) + utf16z(#"\\"# + host + #"\"# + share) + Data("?????".utf8) + [0]
        tid = try await call(Command.treeConnect, words: words.data, bytes: bytes).tid
    }

    static func ntowfv2(user: String, password: String, domain: String) -> Data {
        NTLMCrypto.hmacMD5(key: NTLMCrypto.md4(utf16(password)), data: utf16(user.uppercased() + domain))
    }

    /// NTLMv2's client blob: the time, a client challenge and the server's target information.
    static func ntlmv2Blob(targetInfo: Data) -> Data {
        var blob = SMB1Writer()
        blob.u8(1); blob.u8(1); blob.u16(0); blob.u32(0)
        blob.u64(UInt64((Date().timeIntervalSince1970 + 11_644_473_600) * 10_000_000))
        blob.append(NTLMCrypto.randomBytes(count: 8)); blob.u32(0); blob.append(targetInfo); blob.u32(0)
        return blob.data
    }

    // MARK: Shares, folders and files

    func shares() async throws -> [(name: String, type: UInt32)] {
        let fid = try await open(#"\srvsvc"#, access: 0x0012_019F, shareAccess: 0x3, options: 0).fid
        let ack = try await transactPipe(fid, Self.rpcBind())
        guard ack.count > 2, ack[ack.startIndex + 2] == 12 else { throw SMB1Status(code: 0xC000_0022) }
        let stub = try await rpcStub(transactPipe(fid, Self.rpcRequest(Self.shareEnumStub(host: host))), fid: fid)
        try? await close(fid)
        return try Self.shareList(stub)
    }

    func list(_ path: String) async throws -> [SMBEntry] {
        let folder = path.isEmpty ? "" : path.replacingOccurrences(of: "/", with: #"\"#) + #"\"#
        var parameters = SMB1Writer()
        // Hidden, system and folder entries too; up to 512 at a time; closed at the end; SMB_FIND_FILE_BOTH_DIRECTORY_INFO.
        parameters.u16(0x16); parameters.u16(512); parameters.u16(0x2); parameters.u16(0x104); parameters.u32(0)
        var reply: (parameters: Data, data: Data)
        do {
            reply = try await trans2(0x1, parameters: parameters.data + utf16z(#"\"# + folder + "*"))
        } catch let status as SMB1Status where status.code == Status.noSuchFile {
            return []
        }
        let search = u16(reply.parameters, 0)
        var entries = Self.entries(reply.data, count: Int(u16(reply.parameters, 2)))
        var end = u16(reply.parameters, 4) != 0 || entries.isEmpty
        var rounds = 0
        while !end, let last = entries.last, rounds < 1000 {
            rounds += 1
            var next = SMB1Writer()
            // Continue from the last entry; closed at the end.
            next.u16(search); next.u16(512); next.u16(0x104); next.u32(0); next.u16(0xA)
            reply = try await trans2(0x2, parameters: next.data + utf16z(last.name))
            let more = Self.entries(reply.data, count: Int(u16(reply.parameters, 0)))
            entries += more
            end = u16(reply.parameters, 2) != 0 || more.isEmpty
        }
        return entries
    }

    func size(_ path: String) async throws -> UInt64 { try await file(path).size }

    func read(_ path: String, offset: UInt64, length: UInt32) async throws -> Data {
        let fid = try await file(path).fid
        var data = Data()
        while data.count < Int(length) {
            let count = min(Int(length) - data.count, readSize)
            let piece: Data
            do {
                piece = try await readAndX(fid, offset: offset + UInt64(data.count), count: count)
            } catch let status as SMB1Status where status.code == Status.endOfFile {
                break
            } catch is SMB1Status where count > 61440 {
                // A server that refuses large reads after all: 60 KB at a time.
                readSize = 61440
                continue
            }
            if piece.isEmpty { break }
            data += piece
        }
        return data
    }

    private func file(_ path: String) async throws -> (fid: UInt16, size: UInt64) {
        if let index = files.firstIndex(where: { $0.path == path }) {
            let file = files.remove(at: index)
            files.append(file)
            return (file.fid, file.size)
        }
        // Read access, shared with other readers and writers; not a folder.
        let file = try await open(#"\"# + path.replacingOccurrences(of: "/", with: #"\"#), access: 0x0012_0089, shareAccess: 0x7, options: 0x40)
        if files.count >= 4 { try? await close(files.removeFirst().fid) }
        files.append((path, file.fid, file.size))
        return file
    }

    /// NT_CREATE_ANDX: the open file's number and its size.
    private func open(_ path: String, access: UInt32, shareAccess: UInt32, options: UInt32) async throws -> (fid: UInt16, size: UInt64) {
        let name = utf16(path)
        var words = SMB1Writer()
        words.u8(0xFF); words.u8(0); words.u16(0); words.u8(0)
        words.u16(UInt16(clamping: name.count)); words.u32(0); words.u32(0); words.u32(access); words.u64(0); words.u32(0)
        // FILE_OPEN, impersonation level 2, no security flags.
        words.u32(shareAccess); words.u32(1); words.u32(options); words.u32(2); words.u8(0)
        // The name starts at byte 84: one byte of padding after the byte count.
        let reply = try await call(Command.ntCreate, words: words.data, bytes: Data([0]) + name + [0, 0])
        return (u16(reply.words, 5), u64(reply.words, 55))
    }

    private func close(_ fid: UInt16) async throws {
        var words = SMB1Writer()
        words.u16(fid); words.u32(0xFFFF_FFFF)
        _ = try await call(Command.close, words: words.data, bytes: Data())
    }

    private func readAndX(_ fid: UInt16, offset: UInt64, count: Int) async throws -> Data {
        var words = SMB1Writer()
        words.u8(0xFF); words.u8(0); words.u16(0); words.u16(fid); words.u32(UInt32(truncatingIfNeeded: offset))
        words.u16(UInt16(truncatingIfNeeded: count)); words.u16(UInt16(truncatingIfNeeded: count))
        words.u32(UInt32(count >> 16)); words.u16(0); words.u32(UInt32(truncatingIfNeeded: offset >> 32))
        let reply = try await call(Command.readAndX, words: words.data, bytes: Data(), allowing: [Status.bufferOverflow])
        let start = Int(u16(reply.words, 12)), length = Int(u16(reply.words, 10)) | Int(u16(reply.words, 14)) << 16
        guard start > 0, start < reply.raw.count else { return Data() }
        return Data(reply.raw[(reply.raw.startIndex + start)..<(reply.raw.startIndex + min(reply.raw.count, start + length))])
    }

    // MARK: Transactions

    private func trans2(_ subcommand: UInt16, parameters: Data) async throws -> (parameters: Data, data: Data) {
        // Bytes start at 65: a pad and an empty Unicode name, then the parameters at 68.
        var words = SMB1Writer()
        words.u16(UInt16(parameters.count)); words.u16(0); words.u16(64); words.u16(61440)
        words.u8(0); words.u8(0); words.u16(0); words.u32(0); words.u16(0)
        words.u16(UInt16(parameters.count)); words.u16(68); words.u16(0); words.u16(UInt16(68 + parameters.count))
        words.u8(1); words.u8(0); words.u16(subcommand)
        let mid = try await send(Command.trans2, words: words.data, bytes: Data(count: 3) + parameters)
        return try await transactionReply(mid)
    }

    /// TRANSACT_NMPIPE: writes a request to the pipe and reads the start of its answer.
    private func transactPipe(_ fid: UInt16, _ request: Data) async throws -> Data {
        // Bytes start at 67: a pad, the name \PIPE\, two more pads, then the data at 84.
        var words = SMB1Writer()
        words.u16(0); words.u16(UInt16(request.count)); words.u16(0); words.u16(61440)
        words.u8(0); words.u8(0); words.u16(0); words.u32(0); words.u16(0)
        words.u16(0); words.u16(84); words.u16(UInt16(request.count)); words.u16(84)
        words.u8(2); words.u8(0); words.u16(0x26); words.u16(fid)
        let mid = try await send(Command.transaction, words: words.data, bytes: Data(count: 1) + utf16z(#"\PIPE\"#) + Data(count: 2) + request)
        return try await transactionReply(mid).data
    }

    /// A transaction's parameters and data, gathered from as many answers as the server split them into.
    private func transactionReply(_ mid: UInt16) async throws -> (parameters: Data, data: Data) {
        var parameters = Data(), data = Data()
        var received = (parameters: 0, data: 0)
        while true {
            let reply = try await reply(mid, allowing: [Status.bufferOverflow])
            let words = reply.words
            guard words.count >= 20 else { break }
            let count = (parameters: Int(u16(words, 6)), data: Int(u16(words, 12)))
            place(&parameters, from: reply.raw, at: Int(u16(words, 8)), count: count.parameters, displacement: Int(u16(words, 10)))
            place(&data, from: reply.raw, at: Int(u16(words, 14)), count: count.data, displacement: Int(u16(words, 16)))
            received = (received.parameters + count.parameters, received.data + count.data)
            if count == (0, 0) || (received.parameters >= Int(u16(words, 0)) && received.data >= Int(u16(words, 2))) { break }
        }
        return (parameters, data)
    }

    private func place(_ buffer: inout Data, from raw: Data, at offset: Int, count: Int, displacement: Int) {
        guard count > 0, offset >= 0, offset + count <= raw.count else { return }
        if buffer.count < displacement + count { buffer += Data(count: displacement + count - buffer.count) }
        let start = raw.startIndex + offset
        buffer.replaceSubrange(displacement..<(displacement + count), with: raw[start..<(start + count)])
    }

    // MARK: srvsvc

    /// A response's stub, from its fragments: what the transaction returned, then reads from the pipe for the rest.
    private func rpcStub(_ first: Data, fid: UInt16) async throws -> Data {
        var buffer = first, stub = Data(), offset = 0
        for _ in 0..<256 {
            while buffer.count < offset + 24 || buffer.count < offset + Int(u16(buffer, offset + 8)) {
                let more = try await readAndX(fid, offset: 0, count: 61440)
                guard !more.isEmpty else { throw SMB1Status.malformed }
                buffer += more
            }
            let length = Int(u16(buffer, offset + 8))
            guard buffer[buffer.startIndex + offset + 2] == 2, length >= 24 else { throw SMB1Status(code: 0xC000_0022) }
            stub += buffer[(buffer.startIndex + offset + 24)..<(buffer.startIndex + offset + length)]
            if buffer[buffer.startIndex + offset + 3] & 0x02 != 0 { return stub }
            offset += length
        }
        throw SMB1Status.malformed
    }

    static func rpcBind() -> Data {
        var bind = SMB1Writer()
        // Version 5.0, bind, first and last fragment, little-endian, 72 bytes, call 1; 4280-byte fragments.
        bind.u8(5); bind.u8(0); bind.u8(11); bind.u8(3); bind.u32(0x10); bind.u16(72); bind.u16(0); bind.u32(1)
        bind.u16(4280); bind.u16(4280); bind.u32(0)
        // One context: srvsvc 3.0 over NDR 2.0.
        bind.u8(1); bind.u8(0); bind.u16(0); bind.u16(0); bind.u8(1); bind.u8(0)
        bind.append(Data([0xC8, 0x4F, 0x32, 0x4B, 0x70, 0x16, 0xD3, 0x01, 0x12, 0x78, 0x5A, 0x47, 0xBF, 0x6E, 0xE1, 0x88])); bind.u16(3); bind.u16(0)
        bind.append(Data([0x04, 0x5D, 0x88, 0x8A, 0xEB, 0x1C, 0xC9, 0x11, 0x9F, 0xE8, 0x08, 0x00, 0x2B, 0x10, 0x48, 0x60])); bind.u32(2)
        return bind.data
    }

    /// NetrShareEnum (opnum 15) as a request, call 2.
    static func rpcRequest(_ stub: Data) -> Data {
        var request = SMB1Writer()
        request.u8(5); request.u8(0); request.u8(0); request.u8(3); request.u32(0x10)
        request.u16(UInt16(24 + stub.count)); request.u16(0); request.u32(2)
        request.u32(UInt32(stub.count)); request.u16(0); request.u16(15)
        request.append(stub)
        return request.data
    }

    /// NetrShareEnum's arguments: the server's name, level 1 with an empty container, no length limit, resume at 0.
    static func shareEnumStub(host: String) -> Data {
        let name = utf16z(#"\\"# + host), count = UInt32(name.count / 2)
        var stub = SMB1Writer()
        stub.u32(0x2_0000); stub.u32(count); stub.u32(0); stub.u32(count); stub.append(name); stub.align(4)
        stub.u32(1); stub.u32(1); stub.u32(0x2_0004); stub.u32(0); stub.u32(0)
        stub.u32(0xFFFF_FFFF)
        stub.u32(0x2_0008); stub.u32(0)
        return stub.data
    }

    /// The names and types in NetrShareEnum's answer (SHARE_INFO_1).
    static func shareList(_ stub: Data) throws -> [(name: String, type: UInt32)] {
        var reader = NDRReader(data: stub)
        // The answer's own status, last: access denied, say.
        if stub.count >= 4, u32(stub, stub.count - 4) != 0 { throw SMB1Status(code: 0xC000_0022) }
        _ = reader.u32(); _ = reader.u32()
        guard reader.u32() != 0 else { return [] }
        let count = Int(reader.u32())
        guard reader.u32() != 0, count > 0, count < 100_000 else { return [] }
        _ = reader.u32()
        let items = (0..<count).map { _ in (name: reader.u32(), type: reader.u32(), remark: reader.u32()) }
        return items.map { item in
            let name = item.name != 0 ? reader.string() : ""
            if item.remark != 0 { _ = reader.string() }
            return (name, item.type)
        }
    }

    /// SMB_FIND_FILE_BOTH_DIRECTORY_INFO entries.
    static func entries(_ data: Data, count: Int) -> [SMBEntry] {
        var entries: [SMBEntry] = [], offset = 0
        for _ in 0..<max(0, count) {
            let length = Int(u32(data, offset + 60))
            guard offset + 94 + length <= data.count else { break }
            let start = data.startIndex + offset + 94
            let attributes = u32(data, offset + 56), written = u64(data, offset + 24)
            entries.append(SMBEntry(name: string(Data(data[start..<(start + length)]), unicode: true),
                                    isFolder: attributes & 0x10 != 0, isHidden: attributes & 0x2 != 0, isSystem: attributes & 0x4 != 0,
                                    size: u64(data, offset + 40),
                                    modified: written == 0 ? nil : Date(timeIntervalSince1970: Double(written) / 10_000_000 - 11_644_473_600)))
            let next = Int(u32(data, offset))
            // A next record starts after this record's fixed fields and full name, never inside it.
            // Otherwise malformed bytes can be decoded again as a fabricated directory entry.
            guard next >= 94 + length, next <= data.count - offset else { break }
            offset += next
        }
        return entries
    }

    // MARK: Messages

    private enum Command {
        static let close: UInt8 = 0x04, transaction: UInt8 = 0x25, readAndX: UInt8 = 0x2E, trans2: UInt8 = 0x32
        static let negotiate: UInt8 = 0x72, sessionSetup: UInt8 = 0x73, treeConnect: UInt8 = 0x75, ntCreate: UInt8 = 0xA2
    }

    private enum Status {
        static let bufferOverflow: UInt32 = 0x8000_0005, noSuchFile: UInt32 = 0xC000_000F, endOfFile: UInt32 = 0xC000_0011
        static let moreProcessing: UInt32 = 0xC000_0016
    }

    private struct Reply {
        let raw: Data
        let words: Data
        let bytes: Data
        var tid: UInt16 { u16(raw, 24) }
        var uid: UInt16 { u16(raw, 28) }
    }

    private func call(_ command: UInt8, words: Data, bytes: Data, allowing allowed: Set<UInt32> = []) async throws -> Reply {
        try await reply(send(command, words: words, bytes: bytes), allowing: allowed)
    }

    private func send(_ command: UInt8, words: Data, bytes: Data) async throws -> UInt16 {
        mid = mid >= 0xFFF0 ? 1 : mid + 1
        var message = SMB1Writer()
        message.append(Data([0xFF, 0x53, 0x4D, 0x42])); message.u8(command); message.u32(0); message.u8(0x18); message.u16(flags2)
        message.u16(0); message.u64(0); message.u16(0); message.u16(tid); message.u16(0xFEFF); message.u16(uid); message.u16(mid)
        message.u8(UInt8(words.count / 2)); message.append(words); message.u16(UInt16(clamping: bytes.count)); message.append(bytes)
        var data = message.data
        if let signingKey {
            // MD5 of the key and the message with the sequence number where the signature goes; its first 8 bytes.
            var number = SMB1Writer()
            number.u32(sequence); number.u32(0)
            data.replaceSubrange(14..<22, with: number.data)
            data.replaceSubrange(14..<22, with: Data(Insecure.MD5.hash(data: signingKey + data)).prefix(8))
            sequence &+= 2
        }
        let length = data.count
        try await write(Data([0, UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)]) + data)
        return mid
    }

    private func reply(_ mid: UInt16, allowing allowed: Set<UInt32> = []) async throws -> Reply {
        while true {
            let raw = try await frame()
            guard raw.count >= 35, raw.prefix(4) == Data([0xFF, 0x53, 0x4D, 0x42]) else { throw SMB1Status.malformed }
            // Anything else (an oplock break) isn't the answer.
            guard u16(raw, 30) == mid else { continue }
            let status = u16(raw, 10) & 0x4000 != 0 ? u32(raw, 5) : Self.ntStatus(errorClass: raw[raw.startIndex + 5], code: u16(raw, 7))
            if status >= 0xC000_0000, !allowed.contains(status) { throw SMB1Status(code: status) }
            let end = 33 + Int(raw[raw.startIndex + 32]) * 2
            guard raw.count >= end + 2 else { throw SMB1Status.malformed }
            let count = Int(u16(raw, end))
            return Reply(raw: raw, words: Data(raw[(raw.startIndex + 33)..<(raw.startIndex + end)]),
                         bytes: Data(raw[(raw.startIndex + end + 2)..<(raw.startIndex + min(raw.count, end + 2 + count))]))
        }
    }

    /// Old servers answer with DOS error classes; the ones that matter here as NT statuses.
    static func ntStatus(errorClass: UInt8, code: UInt16) -> UInt32 {
        switch (errorClass, code) {
        case (0, _): 0
        case (1, 2): 0xC000_0034
        case (1, 3): 0xC000_003A
        case (1, 5), (2, 4): 0xC000_0022
        case (1, 18): 0x8000_0006
        case (2, 2): 0xC000_006D
        case (2, 6): 0xC000_00CC
        default: 0xC000_0001
        }
    }

    // MARK: Socket

    private func connect() async throws {
        let ready = OneShot<Bool>()
        _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            ready.set(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: ready.resume(.success(true))
                case .waiting(let error), .failed(let error): ready.resume(.failure(error))
                case .cancelled: ready.resume(.failure(ConnectionError.cancelled))
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    private func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    /// The next SMB message; keep-alives are skipped.
    private func frame() async throws -> Data {
        while true {
            let header = [UInt8](try await receive(4))
            let length = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            let body = length > 0 ? try await receive(length) : Data()
            if header[0] == 0 { return body }
        }
    }

    private func receive(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count { continuation.resume(returning: Data(data)) }
                else { continuation.resume(throwing: error ?? ConnectionError.disconnected) }
            }
        }
    }
}

struct SMB1Writer {
    var data = Data()
    mutating func u8(_ value: UInt8) { data.append(value) }
    mutating func u16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    mutating func u64(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    mutating func append(_ bytes: Data) { data += bytes }
    mutating func align(_ size: Int) { while data.count % size != 0 { data.append(0) } }
}

/// NDR as srvsvc answers: little-endian, conformant varying strings aligned to 4 bytes.
private struct NDRReader {
    let data: Data
    var offset = 0

    mutating func u32() -> UInt32 {
        defer { offset += 4 }
        return SMBClientBytes.u32(data, offset)
    }

    mutating func string() -> String {
        offset = (offset + 3) & ~3
        _ = u32(); _ = u32()
        let length = Int(u32()) * 2
        guard length >= 0, offset + length <= data.count else { offset = data.count; return "" }
        defer { offset += length }
        return SMBClientBytes.string(Data(data[(data.startIndex + offset)..<(data.startIndex + offset + length)]), unicode: true)
    }
}

/// Little-endian reads that give 0 past the end, so a short or odd answer can't crash.
enum SMBClientBytes {
    static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        let i = data.startIndex + offset
        return UInt16(data[i]) | UInt16(data[i + 1]) << 8
    }

    static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(u16(data, offset)) | UInt32(u16(data, offset + 2)) << 16
    }

    static func u64(_ data: Data, _ offset: Int) -> UInt64 {
        guard offset >= 0, offset + 8 <= data.count else { return 0 }
        return UInt64(u32(data, offset)) | UInt64(u32(data, offset + 4)) << 32
    }

    /// UTF-16LE (or ASCII) up to its first NUL.
    static func string(_ data: Data, unicode: Bool) -> String {
        let bytes = [UInt8](data)
        guard unicode else { return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self) }
        let units = stride(from: 0, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }
}

private func u16(_ data: Data, _ offset: Int) -> UInt16 { SMBClientBytes.u16(data, offset) }
private func u32(_ data: Data, _ offset: Int) -> UInt32 { SMBClientBytes.u32(data, offset) }
private func u64(_ data: Data, _ offset: Int) -> UInt64 { SMBClientBytes.u64(data, offset) }
private func string(_ data: Data, unicode: Bool) -> String { SMBClientBytes.string(data, unicode: unicode) }
private func utf16(_ text: String) -> Data { Data(text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }) }
private func utf16z(_ text: String) -> Data { utf16(text) + [0, 0] }

/// What NTLM needs: Vendor/SMBClient has these too, but not as public API.
enum NTLMCrypto {
    static func randomBytes(count: Int) -> Data { Data((0..<count).map { _ in UInt8.random(in: 0...255) }) }

    static func hmacMD5(key: Data, data: Data) -> Data {
        Data(HMAC<Insecure.MD5>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    static func rc4(key: Data, data: Data) -> Data {
        let key = [UInt8](key)
        var state = [UInt8](0...255), j = 0
        for i in 0..<256 {
            j = (j + Int(state[i]) + Int(key[i % key.count])) & 0xFF
            state.swapAt(i, j)
        }
        var i = 0
        j = 0
        return Data(data.map { byte in
            i = (i + 1) & 0xFF
            j = (j + Int(state[i])) & 0xFF
            state.swapAt(i, j)
            return byte ^ state[(Int(state[i]) + Int(state[j])) & 0xFF]
        })
    }

    /// MD4 (RFC 1320), which NTLM's password hash is.
    static func md4(_ data: Data) -> Data {
        var message = [UInt8](data)
        let bits = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        withUnsafeBytes(of: bits.littleEndian) { message.append(contentsOf: $0) }
        var a: UInt32 = 0x6745_2301, b: UInt32 = 0xEFCD_AB89, c: UInt32 = 0x98BA_DCFE, d: UInt32 = 0x1032_5476
        func rotate(_ x: UInt32, _ n: UInt32) -> UInt32 { x << n | x >> (32 - n) }
        for chunk in stride(from: 0, to: message.count, by: 64) {
            let x = (0..<16).map { k in (0..<4).reduce(UInt32(0)) { $0 | UInt32(message[chunk + k * 4 + $1]) << (8 * UInt32($1)) } }
            let (aa, bb, cc, dd) = (a, b, c, d)
            for k in 0..<16 {
                let f = (b & c) | (~b & d)
                let t = rotate(a &+ f &+ x[k], [3, 7, 11, 19][k % 4])
                (a, b, c, d) = (d, t, b, c)
            }
            for k in 0..<16 {
                let g = (b & c) | (b & d) | (c & d)
                let t = rotate(a &+ g &+ x[(k % 4) * 4 + k / 4] &+ 0x5A82_7999, [3, 5, 9, 13][k % 4])
                (a, b, c, d) = (d, t, b, c)
            }
            for k in 0..<16 {
                let h = b ^ c ^ d
                let t = rotate(a &+ h &+ x[[0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15][k]] &+ 0x6ED9_EBA1, [3, 9, 11, 15][k % 4])
                (a, b, c, d) = (d, t, b, c)
            }
            a = a &+ aa; b = b &+ bb; c = c &+ cc; d = d &+ dd
        }
        var digest = SMB1Writer()
        digest.u32(a); digest.u32(b); digest.u32(c); digest.u32(d)
        return digest.data
    }
}
