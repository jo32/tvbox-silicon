import Foundation

// The assistant (Docs/agent.md): a chat with a model that can operate the app through tools. This file is the contract
// the pieces share; the model clients, the loop, the sign-in and the app's tools each live in their own files.

/// One turn of the conversation as the model sees it.
public struct AgentMessage: Codable, Equatable, Sendable, Identifiable {
    public enum Role: String, Codable, Sendable { case user, assistant, tool }
    public var id: UUID
    public var role: Role
    /// The words: the viewer's, the model's, or a tool's result (JSON text).
    public var text: String
    /// The tools the model asked for in this assistant turn.
    public var toolCalls: [AgentToolCall]
    /// For a tool turn: the call it answers.
    public var toolCallID: String?
    /// For a tool turn: what it found, drawn as cards for the viewer. Never sent to the model.
    public var cards: [AgentCard]?
    public var date: Date
    /// For an assistant turn: what the model thought before it, when its server sent that. Never shown; only sent back
    /// to the same model on the same server, as some servers ask (#9876).
    public var reasoning: Reasoning?

    public struct Reasoning: Codable, Equatable, Sendable {
        /// The server and model it came from (`AgentModelClient.reasoningOrigin`): two relays can both call a model
        /// "deepseek-reasoner", and a conversation goes on when the viewer switches between them.
        public var origin: String
        public var text: String
        public init(origin: String, text: String) { self.origin = origin; self.text = text }
    }

    public init(id: UUID = UUID(), role: Role, text: String, toolCalls: [AgentToolCall] = [], toolCallID: String? = nil,
                cards: [AgentCard]? = nil, date: Date = Date(), reasoning: Reasoning? = nil) {
        self.id = id; self.role = role; self.text = text; self.toolCalls = toolCalls; self.toolCallID = toolCallID
        self.cards = cards; self.date = date; self.reasoning = reasoning
    }
}

/// Something a tool found (a video, a TMDB title, a song, a book, a comic, a channel, a setting, a history entry, a
/// favorite), drawn as a card under the tool's line; tapping it plays or opens it. A tool hands its cards over under
/// `resultKey` in its result, and the conversation keeps them with the tool's turn instead of sending them to the
/// model, so cards cost no tokens.
public struct AgentCard: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// A short second line: the year and source, the artist, or the episode.
    public var subtitle: String?
    public var poster: URL?
    public var posterHeaders: [String: String]?
    /// How much has been watched, 0 to 1, for a title in progress.
    public var progress: Double?
    /// The arguments of the tool (`tool`) that plays or opens it.
    public var play: [String: JSONValue]
    /// The tool a tap runs; nil is `play` (cards saved before there were others).
    public var action: String?
    /// The symbol shown while there is no cover, or instead of one (a setting).
    public var symbol: String?
    /// A square cover (a song, a channel, a setting) instead of a poster.
    public var square: Bool?

    public init(id: String, title: String, subtitle: String? = nil, poster: URL? = nil, posterHeaders: [String: String]? = nil,
                progress: Double? = nil, play: [String: JSONValue], action: String? = nil, symbol: String? = nil, square: Bool = false) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.poster = poster
        self.posterHeaders = posterHeaders?.isEmpty == false ? posterHeaders : nil; self.progress = progress; self.play = play
        self.action = action == "play" ? nil : action; self.symbol = symbol; self.square = square ? true : nil
    }

    /// The tool a tap runs, with `play` as its arguments.
    public var tool: String { action ?? "play" }

    public static let resultKey = "_cards"

    /// `result` with `cards` under `resultKey`, for the conversation to take out.
    public static func attach(_ cards: [AgentCard], to result: JSONValue) -> JSONValue {
        guard !cards.isEmpty, case .object(var fields) = result,
              let data = try? JSONEncoder().encode(cards), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return result }
        fields[resultKey] = value
        return .object(fields)
    }

    /// The result as the model sees it, and the cards it held.
    public static func split(_ result: JSONValue) -> (result: JSONValue, cards: [AgentCard]) {
        guard case .object(var fields) = result, let value = fields.removeValue(forKey: resultKey) else { return (result, []) }
        let cards = (try? JSONEncoder().encode(value)).flatMap { try? JSONDecoder().decode([AgentCard].self, from: $0) } ?? []
        return (.object(fields), cards)
    }
}

