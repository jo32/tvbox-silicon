import Foundation
import Network
import Security

/// One connection to Cloudflare's edge for `AgentTunnel`. The app dials, then the roles turn round: the edge speaks HTTP/2
/// as the client. Its first request is the control stream, on which the app registers the tunnel over Cap'n Proto RPC;
/// every other one is a request from an agent.
actor AgentTunnelLink {
    struct Refusal: Error { let why: String; let mayRetry: Bool; var after: Double? = nil }
    private struct Broken: LocalizedError { let why: String; var errorDescription: String? { why } }

    private static let bodyLimit = 1 << 20, frameLimit = 16_384
    private static let edges = ["region1.v2.argotunnel.com", "region2.v2.argotunnel.com"]

    private struct Stream {
        var headers: [String: String] = [:]
        var body = [UInt8]()
        var isControl = false
        var isTooLarge = false
        /// What the edge still takes on this stream, and what waits for that.
        var room: Int
        var waiting = [UInt8]()
        var ends = false
    }

    private let pass: AgentTunnel.Pass
    private let answer: @Sendable (AgentHTTPRequest) async -> AgentHTTPReply
    private nonisolated let connection: NWConnection
    private var streams: [UInt32: Stream] = [:]
    private var room = 65_535, firstRoom = 65_535
    private var hpack = HPACKDecoder()
    private var opening: (id: UInt32, block: [UInt8], ends: Bool)?
    private var isUp = false, heard = true
    /// When a part of an answer was last sent.
    private var sentAt: ContinuousClock.Instant?

    init(pass: AgentTunnel.Pass, answer: @escaping @Sendable (AgentHTTPRequest) async -> AgentHTTPReply) {
        self.pass = pass; self.answer = answer
        let tls = NWProtocolTLS.Options(), options = tls.securityProtocolOptions
        sec_protocol_options_set_tls_server_name(options, AgentTunnelTrust.name)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_verify_block(options, { _, trust, done in
            done(AgentTunnelTrust.accepts(sec_trust_copy_ref(trust).takeRetainedValue()))
        }, .global(qos: .userInitiated))
        connection = NWConnection(host: NWEndpoint.Host(Self.edges.randomElement()!), port: 7844, using: NWParameters(tls: tls))
    }

    nonisolated func close() { connection.cancel() }

    /// Yields once the tunnel is registered; ends or throws with the connection.
    nonisolated func run() -> AsyncThrowingStream<Void, Error> {
        AsyncThrowingStream { news in
            let work = Task {
                do { try await self.talk { news.yield() }; news.finish() } catch { news.finish(throwing: error) }
            }
            news.onTermination = { _ in work.cancel(); self.close() }
        }
    }

    private func talk(up: @Sendable () -> Void) async throws {
        connection.start(queue: .global(qos: .userInitiated))
        defer { connection.cancel() }
        let clock = Task {
            try await Task.sleep(for: .seconds(20))
            if !isUp { return connection.cancel() }
            while true {
                heard = false
                send(6, 0, 0, [UInt8](repeating: 7, count: 8))
                try await Task.sleep(for: .seconds(10))
                // On a slow connection the ping waits behind a long answer (#10851).
                for _ in 0..<8 where !heard && sentAt.map({ .now - $0 < .seconds(90) }) == true {
                    try await Task.sleep(for: .seconds(10))
                }
                if !heard { return connection.cancel() }
                try await Task.sleep(for: .seconds(15))
            }
        }
        defer { clock.cancel() }
        // At most 100 requests at once; the rest as HTTP/2 has it.
        send(4, 0, 0, [0, 3, 0, 0, 0, 100])
        var bytes = [UInt8](), at = 0, greeted = false
        while true {
            while true {
                if !greeted {
                    guard bytes.count >= 24 else { break }
                    guard Array(bytes[0..<24]) == Array("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8) else { throw Broken(why: "Cloudflare doesn't speak HTTP/2 here") }
                    greeted = true; at = 24
                }
                guard bytes.count - at >= 9 else { break }
                let size = Int(bytes[at]) << 16 | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2])
                guard size <= Self.frameLimit else { throw Broken(why: "A frame is too large") }
                guard bytes.count - at >= 9 + size else { break }
                let id = Self.number(bytes[(at + 5)..<(at + 9)]) & 0x7FFF_FFFF
                try take(bytes[at + 3], flags: bytes[at + 4], id, Array(bytes[(at + 9)..<(at + 9 + size)]), up)
                at += 9 + size
            }
            bytes.removeFirst(at); at = 0
            guard let more = try await receive() else { throw Broken(why: "Cloudflare closed the connection") }
            heard = true
            bytes += more
        }
    }

    private static func number(_ bytes: ArraySlice<UInt8>) -> UInt32 { bytes.reduce(0) { $0 << 8 | UInt32($1) } }
    private static func bytes(_ number: UInt32) -> [UInt8] { withUnsafeBytes(of: number.bigEndian, Array.init) }

    private func receive() async throws -> Data? {
        try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { data, _, isLast, error in
                if let data, !data.isEmpty { done.resume(returning: data) }
                else if let error { done.resume(throwing: error) }
                else { done.resume(returning: isLast ? nil : Data()) }
            }
        }
    }

    // MARK: HTTP/2

    private func send(_ type: UInt8, _ flags: UInt8, _ id: UInt32, _ payload: some Collection<UInt8>) {
        let size = payload.count
        connection.send(content: Data([UInt8(size >> 16), UInt8(size >> 8 & 255), UInt8(size & 255), type, flags] + Self.bytes(id) + payload), completion: .idempotent)
    }

    private func take(_ type: UInt8, flags: UInt8, _ id: UInt32, _ payload: [UInt8], _ up: @Sendable () -> Void) throws {
        if opening != nil, type != 9 { throw Broken(why: "Headers were cut short") }
        switch type {
        case 0: // DATA
            if !payload.isEmpty {
                // Taken at once, so there is always room for more.
                send(8, 0, 0, Self.bytes(UInt32(payload.count)))
                if flags & 1 == 0 { send(8, 0, id, Self.bytes(UInt32(payload.count))) }
            }
            guard streams[id] != nil else { return }
            let body = try Self.unpadded(payload, flags)
            if streams[id]!.body.count + body.count > Self.bodyLimit { streams[id]!.isTooLarge = true; streams[id]!.body = [] }
            if !streams[id]!.isTooLarge { streams[id]!.body += body }
            if streams[id]!.isControl { try hear(id, up) }
            if flags & 1 != 0 { asked(id) }
        case 1: // HEADERS
            guard id % 2 == 1 else { throw Broken(why: "A stream has a wrong number") }
            var block = try Self.unpadded(payload, flags)
            if flags & 0x20 != 0 { guard block.count >= 5 else { throw Broken(why: "Headers were cut short") }; block = block.dropFirst(5) }
            opening = (id, Array(block), flags & 1 != 0)
            if flags & 4 != 0 { try opened() }
        case 9: // CONTINUATION
            guard opening?.id == id, opening!.block.count < 128 << 10 else { throw Broken(why: "Headers don't fit together") }
            opening!.block += payload
            if flags & 4 != 0 { try opened() }
        case 3: // RST_STREAM
            streams[id] = nil
        case 4: // SETTINGS
            guard flags & 1 == 0 else { return }
            for start in stride(from: 0, to: payload.count - 5, by: 6) where payload[start] == 0 && payload[start + 1] == 4 {
                let new = Int(Self.number(payload[(start + 2)..<(start + 6)]))
                for key in streams.keys { streams[key]!.room += new - firstRoom }
                firstRoom = new
            }
            send(4, 1, 0, [])
            for key in streams.keys { flush(key) }
        case 6: // PING
            if flags & 1 == 0 { send(6, 1, 0, payload) }
        case 7: // GOAWAY
            throw Broken(why: "Cloudflare ended the connection")
        case 8: // WINDOW_UPDATE
            guard payload.count == 4 else { return }
            let more = Int(Self.number(payload[...]) & 0x7FFF_FFFF)
            if id == 0 { room += more; for key in streams.keys { flush(key) } }
            else if streams[id] != nil { streams[id]!.room += more; flush(id) }
        default: break
        }
    }

    private static func unpadded(_ payload: [UInt8], _ flags: UInt8) throws -> ArraySlice<UInt8> {
        guard flags & 8 != 0 else { return payload[...] }
        guard let pad = payload.first, Int(pad) < payload.count else { throw Broken(why: "A frame is padded wrongly") }
        return payload[1..<(payload.count - Int(pad))]
    }

    private func opened() throws {
        guard let (id, block, ends) = opening else { return }
        opening = nil
        guard let list = hpack.decode(block) else { throw Broken(why: "Headers can't be read") }
        if streams[id] == nil {
            var stream = Stream(room: firstRoom)
            for (name, value) in list { stream.headers[name] = stream.headers[name].map { $0 + ", " + value } ?? value }
            stream.isControl = stream.headers["cf-cloudflared-proxy-connection-upgrade"] == "control-stream"
            streams[id] = stream
            if stream.isControl { return register(id) }
        }
        if ends { asked(id) }
    }

    private func flush(_ id: UInt32) {
        while let stream = streams[id], !stream.waiting.isEmpty || stream.ends {
            let count = min(stream.waiting.count, room, stream.room, Self.frameLimit)
            guard count > 0 || stream.waiting.isEmpty else { return }
            let isLast = stream.ends && count == stream.waiting.count
            send(0, isLast ? 1 : 0, id, stream.waiting.prefix(count))
            sentAt = .now
            room -= count
            streams[id]!.room -= count
            streams[id]!.waiting.removeFirst(count)
            if isLast { streams[id] = nil }
        }
    }

    /// A whole request is here.
    private func asked(_ id: UInt32) {
        guard let stream = streams[id], !stream.isControl else { return }
        streams[id]!.body = []
        // WebSockets and TCP are for other uses of a tunnel.
        guard stream.headers["cf-cloudflared-proxy-connection-upgrade"] == nil, stream.headers["cf-cloudflared-proxy-src"] == nil else { return reply(id, AgentHTTPReply(status: 502)) }
        guard !stream.isTooLarge else { return reply(id, AgentHTTPReply(status: 413)) }
        let path = stream.headers[":path"]?.split(separator: "?").first.map(String.init) ?? "/"
        let request = AgentHTTPRequest(method: stream.headers[":method"] ?? "GET", path: path, headers: stream.headers.filter { !$0.key.hasPrefix(":") }, body: Data(stream.body))
        // Not awaited: a call can wait two minutes for the viewer, and app_state is asked meanwhile.
        Task { let reply = await answer(request); self.reply(id, reply) }
    }

    private func reply(_ id: UInt32, _ reply: AgentHTTPReply) {
        guard streams[id] != nil else { return }
        // The edge takes a tunnel's own headers packed into one.
        func pack(_ text: String) -> String { Data(text.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "") }
        let headers = reply.headers.merging(["Cache-Control": "no-store"]) { own, _ in own }
        send(1, 4, id, HPACKDecoder.encode([(":status", String(reply.status)), ("content-length", String(reply.body.count)),
                                            ("cf-cloudflared-response-headers", headers.map { pack($0.key) + ":" + pack($0.value) }.joined(separator: ";")),
                                            ("cf-cloudflared-response-meta", #"{"src":"origin"}"#)]))
        streams[id]!.waiting = Array(reply.body)
        streams[id]!.ends = true
        flush(id)
    }

    // MARK: Registering

    /// RegistrationServer in cloudflared's tunnelrpc.capnp.
    private static let registration: UInt64 = 0xf716_95ec_7fe8_5497

    private func register(_ id: UInt32) {
        send(1, 4, id, HPACKDecoder.encode([(":status", "200")]))
        let tunnel = UUID(uuidString: pass.id).map { withUnsafeBytes(of: $0.uuid, Array.init) } ?? []
        let me = withUnsafeBytes(of: UUID().uuid, Array.init)
        let client = Capnp.record([], [.bytes(me), .texts([]), .text("yingxia"), .text("apple_arm64")])
        let values = Capnp.record([0], [.record([], [.text(pass.account_tag), .bytes(Array(pass.secret))]), .bytes(tunnel), .record([0], [client, .null])])
        // Question 0: the edge's own interface. Question 1: registerConnection on what 0 will answer.
        say(id, 8, .record([0], [.null]))
        say(id, 2, .record([1, Self.registration, 0], [.record([1 << 32], [.record([0], [.null])]), .record([], [values, .null]), .null]))
    }

    private func say(_ id: UInt32, _ kind: UInt64, _ body: Capnp) {
        streams[id]?.waiting += Capnp.record([kind], [body]).message
        flush(id)
    }

    /// What the edge says on the control stream.
    private func hear(_ id: UInt32, _ up: @Sendable () -> Void) throws {
        while let (message, size) = try CapnpMessage.next(in: streams[id]?.body ?? []) {
            streams[id]!.body.removeFirst(size)
            guard let root = message.record(0, 0) else { continue }
            let kind = root.word(0) & 0xFFFF
            if kind == 1 { throw Refusal(why: root.record(0)?.text(0) ?? "Cloudflare refused the tunnel", mayRetry: true) }
            guard kind == 3, let back = root.record(0) else { continue }
            let question = back.word(0) & 0xFFFF_FFFF, result = back.word(0) >> 48
            if result == 1 { throw Refusal(why: back.record(0)?.text(0) ?? "Cloudflare refused the tunnel", mayRetry: true) }
            guard question == 1 else { continue }
            guard result == 0, let response = back.record(0)?.record(0)?.record(0) else { throw Refusal(why: "Cloudflare's answer can't be read", mayRetry: true) }
            if response.word(0) & 0xFFFF == 0 {
                let error = response.record(0)
                throw Refusal(why: error?.text(0) ?? "Cloudflare refused the tunnel", mayRetry: (error?.word(1) ?? 1) & 1 == 1)
            }
            for asked in [UInt64(1), 0] { say(id, 4, .record([asked], [])) }
            isUp = true
            up()
        }
    }
}

/// The edge's certificate comes from Cloudflare's own authority and is good for 15 years, which Apple's rules for
/// websites don't allow: checked here, for these two roots and this name only.
enum AgentTunnelTrust {
    static let name = "h2.cftunnel.com"

    static func accepts(_ trust: SecTrust) -> Bool {
        let anchors = roots.compactMap { Data(base64Encoded: $0) }.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        guard anchors.count == roots.count,
              SecTrustSetPolicies(trust, SecPolicyCreateBasicX509()) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil),
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { return false }
        return names(in: Array(SecCertificateCopyData(leaf) as Data)).contains { $0 == name || $0 == "*.cftunnel.com" }
    }

    /// The DNS names of a certificate's subjectAltName. Others can get certificates from the same authority for theirs.
    static func names(in der: [UInt8]) -> [String] {
        let mark: [UInt8] = [6, 3, 0x55, 0x1D, 0x11]
        guard var at = der.indices.dropLast(mark.count).first(where: { der[$0] == 6 && Array(der[$0..<($0 + mark.count)]) == mark }) else { return [] }
        at += mark.count
        func open(_ tag: UInt8) -> Int? {
            guard at + 1 < der.count, der[at] == tag else { return nil }
            var size = Int(der[at + 1])
            at += 2
            if size > 0x80 {
                let count = size & 0x7F
                guard count <= 3, at + count <= der.count else { return nil }
                size = der[at..<(at + count)].reduce(0) { $0 << 8 | Int($1) }
                at += count
            }
            return at + size <= der.count ? at + size : nil
        }
        if at < der.count, der[at] == 1 { _ = open(1).map { at = $0 } }
        guard open(4) != nil, let end = open(0x30) else { return [] }
        var found: [String] = []
        while at < end {
            let tag = der[at]
            guard let next = open(tag) else { break }
            if tag == 0x82 { found.append(String(decoding: der[at..<next], as: UTF8.self)) }
            at = next
        }
        return found
    }

    private static let roots = [
        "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"
    ]
}

// MARK: - Header compression

/// HPACK (RFC 7541), as much as a tunnel needs: reads everything, writes plain.
struct HPACKDecoder {
    private var recent: [(String, String)] = []
    private var used = 0, limit = 4096

    mutating func decode(_ block: [UInt8]) -> [(String, String)]? {
        var at = 0, found: [(String, String)] = []
        while at < block.count {
            let first = block[at]
            if first & 0x80 != 0 {
                guard let index = Self.number(block, &at, 7), let entry = entry(index) else { return nil }
                found.append(entry)
            } else if first & 0xE0 == 0x20 {
                guard let new = Self.number(block, &at, 5), new <= 4096 else { return nil }
                limit = new
                trim()
            } else {
                let isKept = first & 0x40 != 0
                guard let index = Self.number(block, &at, isKept ? 6 : 4) else { return nil }
                guard let name = index == 0 ? Self.text(block, &at) : entry(index)?.0, let value = Self.text(block, &at) else { return nil }
                found.append((name, value))
                if isKept { recent.insert((name, value), at: 0); used += name.utf8.count + value.utf8.count + 32; trim() }
            }
        }
        return found
    }

    private mutating func trim() {
        while used > limit, let last = recent.popLast() { used -= last.0.utf8.count + last.1.utf8.count + 32 }
    }

    private func entry(_ index: Int) -> (String, String)? {
        if index >= 1, index <= Self.common.count { return Self.common[index - 1] }
        let place = index - Self.common.count - 1
        return recent.indices.contains(place) ? recent[place] : nil
    }

    private static func number(_ block: [UInt8], _ at: inout Int, _ bits: Int) -> Int? {
        guard at < block.count else { return nil }
        let mask = 1 << bits - 1
        var value = Int(block[at]) & mask, shift = 0
        at += 1
        guard value == mask else { return value }
        while at < block.count, shift <= 21 {
            let byte = Int(block[at])
            at += 1
            value += (byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }

    private static func text(_ block: [UInt8], _ at: inout Int) -> String? {
        guard at < block.count else { return nil }
        let isPacked = block[at] & 0x80 != 0
        guard let size = number(block, &at, 7), size <= block.count - at else { return nil }
        let bytes = block[at..<(at + size)]
        at += size
        return isPacked ? unpack(bytes) : String(decoding: bytes, as: UTF8.self)
    }

    static func unpack(_ bytes: ArraySlice<UInt8>) -> String? {
        var out = [UInt8](), code = 0, length = 0
        for byte in bytes {
            for bit in stride(from: 7, through: 0, by: -1) {
                code = code << 1 | Int(byte >> UInt8(bit)) & 1
                length += 1
                if let letter = letters[length << 32 | code] { out.append(letter); code = 0; length = 0 }
                else if length > 30 { return nil }
            }
        }
        // What is left over is padding: fewer than 8 ones.
        return length < 8 && code == 1 << length - 1 ? String(decoding: out, as: UTF8.self) : nil
    }

    static func encode(_ headers: [(String, String)]) -> [UInt8] {
        func text(_ text: String) -> [UInt8] {
            let bytes = Array(text.utf8)
            guard bytes.count >= 127 else { return [UInt8(bytes.count)] + bytes }
            var rest = bytes.count - 127, size: [UInt8] = [127]
            while rest >= 128 { size.append(UInt8(rest & 0x7F) | 0x80); rest >>= 7 }
            return size + [UInt8(rest)] + bytes
        }
        return headers.flatMap { [0] + text($0.0) + text($0.1) }
    }

    /// The Huffman code is canonical: the lengths of its codes say it all.
    private static let letters: [Int: UInt8] = {
        var table: [Int: UInt8] = [:], code = 0, last = 0
        for letter in lengths.indices.sorted(by: { (lengths[$0], $0) < (lengths[$1], $1) }) {
            code <<= lengths[letter] - last
            last = lengths[letter]
            table[last << 32 | code] = UInt8(letter)
            code += 1
        }
        return table
    }()
    private static let lengths: [Int] = [
        13, 23, 28, 28, 28, 28, 28, 28, 28, 24, 30, 28, 28, 30, 28, 28, 28, 28, 28, 28, 28, 28, 30, 28, 28, 28, 28, 28, 28, 28, 28, 28,
        6, 10, 10, 12, 13, 6, 8, 11, 10, 10, 8, 11, 8, 6, 6, 6, 5, 5, 5, 6, 6, 6, 6, 6, 6, 6, 7, 8, 15, 6, 12, 10,
        13, 6, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 8, 7, 8, 13, 19, 13, 14, 6,
        15, 5, 6, 5, 6, 5, 6, 6, 6, 5, 7, 7, 6, 6, 6, 5, 6, 7, 6, 5, 5, 6, 7, 7, 7, 7, 7, 15, 11, 14, 13, 28,
        20, 22, 20, 20, 22, 22, 22, 23, 22, 23, 23, 23, 23, 23, 24, 23, 24, 24, 22, 23, 24, 23, 23, 23, 23, 21, 22, 23, 22, 23, 23, 24,
        22, 21, 20, 22, 22, 23, 23, 21, 23, 22, 22, 24, 21, 22, 23, 23, 21, 21, 22, 21, 23, 22, 23, 23, 20, 22, 22, 22, 23, 22, 22, 23,
        26, 26, 20, 19, 22, 23, 22, 25, 26, 26, 26, 27, 27, 26, 24, 25, 19, 21, 26, 27, 27, 26, 27, 24, 21, 21, 26, 26, 28, 27, 27, 27,
        20, 24, 20, 21, 22, 21, 21, 23, 22, 22, 25, 25, 24, 24, 26, 23, 26, 27, 26, 26, 27, 27, 27, 27, 27, 28, 27, 27, 27, 27, 27, 26
    ]
    private static let common: [(String, String)] = ":authority=|:method=GET|:method=POST|:path=/|:path=/index.html|:scheme=http|:scheme=https|:status=200|:status=204|:status=206|:status=304|:status=400|:status=404|:status=500|accept-charset=|accept-encoding=gzip, deflate|accept-language=|accept-ranges=|accept=|access-control-allow-origin=|age=|allow=|authorization=|cache-control=|content-disposition=|content-encoding=|content-language=|content-length=|content-location=|content-range=|content-type=|cookie=|date=|etag=|expect=|expires=|from=|host=|if-match=|if-modified-since=|if-none-match=|if-range=|if-unmodified-since=|last-modified=|link=|location=|max-forwards=|proxy-authenticate=|proxy-authorization=|range=|referer=|refresh=|retry-after=|server=|set-cookie=|strict-transport-security=|transfer-encoding=|user-agent=|vary=|via=|www-authenticate="
        .split(separator: "|").map { let parts = $0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false); return (String(parts[0]), String(parts[1])) }
}

// MARK: - Cap'n Proto

/// A value to send, laid out by hand: a struct's data words, then its pointers.
indirect enum Capnp {
    case null, bytes([UInt8]), texts([String]), record([UInt64], [Capnp])
    static func text(_ text: String) -> Capnp { .bytes(Array(text.utf8) + [0]) }

    /// As the root of a message of one segment.
    var message: [UInt8] {
        var words: [UInt64] = [0]
        put(into: &words, at: 0)
        return ([UInt64(words.count) << 32] + words).flatMap { withUnsafeBytes(of: $0.littleEndian, Array.init) }
    }

    private func put(into words: inout [UInt64], at slot: Int) {
        let start = words.count
        func pointer(_ kind: UInt64, _ high: Int) -> UInt64 { UInt64(start - slot - 1) << 2 | kind | UInt64(high) << 32 }
        switch self {
        case .null: break
        case .bytes(let bytes):
            words[slot] = pointer(1, 2 | bytes.count << 3)
            for from in stride(from: 0, to: bytes.count, by: 8) {
                words.append(bytes[from..<min(from + 8, bytes.count)].enumerated().reduce(0) { $0 | UInt64($1.element) << UInt64($1.offset * 8) })
            }
        case .texts(let texts):
            words[slot] = pointer(1, 6 | texts.count << 3)
            words += [UInt64](repeating: 0, count: texts.count)
            for (index, text) in texts.enumerated() { Capnp.text(text).put(into: &words, at: start + index) }
        case .record(let data, let pointers):
            words[slot] = pointer(0, data.count | pointers.count << 16)
            words += data + [UInt64](repeating: 0, count: pointers.count)
            for (index, value) in pointers.enumerated() { value.put(into: &words, at: start + data.count + index) }
        }
    }
}

/// A message that came in. What isn't there reads as zero or nil, as Cap'n Proto has it.
struct CapnpMessage {
    private struct TooLarge: Error {}
    private let segments: [[UInt64]]

    /// The first whole message in `bytes` and its size.
    static func next(in bytes: [UInt8]) throws -> (CapnpMessage, Int)? {
        func half(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(bytes[at + $1]) << ($1 * 8) } }
        guard bytes.count >= 8 else { return nil }
        let count = half(0) + 1
        guard count <= 64 else { throw TooLarge() }
        let head = (4 + count * 4 + 7) / 8 * 8
        guard bytes.count >= head else { return nil }
        let sizes = (0..<count).map { half(4 + $0 * 4) }, all = sizes.reduce(0, +)
        guard all <= 1 << 16 else { throw TooLarge() }
        guard bytes.count >= head + all * 8 else { return nil }
        var at = head, segments: [[UInt64]] = []
        for size in sizes {
            segments.append((0..<size).map { word in (0..<8).reduce(0) { $0 | UInt64(bytes[at + word * 8 + $1]) << UInt64($1 * 8) } })
            at += size * 8
        }
        return (CapnpMessage(segments: segments), at)
    }

    private func word(_ segment: Int, _ at: Int) -> UInt64 {
        segments.indices.contains(segment) && segments[segment].indices.contains(at) ? segments[segment][at] : 0
    }

    /// Where a pointer leads, and the pointer that says what is there.
    private func follow(_ segment: Int, _ slot: Int, hops: Int = 0) -> (segment: Int, at: Int, pointer: UInt64)? {
        let pointer = word(segment, slot)
        guard pointer != 0, hops < 4 else { return nil }
        guard pointer & 3 == 2 else { return (segment, slot + 1 + Int(Int32(bitPattern: UInt32(truncatingIfNeeded: pointer)) >> 2), pointer) }
        // In another segment.
        let pad = Int(pointer >> 3 & 0x1FFF_FFFF), other = Int(pointer >> 32)
        guard pointer & 4 != 0 else { return follow(other, pad, hops: hops + 1) }
        let far = word(other, pad)
        return (Int(far >> 32), Int(far >> 3 & 0x1FFF_FFFF), word(other, pad + 1))
    }

    struct Record {
        fileprivate let message: CapnpMessage, segment: Int, at: Int, data: Int, pointers: Int
        func word(_ index: Int) -> UInt64 { index < data ? message.word(segment, at + index) : 0 }
        func record(_ index: Int) -> Record? { index < pointers ? message.record(segment, at + data + index) : nil }
        func text(_ index: Int) -> String? {
            guard index < pointers, let found = message.follow(segment, at + data + index), found.pointer & 3 == 1, found.pointer >> 32 & 7 == 2 else { return nil }
            let count = min(Int(found.pointer >> 35), 4096)
            guard count > 0 else { return nil }
            return String(decoding: (0..<(count - 1)).map { UInt8(truncatingIfNeeded: message.word(found.segment, found.at + $0 / 8) >> UInt64($0 % 8 * 8)) }, as: UTF8.self)
        }
    }

    func record(_ segment: Int, _ slot: Int) -> Record? {
        guard let found = follow(segment, slot), found.pointer & 3 == 0 else { return nil }
        return Record(message: self, segment: found.segment, at: found.at, data: Int(found.pointer >> 32 & 0xFFFF), pointers: Int(found.pointer >> 48))
    }
}
