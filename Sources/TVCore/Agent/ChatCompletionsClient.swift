import Foundation

/// The Chat Completions API most OpenAI-compatible servers speak: `POST {base}/chat/completions` with `stream: true`.
/// Tool calls arrive in pieces (`delta.tool_calls[]` by `index`) and are put together when the stream ends.
/// If a server refuses tools because reasoning is on, the request is retried once with `reasoning_effort: none`
/// and that choice is kept for later turns of that model.
public struct ChatCompletionsClient: AgentModelClient {
    /// Models that needed `none` on this connection, shared by every turn but kept per model: a relay can serve
    /// models that disagree about `none`, so a switch must not inherit another model's answer.
    private final class Fallback: @unchecked Sendable {
        private let lock = NSLock()
        private var models: Set<String> = []
        func isNeeded(for model: String) -> Bool { lock.withLock { models.contains(model) } }
        func remember(_ model: String) { lock.withLock { models.insert(model) } }
    }

    public let baseURL: URL
    private let authorization: AgentAuthorization
    private let session: URLSession
    private let fallback = Fallback()

    public init(baseURL: URL, session: URLSession = .shared, authorization: @escaping AgentAuthorization) {
        self.baseURL = baseURL; self.session = session; self.authorization = authorization
    }

    public func stream(model: String, instructions: String, messages: [AgentMessage], tools: [AgentToolSpec]) -> AsyncThrowingStream<AgentEvent, Error> {
        stream(model: model, instructions: instructions, messages: messages, tools: tools, cacheKey: nil)
    }