/// A tool the model asked to run, with its arguments as the JSON text the model wrote.
public struct AgentToolCall: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var arguments: String
    public init(id: String, name: String, arguments: String) { self.id = id; self.name = name; self.arguments = arguments }

    /// The call with the arguments named `secrets` covered, for the conversation, its file and the activity list.
    /// Arguments that can't be read as an object are left out whole: the secret could be anywhere in them.
    public func hiding(_ secrets: Set<String>) -> AgentToolCall {
        guard !secrets.isEmpty else { return self }
        var copy = self
        guard case .object(var fields)? = JSONValue.parse(arguments) else { copy.arguments = "{}"; return copy }
        for key in secrets { if let value = fields[key], value != .string("") { fields[key] = .string("••••••") } }
        copy.arguments = JSONValue.object(fields).jsonText
        return copy
    }
}

/// What a tool may do, which decides whether the viewer is asked first.
public enum AgentToolEffect: String, Codable, Sendable {
    /// Reads or shows (search, list, open a page, play): runs at once.
    case read
    /// Changes something the viewer can easily undo (a setting, a favorite, the playback speed).
    case change
    /// Hard to undo or touches what the viewer made (remove a subscription, overwrite a script, clear history):
    /// always asks, whatever the settings say.
    case destructive
}

/// A tool as the model is told about it.
public struct AgentToolSpec: Equatable, Sendable {
    /// `snake_case`, unique, at most 64 characters (both APIs' limit).
    public var name: String
    /// What it does and when to use it, written for the model, in English.
    public var description: String
    /// A JSON Schema object for the arguments (`type: object`, `properties`, `required`).
    public var parameters: JSONValue
    public var effect: AgentToolEffect
    /// Arguments that carry a secret (a source's cookie or token): the tool gets them, and nothing else keeps or shows
    /// them (`AgentToolCall.hiding`).
    public var secrets: Set<String>
    public init(name: String, description: String, parameters: JSONValue, effect: AgentToolEffect, secrets: Set<String> = []) {
        self.name = name; self.description = description; self.parameters = parameters; self.effect = effect; self.secrets = secrets
    }
}

/// A tool the assistant can use. The app's tools run on the main actor, where the app's state lives.
public protocol AgentTool: Sendable {
    var spec: AgentToolSpec { get }
    /// Runs it. `arguments` is the parsed JSON object the model sent. The result goes back to the model as JSON; keep it
    /// small (lists capped, long text cut) and never put secrets in it. Throw `AgentToolError` for a refusal the
    /// model should read.
    @MainActor func run(_ arguments: [String: JSONValue]) async throws -> JSONValue
}

