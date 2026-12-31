import Foundation
import Testing
@testable import TVCore

/// A fake server for the assistant's tests, by host: each test registers its own host, so tests can run at once.
final class AgentStubProtocol: URLProtocol, @unchecked Sendable {
    struct Answer: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        /// Sent one after another, as a streaming server would.
        var chunks: [Data]
        init(status: Int = 200, headers: [String: String] = [:], chunks: [Data]) { self.status = status; self.headers = headers; self.chunks = chunks }
        init(status: Int = 200, headers: [String: String] = [:], text: String) { self.init(status: status, headers: headers, chunks: [Data(text.utf8)]) }
    }
    typealias Handler = @Sendable (URLRequest, Data) -> Answer
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    private static let lock = NSLock()

    static func register(_ host: String, _ handler: @escaping Handler) { lock.withLock { handlers[host] = handler } }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AgentStubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; body.append(buffer, count: count) }
        }
        guard let handler = Self.lock.withLock({ Self.handlers[url.host() ?? ""] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost)); return
        }
        let answer = handler(request, body)
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in answer.chunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func collect(_ stream: AsyncThrowingStream<AgentEvent, Error>) async throws -> [AgentEvent] {
    var events: [AgentEvent] = []
    for try await event in stream { events.append(event) }
    return events
}

private func decodeAll<D: AgentStreamDecoder>(_ decoder: inout D, _ text: String) throws -> [AgentEvent] {
    var events: [AgentEvent] = []
    for event in SSEParser.events(in: text) { events += try decoder.decode(event) }
    return events + (try decoder.finish())
}

private func body(_ data: Data) -> JSONValue { (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null }

private let history: [AgentMessage] = [
    AgentMessage(role: .user, text: "Find it"),
    AgentMessage(role: .assistant, text: "Looking", toolCalls: [AgentToolCall(id: "call_1", name: "search_videos", arguments: #"{"query":"x"}"#)]),
    AgentMessage(role: .tool, text: #"{"count":0}"#, toolCallID: "call_1"),
]

@Suite struct AgentSSETests {
    @Test func parsesEventsLinesAndComments() {
        let events = SSEParser.events(in: ": hello\r\nevent: one\r\ndata: a\r\ndata:b\r\n\r\ndata: {\"x\":1}\n\ndata: tail")
        #expect(events == [SSEEvent(name: "one", data: "a\nb"), SSEEvent(name: nil, data: #"{"x":1}"#), SSEEvent(name: nil, data: "tail")])
    }

    @Test func responsesTextToolCallsAndUsage() throws {
        let stream = """
        event: response.created
        data: {"type":"response.created","response":{"id":"resp_1"}}

        data: {"type":"response.output_text.delta","delta":"Hel"}

        data: {"type":"response.output_text.delta","delta":"lo"}

        data: {"type":"response.function_call_arguments.delta","item_id":"fc_1","delta":"{\\"query\\":"}

        data: {"type":"response.function_call_arguments.delta","item_id":"fc_1","delta":"\\"x\\"}"}

        data: {"type":"response.output_item.done","item":{"type":"function_call","id":"fc_1","call_id":"call_9","name":"search_videos"}}

        data: {"type":"response.output_item.done","item":{"type":"function_call","id":"fc_2","call_id":"call_10","name":"app_state","arguments":"{}"}}

        data: {"type":"response.completed","response":{"usage":{"input_tokens":12,"output_tokens":5}}}


        """
        var decoder = ResponsesDecoder()
        let events = try decodeAll(&decoder, stream)
        #expect(events == [.text("Hel"), .text("lo"),
                           .toolCall(AgentToolCall(id: "call_9", name: "search_videos", arguments: #"{"query":"x"}"#)),
                           .toolCall(AgentToolCall(id: "call_10", name: "app_state", arguments: "{}")),
                           .finished(inputTokens: 12, outputTokens: 5)])
    }

    @Test func chatCompletionsToolCallsInPieces() throws {
        let stream = """
        data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"Sure"}}]}

        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"search_videos","arguments":""}}]}}]}

        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"que"}}]}}]}

        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_b","function":{"name":"app_state","arguments":"{}"}}]}}]}

        data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ry\\":\\"x\\"}"}}]}}]}

        data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}

        data: {"choices":[],"usage":{"prompt_tokens":30,"completion_tokens":9}}

        data: [DONE]


        """
        var decoder = ChatCompletionsDecoder()
        let events = try decodeAll(&decoder, stream)
        #expect(events == [.text("Sure"),
                           .toolCall(AgentToolCall(id: "call_a", name: "search_videos", arguments: #"{"query":"x"}"#)),
                           .toolCall(AgentToolCall(id: "call_b", name: "app_state", arguments: "{}")),
                           .finished(inputTokens: 30, outputTokens: 9)])
    }

    @Test func chatCompletionsErrorsAndCutStreams() {
        do {
            var decoder = ChatCompletionsDecoder()
            _ = try decodeAll(&decoder, #"data: {"error":{"message":"Incorrect API key","code":"invalid_api_key"}}"# + "\n\n")
            Issue.record("error passed")
        } catch let failure as AgentFailure { #expect(failure.kind == .unauthorized) } catch { Issue.record("\(error)") }
        do {
            var decoder = ChatCompletionsDecoder()
            _ = try decodeAll(&decoder, #"data: {"choices":[{"delta":{"content":"Hi"}}]}"# + "\n\n")
            Issue.record("cut stream passed")
        } catch let failure as AgentFailure { #expect(failure.code == "stream_ended") } catch { Issue.record("\(error)") }
        // A finish reason without `[DONE]` is a whole answer.
        var decoder = ChatCompletionsDecoder()
        #expect((try? decodeAll(&decoder, #"data: {"choices":[{"delta":{"content":"Hi"},"finish_reason":"stop"}]}"# + "\n\n")) == [.text("Hi"), .finished(inputTokens: nil, outputTokens: nil)])
    }

}

@Suite struct AgentClientRequestTests {
    @Test func httpErrorsBecomeFailures() async {
        let host = "limit.agent.test"
        AgentStubProtocol.register(host) { _, _ in
            .init(status: 429, headers: ["x-request-id": "req_2"], text: #"{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"Usage limit"}}"#)
        }
        let client = ResponsesClient(baseURL: URL(string: "https://\(host)/v1")!, session: AgentStubProtocol.session()) { "token" }
        do {
            _ = try await collect(client.stream(model: "m", instructions: "", messages: history, tools: []))
            Issue.record("no failure")
        } catch let failure as AgentFailure {
            #expect(failure.kind == .usageLimit && failure.status == 429)
        } catch { Issue.record("\(error)") }
    }

    @Test func keychainRoundTrip() {
        let keychain = AgentKeychain(service: "com.yingxia.assistant.tests.\(UUID().uuidString)")
        let url = URL(string: "https://example.test/v1")!
        keychain.setAPIKey("sk-round-trip", for: url)
        #expect(keychain.apiKey(for: url) == "sk-round-trip")
        keychain.setAPIKey("sk-second", for: url)
        #expect(keychain.apiKey(for: url) == "sk-second")
        keychain.setAPIKey(nil, for: url)
        #expect(keychain.apiKey(for: url) == nil)
    }
}

/// A value shared with a stub's handler.
final class AgentLocked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ value: Value) { lock.withLock { self.value = value } }
    func update<T>(_ change: (inout Value) -> T) -> T { lock.withLock { change(&value) } }
}

private extension Array {
    func chunked(_ size: Int) -> [[Element]] { stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) } }
}