    /// Only OpenAI's own server gets `cacheKey`: some compatible servers refuse a field they don't know. The others
    /// that cache (DeepSeek, for one) do it by prefix alone.
    public func stream(model: String, instructions: String, messages: [AgentMessage], tools: [AgentToolSpec], cacheKey: String?) -> AsyncThrowingStream<AgentEvent, Error> {
        let cacheKey = AgentHTTP.isOpenAI(baseURL) ? cacheKey : nil
        let url = baseURL.appending(path: "chat/completions")
        let authorization = authorization
        let session = session
        let model = model
        // Some servers refuse function tools unless reasoning is off. Rather than special-casing model names, try
        // the plain request first and only repeat it with `reasoning_effort: none` when the server says that's why.
        // The refusal is remembered, so later turns go straight to the working request.
        let origin = reasoningOrigin(model: model)
        let plain = Self.body(model: model, instructions: instructions, messages: messages, tools: tools, cacheKey: cacheKey, origin: origin)
        let withoutReasoning = Self.body(model: model, instructions: instructions, messages: messages, tools: tools, cacheKey: cacheKey, reasoningEffort: "none", origin: origin)
        let attempts = fallback.isNeeded(for: model) ? [withoutReasoning] : [plain, withoutReasoning]
        Diagnostics.shared.record(.info, "assistant", "chat request model=\(model) messages=\(messages.count) tools=\(tools.count)")
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for (index, body) in attempts.enumerated() {
                        let stream = AgentHTTP.stream("chat", session: session, model: model,
                                                      build: { try await AgentHTTP.request(url, body: body, authorization: authorization) },
                                                      decoder: ChatCompletionsDecoder())
                        var emitted = false
                        do {
                            for try await event in stream {
                                emitted = true
                                continuation.yield(event)
                            }
                            // Kept only once the request without reasoning went through: a server that refuses
                            // both keeps being asked the plain way first.
                            if index > 0 { fallback.remember(model) }
                            continuation.finish()
                            return
                        } catch let failure as AgentFailure {
                            // Retry only before any answer reached the viewer, only once, and only for that refusal.
                            guard index == 0, !emitted, failure.needsReasoningEffortNone else { throw failure }
                            Diagnostics.shared.record(.info, "assistant", "chat retry reasoning_effort=none model=\(model)")
                        }
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The server's address without a user, password or query, any of which can hold a key, and the model.
    public func reasoningOrigin(model: String) -> String {
        var address = URLComponents()
        address.scheme = baseURL.scheme?.lowercased(); address.host = baseURL.host()?.lowercased(); address.port = baseURL.port
        address.path = baseURL.path.hasSuffix("/") ? String(baseURL.path.dropLast()) : baseURL.path
        return (address.string ?? "") + "|" + model
    }

    public func models() async throws -> [AgentModelInfo] {
        let provider = APIKeyConnection(baseURL: baseURL, wire: .chatCompletions).provider
        return try await AgentHTTP.models(base: baseURL, session: session, authorization: authorization, catalog: provider.catalogModels)
    }

    static func body(model: String, instructions: String, messages: [AgentMessage], tools: [AgentToolSpec], cacheKey: String? = nil, reasoningEffort: String? = nil, origin: String? = nil) -> JSONValue {
        var list: [JSONValue] = []
        if !instructions.isEmpty { list.append(["role": "system", "content": .string(instructions)]) }
        // DeepSeek's thinking models (and others served the same way) refuse a request with tools once an earlier answer
        // comes back without its `reasoning_content`: the first question worked and every later one failed (#9876). Only
        // a model that sent some gets it back, on the server it came from, for some refuse a field they don't know; an
        // answer that has none (from another model or server, or saved before it was kept) says so with an empty one.
        let thinks = origin != nil && messages.contains { $0.reasoning?.origin == origin }
        for message in AgentConversation.wireMessages(messages) {
            switch message.role {
            case .user:
                list.append(["role": "user", "content": .string(message.text)])
            case .assistant:
                var item: [String: JSONValue] = ["role": "assistant", "content": message.text.isEmpty ? .null : .string(message.text)]
                if !message.toolCalls.isEmpty {
                    item["tool_calls"] = .array(message.toolCalls.map {
                        ["id": .string($0.id), "type": "function",
                         "function": ["name": .string($0.name), "arguments": .string($0.arguments.isEmpty ? "{}" : $0.arguments)]]
                    })
                }
                if thinks { item["reasoning_content"] = .string(message.reasoning.flatMap { $0.origin == origin ? $0.text : nil } ?? "") }
                list.append(.object(item))
            case .tool:
                list.append(["role": "tool", "tool_call_id": .string(message.toolCallID ?? ""), "content": .string(message.text)])
            }
        }
        var body: [String: JSONValue] = ["model": .string(model), "messages": .array(list), "stream": true,
                                         "stream_options": ["include_usage": true]]
        if let cacheKey { body["prompt_cache_key"] = .string(cacheKey) }
        // An empty `tools` list is refused by some servers, so it is left out.
        if !tools.isEmpty {
            body["tools"] = .array(tools.map {
                ["type": "function", "function": ["name": .string($0.name), "description": .string($0.description), "parameters": $0.parameters]]
            })
        }
        if let reasoningEffort { body["reasoning_effort"] = .string(reasoningEffort) }
        return .object(body)
    }
}

/// Chat Completions chunks: `choices[0].delta.content` text, `delta.tool_calls` pieces, `usage` (the last chunk with
/// `include_usage`), an `error` object some servers send mid-stream, and `[DONE]`.
struct ChatCompletionsDecoder: AgentStreamDecoder, Sendable {
    private struct PendingCall: Sendable { var id: String; var name: String; var arguments: String }
    private(set) var isDone = false
    private var finishReason: String?
    private var calls: [Int: PendingCall] = [:]
    private var inputTokens: Int?
    private var outputTokens: Int?

    mutating func decode(_ event: SSEEvent) throws -> [AgentEvent] {
        let data = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        if data.isEmpty { return [] }
        if data == "[DONE]" { isDone = true; return [] }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(data.utf8)) else {
            throw AgentFailure(.invalidResponse, AgentFailures.unreadable)
        }
        if let error = json["error"] {
            throw AgentFailures.failure(code: error["code"]?.string ?? error["type"]?.string, message: error["message"]?.string ?? error.string,
                                        status: error["status"]?.int ?? json["status"]?.int)
        }
        if let usage = json["usage"], usage.object != nil {
            inputTokens = usage["prompt_tokens"]?.int ?? inputTokens
            outputTokens = usage["completion_tokens"]?.int ?? outputTokens
            // OpenAI's field, else DeepSeek's.
            AgentHTTP.recordCached(usage[path: "prompt_tokens_details", "cached_tokens"]?.int ?? usage["prompt_cache_hit_tokens"]?.int, of: usage["prompt_tokens"]?.int)
        }
        var events: [AgentEvent] = []
        for choice in json["choices"]?.array ?? [] {
            let delta = choice["delta"] ?? choice["message"]
            if case .string(let text)? = delta?["reasoning_content"], !text.isEmpty { events.append(.reasoning(text)) }
            if case .string(let text)? = delta?["content"], !text.isEmpty { events.append(.text(text)) }
            for (position, piece) in (delta?["tool_calls"]?.array ?? []).enumerated() {
                let index = piece["index"]?.int ?? position
                var call = calls[index] ?? PendingCall(id: "", name: "", arguments: "")
                if let id = piece["id"]?.string, !id.isEmpty { call.id = id }
                if let name = piece[path: "function", "name"]?.string, !name.isEmpty {
                    // Most servers send the name once; a few repeat it whole in each piece.
                    if !call.name.hasPrefix(name) { call.name += name }
                }
                if let arguments = piece[path: "function", "arguments"]?.string { call.arguments += arguments }
                calls[index] = call
            }
            if let reason = choice["finish_reason"]?.string { finishReason = reason }
        }
        return events
    }

    mutating func finish() throws -> [AgentEvent] {
        // Some servers end with a finish reason but no `[DONE]`.
        guard isDone || finishReason != nil else {
            throw AgentFailure(.network, L10n.text("The answer stopped before it finished. Try again."), code: "stream_ended")
        }
        if finishReason == "length", calls.isEmpty {
            throw AgentFailure(.server, L10n.text("The answer was cut short (%@).", "length"), code: "incomplete_length")
        }
        var events: [AgentEvent] = calls.keys.sorted().compactMap { index in
            guard let call = calls[index], !call.name.isEmpty else { return nil }
            return .toolCall(AgentToolCall(id: call.id.isEmpty ? "call_\(index)_\(UUID().uuidString.prefix(8))" : call.id,
                                           name: call.name, arguments: call.arguments))
        }
        events.append(.finished(inputTokens: inputTokens, outputTokens: outputTokens))
        return events
    }
}