public struct AgentToolError: Error, Equatable, Sendable, LocalizedError {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The tools on offer, by name.
@MainActor public final class AgentToolbox {
    public private(set) var tools: [String: any AgentTool] = [:]
    public private(set) var order: [String] = []
    public init(_ tools: [any AgentTool] = []) { tools.forEach(add) }
    public func add(_ tool: any AgentTool) {
        let name = tool.spec.name
        if tools[name] == nil { order.append(name) }
        tools[name] = tool
    }
    public var specs: [AgentToolSpec] { order.compactMap { tools[$0]?.spec } }
    /// Swaps in a new set, e.g. after a subscription made a section appear.
    public func replace(with tools: [any AgentTool]) {
        self.tools = [:]; order = []
        tools.forEach(add)
    }
}

/// What a model client streams back for one request.
public enum AgentEvent: Equatable, Sendable {
    /// More of the answer's words.
    case text(String)
    /// More of what the model thinks before it answers (`reasoning_content`).
    case reasoning(String)
    /// A finished tool call (its arguments complete).
    case toolCall(AgentToolCall)
    /// The request finished; `inputTokens`/`outputTokens` when the server said.
    case finished(inputTokens: Int?, outputTokens: Int?)
}

/// A failure the viewer is shown, in their language, with what to do about it.
public struct AgentFailure: Error, Equatable, Sendable, LocalizedError {
    public enum Kind: String, Sendable { case notSignedIn, unauthorized, usageLimit, unavailable, unsupported, network, server, invalidResponse, cancelled }
    public var kind: Kind
    public var message: String
    /// The server's own code (e.g. `subscription_sharing_usage_limit_exceeded`) and HTTP status, for the log.
    public var code: String?
    public var status: Int?
    /// The server's untranslated message, for wire compatibility fallbacks. Never shown to the viewer.
    var serverMessage: String?
    public init(_ kind: Kind, _ message: String, code: String? = nil, status: Int? = nil, serverMessage: String? = nil) {
        self.kind = kind; self.message = message; self.code = code; self.status = status; self.serverMessage = serverMessage
    }
    public var errorDescription: String? { message }
}

/// A model behind one wire format. Implementations: `ResponsesClient` (`POST {base}/responses`, OpenAI and ChatGPT
/// plan sign-in) and `ChatCompletionsClient` (`POST {base}/chat/completions`, OpenAI-compatible servers).
public protocol AgentModelClient: Sendable {
    /// Streams one model turn. `instructions` is the system prompt; `messages` the conversation so far, tool results
    /// included. Throws `AgentFailure`. Cancelling the task stops the request.
    func stream(model: String, instructions: String, messages: [AgentMessage], tools: [AgentToolSpec]) -> AsyncThrowingStream<AgentEvent, Error>
    /// The models this account can use, best first (`GET {base}/models`), as (id, display name).
    func models() async throws -> [AgentModelInfo]
    /// `stream` with a key the provider routes requests that share a long prefix by, so they hit its prompt cache
    /// (`prompt_cache_key`). Clients whose server doesn't take one ignore it.
    func stream(model: String, instructions: String, messages: [AgentMessage], tools: [AgentToolSpec], cacheKey: String?) -> AsyncThrowingStream<AgentEvent, Error>
    /// Names where `model`'s reasoning comes from, to send it back there alone. Never holds a key or a sign-in.
    func reasoningOrigin(model: String) -> String
}

extension AgentModelClient {
    public func reasoningOrigin(model: String) -> String { model }

    public func stream(model: String, instructions: String, messages: [AgentMessage], tools: [AgentToolSpec], cacheKey: String?) -> AsyncThrowingStream<AgentEvent, Error> {
        stream(model: model, instructions: instructions, messages: messages, tools: tools)
    }
}

public struct AgentModelInfo: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// How the assistant reaches a model. Secrets never leave the Keychain except in the request's header.
public enum AgentConnection: Codable, Equatable, Sendable {
    /// The viewer's own key: OpenAI or any OpenAI-compatible server.
    case apiKey(APIKeyConnection)
    /// Sign in with ChatGPT (plan usage): tokens in the Keychain (`ChatGPTSignIn`).
    case chatGPT(accountLabel: String)
}

public struct APIKeyConnection: Codable, Equatable, Sendable {
    public enum Wire: String, Codable, Sendable, CaseIterable { case responses, chatCompletions }
    /// e.g. https://api.openai.com/v1
    public var baseURL: URL
    public var wire: Wire
    public init(baseURL: URL, wire: Wire) { self.baseURL = baseURL; self.wire = wire }
    public static let openAI = APIKeyConnection(baseURL: URL(string: "https://api.openai.com/v1")!, wire: .responses)
}

/// Ready-made API key connections. Every preset speaks a wire format the app already implements, so it needs no
/// per-provider client: the preset fills in the server and API, and the viewer only supplies the key.
public enum APIKeyProvider: String, Codable, CaseIterable, Sendable, Identifiable {
    case openAI, deepSeek, claude, kimi, qwen, glm, openRouter, custom

