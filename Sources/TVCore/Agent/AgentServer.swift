import CryptoKit
import Foundation
import Network

/// Lets agents on other machines use the app's tools (Docs/agent.md "Other agents"): a small MCP server, reached over
/// the Wi-Fi both are on, an iPhone's cable (the computer's usbmuxd, which arrives here as loopback), the viewer's
/// Tailscale network, or from anywhere through Yingxia's relay (`AgentRelay`). Every request needs the key. The script in the prompt (ScriptAssets/agent) never sends it: it
/// signs a word it gets here, good for one request, so nobody else on the Wi-Fi can read the key or repeat a request.
/// The key itself is taken only from this machine, a cable and Tailscale, unless the viewer allows it on Wi-Fi.
@MainActor public final class AgentServer {
    public nonisolated static let port: UInt16 = 8795

    public enum State: Equatable, Sendable { case off, starting, ready(UInt16), failed(String) }

    /// What a tool answered, as the agent reads it.
    public struct Answer: Equatable, Sendable {
        public var text: String
        public var isError: Bool
        public init(_ text: String, isError: Bool = false) { self.text = text; self.isError = isError }
        /// A tool's result without its cards, cut when it is very long.
        public init(result: JSONValue) {
            self.init(AgentConversation.cut(AgentCard.split(result).result.jsonText, limit: 64 << 10))
        }
    }

    public var key: String
    /// Whether the key itself may come over plain Wi-Fi.
    public var takesKeyOnWiFi = false
    /// The page at /connect, which gives a phone the prompt (Apple TV, where nothing can be copied). It holds no key.
    public var page: String?
    public private(set) var state = State.off { didSet { if state != oldValue { onState?(state) } } }
    public var onState: ((State) -> Void)?

    private let info: JSONValue
    private let guide: String
    private let tools: () -> [AgentToolSpec]
    private let call: (String, [String: JSONValue]) async -> Answer
    private var listener: NWListener?
    /// A listener that was cancelled but still holds the port, and the port to open once it lets go.
    private var closing: NWListener?
    private var next: UInt16?
    private var guests: [ObjectIdentifier: NWConnection] = [:]
    /// Words given out to be signed, and when.
    private var words: [String: Date] = [:]
    private var last: Task<Void, Never>?

    /// `tools` and `call` are the app's; one call runs at a time.
    public init(key: String, version: String, guide: String, tools: @escaping () -> [AgentToolSpec],
                call: @escaping (String, [String: JSONValue]) async -> Answer) {
        self.key = key; self.guide = guide; self.tools = tools; self.call = call
        info = ["name": "Yingxia", "version": .string(version)]
    }

    /// 32 random bytes as text without a dot, so it can be part of a signature's header.
    public nonisolated static func newKey() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    // MARK: Listening

