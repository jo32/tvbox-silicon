import Foundation
import Network

/// One request to `AgentServer`, with its whole body. Header names are lowercase.
public struct AgentHTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var headers: [String: String]
    public var body: Data
    public init(method: String, path: String, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method; self.path = path; self.headers = headers; self.body = body
    }
}

public struct AgentHTTPReply: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status; self.headers = headers; self.body = body
    }

    static func json(_ status: Int, _ value: JSONValue) -> AgentHTTPReply {
        AgentHTTPReply(status: status, headers: ["Content-Type": "application/json"], body: Data(value.jsonText.utf8))
    }

    /// A JSON-RPC error.
    static func error(_ status: Int, _ id: JSONValue?, _ code: Int, _ words: String, _ data: JSONValue? = nil) -> AgentHTTPReply {
        var error: [String: JSONValue] = ["code": .number(Double(code)), "message": .string(words)]
        if let data { error["data"] = data }
        return .json(status, ["jsonrpc": "2.0", "id": id ?? .null, "error": .object(error)])
    }
}

/// One connection to `AgentServer`: requests one after another, each read whole before it is answered.
struct AgentHTTPTalk: Sendable {
    static let headLimit = 16 << 10, bodyLimit = 4 << 20
    /// The largest body taken before the head of the request has shown that its sender has the key.
    static let strangerLimit = 64 << 10
    let connection: NWConnection

    private struct Refusal: Error { let status: Int }

    func run(knows: @Sendable (AgentHTTPRequest) async -> Bool, answer: @Sendable (AgentHTTPRequest) async -> AgentHTTPReply) async {
        var rest = Data()
        while true {
            // Someone who says nothing for a minute is let go.
            let patience = Task { try await Task.sleep(for: .seconds(60)); connection.cancel() }
            defer { patience.cancel() }
            let request: AgentHTTPRequest?
            do { request = try await read(&rest, knows) }
            catch let refusal as Refusal { try? await send(AgentHTTPReply(status: refusal.status), closes: true); break }
            catch { break }
            patience.cancel()
            guard let request else { break }
            let closes = request.headers["connection"]?.lowercased() == "close"
            do { try await send(await answer(request), closes: closes) } catch { break }
            if closes { break }
        }
        connection.cancel()
    }

    /// The next request, or nil once the other side has closed.
    private func read(_ rest: inout Data, _ knows: @Sendable (AgentHTTPRequest) async -> Bool) async throws -> AgentHTTPRequest? {
        let gap = Data("\r\n\r\n".utf8)
        var found = rest.range(of: gap)
        while found == nil {
            guard rest.count <= Self.headLimit else { throw Refusal(status: 431) }
            guard let more = try await receive() else { return nil }
            rest.append(more)
            found = rest.range(of: gap)
        }
        guard let end = found else { return nil }
        guard var request = Self.head(rest[rest.startIndex..<end.lowerBound]) else { throw Refusal(status: 400) }
        guard request.headers["transfer-encoding"] == nil else { throw Refusal(status: 411) }
        let size = request.headers["content-length"].map { Int($0) ?? -1 } ?? 0
        guard size >= 0 else { throw Refusal(status: 400) }
        guard size <= Self.bodyLimit else { throw Refusal(status: 413) }
        if size > Self.strangerLimit { guard await knows(request) else { throw Refusal(status: 401) } }
        rest = Data(rest[end.upperBound...])
        if request.headers["expect"]?.lowercased() == "100-continue", rest.count < size { try await send(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)) }
        while rest.count < size {
            guard let more = try await receive() else { return nil }
            rest.append(more)
        }
        request.body = Data(rest.prefix(size))
        rest = Data(rest.dropFirst(size))
        return request
    }

    /// The request line and headers; nil when they aren't HTTP/1.
    static func head(_ data: Data) -> AgentHTTPRequest? {
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return AgentHTTPRequest(method: String(first[0]), path: String(first[1].split(separator: "?").first ?? ""), headers: headers)
    }

    private func receive() async throws -> Data? {
        try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { data, _, isLast, error in
                if let data, !data.isEmpty { done.resume(returning: data) }
                else if let error { done.resume(throwing: error) }
                else { done.resume(returning: isLast ? nil : Data()) }
            }
        }
    }

    private static let names = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
                                405: "Method Not Allowed", 411: "Length Required", 413: "Content Too Large",
                                431: "Request Header Fields Too Large", 503: "Service Unavailable"]

    private func send(_ reply: AgentHTTPReply, closes: Bool) async throws {
        var head = "HTTP/1.1 \(reply.status) \(Self.names[reply.status] ?? "Error")\r\nContent-Length: \(reply.body.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: \(closes ? "close" : "keep-alive")\r\n"
        for (name, value) in reply.headers { head += "\(name): \(value)\r\n" }
        try await send(Data((head + "\r\n").utf8) + reply.body)
    }

    private func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }
}