    public var id: String { rawValue }

    /// The preset's endpoint and wire format. `custom` keeps whatever the viewer typed.
    public var connection: APIKeyConnection? {
        switch self {
        case .openAI: return .openAI
        case .deepSeek: return APIKeyConnection(baseURL: URL(string: "https://api.deepseek.com")!, wire: .chatCompletions)
        case .claude: return APIKeyConnection(baseURL: URL(string: "https://api.anthropic.com/v1")!, wire: .chatCompletions)
        case .kimi: return APIKeyConnection(baseURL: URL(string: "https://api.moonshot.cn/v1")!, wire: .chatCompletions)
        case .qwen: return APIKeyConnection(baseURL: URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1")!, wire: .chatCompletions)
        case .glm: return APIKeyConnection(baseURL: URL(string: "https://open.bigmodel.cn/api/paas/v4")!, wire: .chatCompletions)
        case .openRouter: return APIKeyConnection(baseURL: URL(string: "https://openrouter.ai/api/v1")!, wire: .chatCompletions)
        case .custom: return nil
        }
    }

    /// The key's usual prefix, offered as the field's placeholder.
    public var keyPlaceholder: String {
        switch self {
        case .claude: return "sk-ant-…"
        case .openRouter: return "sk-or-…"
        case .qwen, .glm: return "…"
        default: return "sk-…"
        }
    }
}

public extension APIKeyProvider {
    /// What Automatic takes on the preset's server when the server lists it, ahead of the list's first model. DashScope
    /// lists other makers' models first (`MiniMax/…`) and refuses them on its compatible endpoint, so Automatic sent every
    /// message to a model that answered 400 (#6498).
    var automaticModels: [String] {
        switch self {
        case .qwen: return ["qwen-plus", "qwen-max", "qwen-turbo"]
        default: return []
        }
    }

    /// Chat and vision models the preset's server accepts on `/chat/completions` but leaves out of `GET /models`.
    /// Zhipu's `/api/paas/v4/models` only lists its mainline paid models (13 in #10872) and omits the free Flash and
    /// vision models shown in its own model overview and pricing pages. Appended after the server's list so the
    /// server stays authoritative for ordering and Automatic still takes its first model.
    var catalogModels: [AgentModelInfo] {
        guard self == .glm else { return [] }
        return [
            "glm-5.4", "glm-5.3", "glm-5.3-flash", "glm-5.3-flashx", "glm-5.3-flashx-legal",
            "glm-5.2", "glm-5.1", "glm-5v-turbo", "glm-5-turbo", "glm-5",
            "glm-4.7", "glm-4.7-flashx", "glm-4.7-flash",
            "glm-4.6", "glm-4.6v", "glm-4.6v-flash",
            "glm-4.5", "glm-4.5-air", "glm-4.5-airx", "glm-4.5-flash",
            "glm-4.1v-thinking-flashx", "glm-4.1v-thinking-flash",
            "glm-4-long",
           
            "glm-4-flashx-250414", "glm-4-flash-250414",
        ].map { AgentModelInfo(id: $0, name: $0) }
    }
}

public extension AgentConnection {
    /// The model Automatic uses from the server's list: the preset's own, when listed, else the list's first.
    func automaticModel(from models: [AgentModelInfo]) -> String? {
        if case .apiKey(let key) = self,
           let own = key.provider.automaticModels.first(where: { id in models.contains { $0.id == id } }) {
            return own
        }
        return models.first?.id
    }
}

public extension APIKeyConnection {
    /// The matching preset, or `custom` for a hand-edited endpoint or wire format.
    var provider: APIKeyProvider {
        APIKeyProvider.allCases.first {
            guard let preset = $0.connection else { return false }
            return preset.baseURL.absoluteString == baseURL.absoluteString && preset.wire == wire
        } ?? .custom
    }
}