    public func start(port: UInt16 = AgentServer.port) {
        guard listener == nil else { return }
        guard closing == nil else { next = port; state = .starting; return }
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.prohibitedInterfaceTypes = [.cellular]
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener else { return }
                    if self.listener === listener { self.changed(state, port: listener.port?.rawValue ?? port) }
                    else if self.closing === listener, case .cancelled = state { self.closed() }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in Task { @MainActor in self?.welcome(connection) } }
            self.listener = listener
            state = .starting
            listener.start(queue: .global(qos: .userInitiated))
        } catch { state = .failed(error.localizedDescription) }
    }

    /// Whoever is connected is cut off too.
    public func stop() {
        next = nil
        close()
        state = .off
    }

    private func close() {
        if let listener { closing = listener; listener.cancel() }
        listener = nil
        for guest in guests.values { guest.cancel() }
        guests = [:]; words = [:]
    }

    private func closed() {
        closing = nil
        guard let port = next else { return }
        next = nil
        start(port: port)
    }

    private func changed(_ new: NWListener.State, port: UInt16) {
        switch new {
        case .ready: state = .ready(port)
        case .failed(let error):
            close()
            state = .failed(error.localizedDescription)
            Diagnostics.shared.record(.warning, "assistant", "server failed \(error)")
        default: state = .starting
        }
    }

    private func welcome(_ connection: NWConnection) {
        guard listener != nil, guests.count < 16, Self.mayEnter(connection.endpoint) else { return connection.cancel() }
        let isPrivate = Self.isPrivate(connection.endpoint), id = ObjectIdentifier(connection)
        guests[id] = connection
        connection.start(queue: .global(qos: .userInitiated))
        Task {
            await AgentHTTPTalk(connection: connection).run { [weak self] in
                await self?.proof($0, isPrivate: isPrivate) != nil
            } answer: { [weak self] in
                await self?.reply(to: $0, isPrivate: isPrivate) ?? AgentHTTPReply(status: 503)
            }
            guests[id] = nil
        }
    }

    // MARK: Who may come in

    /// This network, this machine, a cable or Tailscale; never an address routed in from elsewhere.
    nonisolated static func mayEnter(_ endpoint: NWEndpoint) -> Bool { isPrivate(endpoint) || LANDrop.isLocalPeer(endpoint) }

    /// Loopback (this machine, or a cable) and Tailscale's own ranges, 100.64.0.0/10 and fd7a:115c:a1e0::/48, where
    /// nobody in between can read along.
    nonisolated static func isPrivate(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        func four(_ address: IPv4Address) -> Bool {
            let bytes = [UInt8](address.rawValue)
            return bytes.count == 4 && (bytes[0] == 127 || bytes[0] == 100 && bytes[1] & 0xC0 == 64)
        }
        switch host {
        case .ipv4(let address): return four(address)
        case .ipv6(let address):
            if let mapped = address.asIPv4 { return four(mapped) }
            return address.isLoopback || [UInt8](address.rawValue).starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0])
        default: return false
        }
    }

    private enum Proof { case key, signed(word: String, body: String) }

    private func mark(_ words: String) -> String {
        Self.hex(HMAC<SHA256>.authenticationCode(for: Data(words.utf8), using: SymmetricKey(data: Data(key.utf8))))
    }
    private static func sum(_ data: Data) -> String { hex(SHA256.hash(data: data)) }
    private static func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    /// What the head of a request proves. The body is checked later: nobody without the key gets to send a large one.
    private func proof(_ request: AgentHTTPRequest, isPrivate: Bool) -> Proof? {
        guard !key.isEmpty, let given = request.headers["authorization"] else { return nil }
        guard given.hasPrefix("Signed ") else {
            return (isPrivate || takesKeyOnWiFi) && LANDrop.matches(given, "Bearer " + key) ? .key : nil
        }
        let parts = given.dropFirst(7).split(separator: ".").map(String.init)
        guard parts.count == 3, let date = words[parts[0]], date.timeIntervalSinceNow > -120,
              LANDrop.matches(parts[2], mark("ask \(parts[0]) \(parts[1])")) else { return nil }
        return .signed(word: parts[0], body: parts[1])
    }

    public func reply(to request: AgentHTTPRequest, isPrivate: Bool) async -> AgentHTTPReply {
        // Web pages have no business here, whatever name they reached it by.
        guard request.headers["origin"] == nil else { return AgentHTTPReply(status: 403) }
        if request.path == "/connect", let page {
            guard request.method == "GET" else { return AgentHTTPReply(status: 405, headers: ["Allow": "GET"]) }
            return AgentHTTPReply(status: 200, headers: ["Content-Type": "text/html; charset=utf-8", "Referrer-Policy": "no-referrer", "X-Frame-Options": "DENY",
                                                         "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'"],
                                  body: Data(page.utf8))
        }
        guard request.path == "/mcp" || request.path == "/mcp/" else { return AgentHTTPReply(status: 404) }
        if request.headers["authorization"] == "Signed" {
            if words.count >= 64, let oldest = words.min(by: { $0.value < $1.value }) { words[oldest.key] = nil }
            let word = Self.newKey()
            words[word] = Date()
            return AgentHTTPReply(status: 401, headers: ["WWW-Authenticate": "Signed " + word])
        }
        switch proof(request, isPrivate: isPrivate) {
        case .key: return await answer(request)
        case .signed(let word, let body):
            words[word] = nil
            guard body == Self.sum(request.body) else { return AgentHTTPReply(status: 401) }
            var reply = await answer(request)
            reply.headers["X-Signed"] = mark("reply \(word) \(Self.sum(reply.body))")
            return reply
        case nil: return AgentHTTPReply(status: 401, headers: ["WWW-Authenticate": "Bearer"])
        }
    }

    // MARK: MCP

    private static let modern = "2026-07-28", older = ["2025-11-25", "2025-06-18", "2025-03-26"]
    private static var versions: JSONValue { .array(([modern] + older).map(JSONValue.string)) }

    private func answer(_ request: AgentHTTPRequest) async -> AgentHTTPReply {
        guard request.method == "POST" else { return AgentHTTPReply(status: 405, headers: ["Allow": "POST"]) }
        guard let message = (try? JSONDecoder().decode(JSONValue.self, from: request.body))?.object, let method = message["method"]?.string else {
            return .error(400, nil, -32700, "Send one JSON-RPC message.")
        }
        // Notifications need no answer.
        guard let id = message["id"], id != .null else { return AgentHTTPReply(status: 202) }
        let params = message["params"]?.object ?? [:], version = request.headers["mcp-protocol-version"], isModern = version == Self.modern
        if let version, !isModern, !Self.older.contains(version) {
            return .error(400, id, -32022, "Unsupported protocol version", ["supported": Self.versions, "requested": .string(version)])
        }
        if isModern {
            guard request.headers["mcp-method"] == method, params["_meta"]?.object?["io.modelcontextprotocol/protocolVersion"]?.string == version,
                  method != "tools/call" || Self.plain(request.headers["mcp-name"]) == params["name"]?.string else {
                return .error(400, id, -32020, "Header mismatch: the headers and the message have to say the same.")
            }
        }
        var result: [String: JSONValue]
        switch method {
        case "server/discover":
            result = ["supportedVersions": Self.versions, "capabilities": ["tools": [:]], "instructions": .string(guide), "ttlMs": 60_000, "cacheScope": "private"]
        case "initialize" where !isModern:
            let asked = params["protocolVersion"]?.string ?? ""
            result = ["protocolVersion": .string(Self.older.contains(asked) ? asked : Self.older[0]), "capabilities": ["tools": [:]],
                      "serverInfo": info, "instructions": .string(guide)]
        case "ping" where !isModern: result = [:]
        case "tools/list":
            result = ["tools": .array(tools().map(Self.describe))]
            if isModern { result["ttlMs"] = 60_000; result["cacheScope"] = "private" }
        case "tools/call":
            guard let name = params["name"]?.string, tools().contains(where: { $0.name == name }) else { return .error(200, id, -32602, "Unknown tool") }
            let answer = await inTurn(name, params["arguments"]?.object ?? [:])
            result = ["content": [["type": "text", "text": .string(answer.text)]], "isError": .bool(answer.isError)]
        default: return .error(isModern ? 404 : 200, id, -32601, "Method not found")
        }
        if isModern { result["resultType"] = "complete"; result["_meta"] = ["io.modelcontextprotocol/serverInfo": info] }
        return .json(200, ["jsonrpc": "2.0", "id": id, "result": .object(result)])
    }

    private static func describe(_ tool: AgentToolSpec) -> JSONValue {
        ["name": .string(tool.name), "description": .string(tool.description), "inputSchema": tool.parameters,
         "annotations": ["readOnlyHint": .bool(tool.effect == .read), "destructiveHint": .bool(tool.effect == .destructive)]]
    }

    /// A header's text, which MCP sends as base64 when it isn't plain ASCII.
    private static func plain(_ header: String?) -> String? {
        guard let header, header.hasPrefix("=?base64?"), header.hasSuffix("?=") else { return header }
        return Data(base64Encoded: String(header.dropFirst(9).dropLast(2))).map { String(decoding: $0, as: UTF8.self) }
    }

    /// One call after the other: the tools share the app's state and one search.
    private func inTurn(_ name: String, _ arguments: [String: JSONValue]) async -> Answer {
        let before = last
        let mine = Task { await before?.value; return await call(name, arguments) }
        last = Task { _ = await mine.value }
        return await mine.value
    }
}
