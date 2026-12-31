import AVFoundation
import Foundation
import os
import Security

// Reading aloud with the viewer's own speech service (#8192): the on-device voices stay the default, but a book can be
// read by MiMo, Doubao (Volcengine), OpenAI or any OpenAI-compatible endpoint. The three wire formats differ, so each
// preset only fills in a request shape this file knows how to build and an answer this file knows how to read:
//   - OpenAI / compatible: POST {base}/audio/speech, binary audio in the body.
//   - MiMo: POST {base}/chat/completions, audio Base64 in choices[0].message.audio.data.
//   - Doubao: POST {base}/api/v3/tts/unidirectional, JSON lines with Base64 audio in `data`.
// Everything the viewer types lives in UserDefaults except the key, which goes to the Keychain; the key is read only
// while a request is made and never stored in the configuration.

/// The speech service a book is read with.
public enum NovelAISpeechProvider: String, Codable, CaseIterable, Sendable, Identifiable {
    case miMo
    case doubao
    case openAI
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .miMo: return "MiMo"
        case .doubao: return "Doubao"
        case .openAI: return "OpenAI"
        case .custom: return L10n.text("Custom")
        }
    }

    /// Preset base URL, normalised without a trailing slash. `custom` is left to the viewer.
    public var defaultEndpoint: String {
        switch self {
        case .miMo: return "https://api.xiaomimimo.com/v1"
        case .doubao: return "https://openspeech.bytedance.com"
        case .openAI: return "https://api.openai.com/v1"
        case .custom: return ""
        }
    }

    /// A model name to offer when the field is empty. Doubao's slot is its resource id.
    public var defaultModel: String {
        switch self {
        case .miMo: return "mimo-v2.5-tts"
        case .doubao: return "seed-tts-2.0"
        case .openAI: return "gpt-4o-mini-tts"
        case .custom: return ""
        }
    }

    /// A voice to offer when the field is empty.
    public var defaultVoice: String {
        switch self {
        case .miMo: return "冰糖"
        case .doubao: return "zh_female_vv_uranus_bigtts"
        case .openAI: return "alloy"
        case .custom: return ""
        }
    }

    /// The shape of the request and its answer. `custom` speaks OpenAI's speech API.
    public var wire: NovelAISpeechWire {
        switch self {
        case .miMo: return .miMoChat
        case .doubao: return .doubaoJSONL
        case .openAI, .custom: return .openAISpeech
        }
    }

    /// Placeholder shown in the key field.
    public var keyPlaceholder: String {
        switch self {
        case .openAI: return "sk-…"
        case .custom: return "…"
        default: return "…"
        }
    }
}

/// How a request is built and its answer read. Kept separate from the provider so a hand-edited custom endpoint can
/// still use a known wire format without pretending to be a preset.
public enum NovelAISpeechWire: String, Codable, Sendable {
    case openAISpeech
    case miMoChat
    case doubaoJSONL
}

/// What the reader needs to call a speech service. `apiKey` is filled from the Keychain for a request and is never
/// written into UserDefaults with the rest.
public struct NovelAISpeechConfig: Codable, Equatable, Sendable {
    public var provider: NovelAISpeechProvider
    public var endpoint: String
    public var model: String
    public var voice: String
    public var apiKey: String

    public init(provider: NovelAISpeechProvider = .openAI, endpoint: String = "", model: String = "",
                voice: String = "", apiKey: String = "") {
        self.provider = provider
        self.endpoint = endpoint
        self.model = model
        self.voice = voice
        self.apiKey = apiKey
    }

    /// The fields actually saved, without the secret.
    public var stored: NovelAISpeechStored {
        NovelAISpeechStored(provider: provider, endpoint: endpoint, model: model, voice: voice)
    }

    public var isComplete: Bool {
        !apiKey.isEmpty && !trimmedEndpoint.isEmpty && !model.isEmpty && !voice.isEmpty
    }

    public var trimmedEndpoint: String {
        var text = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    public var trimmedModel: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var trimmedVoice: String { voice.trimmingCharacters(in: .whitespacesAndNewlines) }
}

public struct NovelAISpeechStored: Codable, Equatable, Sendable {
    public var provider: NovelAISpeechProvider
    public var endpoint: String
    public var model: String
    public var voice: String

    public init(provider: NovelAISpeechProvider, endpoint: String, model: String, voice: String) {
        self.provider = provider
        self.endpoint = endpoint
        self.model = model
        self.voice = voice
    }
}

/// A failure to show in the voice settings or the reader, in the viewer's language.
public struct NovelAISpeechError: Error, Equatable, Sendable, LocalizedError {
    public enum Kind: String, Sendable {
        case missingConfiguration, unauthorized, incompatible, network, server, noAudio, cancelled
    }

    public var kind: Kind
    public var message: String
    public var status: Int?

    public init(_ kind: Kind, _ message: String, status: Int? = nil) {
        self.kind = kind
        self.message = message
        self.status = status
    }

    public var errorDescription: String? { message }
}

/// Persists the non-secret settings and keeps the key in the Keychain, as the assistant does.
public enum NovelAISpeechSettings {
    public static let configKey = "novel.aiSpeech.config"
    private static let service = "com.yingxia.novel.speech"

    public static var stored: NovelAISpeechStored? {
        get { UserDefaults.standard.data(forKey: configKey).flatMap { try? JSONDecoder().decode(NovelAISpeechStored.self, from: $0) } }
        set {
            guard let newValue else { UserDefaults.standard.removeObject(forKey: configKey); return }
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: configKey)
        }
    }

    /// The config with its key attached, for a request; nil when nothing is configured.
    public static var config: NovelAISpeechConfig? {
        guard let stored else { return nil }
        return NovelAISpeechConfig(provider: stored.provider, endpoint: stored.endpoint, model: stored.model,
                                   voice: stored.voice, apiKey: apiKey ?? "")
    }

    public static func save(_ config: NovelAISpeechConfig) {
        stored = config.stored
        setAPIKey(config.apiKey)
    }

    public static func clear() {
        stored = nil
        setAPIKey(nil)
    }

    public static var apiKey: String? {
        var query = base("apikey")
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = Keychain.copyMatching(query as CFDictionary, &result)
        if status != errSecSuccess, status != errSecItemNotFound {
            Diagnostics.shared.record(.warning, "readaloud", "AI speech key read failed status=\(status)")
        }
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        let key = String(decoding: data, as: UTF8.self)
        return key.isEmpty ? nil : key
    }

    public static func setAPIKey(_ key: String?) {
        Keychain.delete(base("apikey") as CFDictionary)
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return }
        var item = base("apikey")
        item[kSecValueData as String] = Data(trimmed.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = Keychain.add(item as CFDictionary, nil)
        if status != errSecSuccess { Diagnostics.shared.record(.warning, "readaloud", "AI speech key save failed status=\(status)") }
    }

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false]
    }
}

/// Builds the request and reads the answer. Pure functions here are covered by `NovelAISpeechTests`.
public enum NovelAISpeech {
    /// The maximum text one request carries. A chapter is cut into sentences well below this, so this only guards a
    /// service that would otherwise refuse a long paragraph.
    public static let maxTextLength = 2000

    /// HTTP status sent back for a service that answered but not with speech.
    public static func request(_ config: NovelAISpeechConfig, text: String, requestID: UUID = UUID()) throws -> URLRequest {
        guard !config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NovelAISpeechError(.missingConfiguration, L10n.text("Add an API key in AI Voice settings."))
        }
        let endpoint = config.trimmedEndpoint
        guard let base = URL(string: endpoint), let scheme = base.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1"].contains(base.host()?.lowercased() ?? "")),
              base.host() != nil else {
            throw NovelAISpeechError(.missingConfiguration, L10n.text("Check the AI Voice endpoint. Use https, or http only for localhost."))
        }
        let model = config.trimmedModel, voice = config.trimmedVoice
        guard !model.isEmpty, !voice.isEmpty else {
            throw NovelAISpeechError(.missingConfiguration, L10n.text("Add a model and voice in AI Voice settings."))
        }
        let spoken = String(text.prefix(maxTextLength))
        guard !spoken.isEmpty else {
            throw NovelAISpeechError(.incompatible, L10n.text("The speech service was given no text."))
        }

        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var request = URLRequest(url: base, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        switch config.provider.wire {
        case .openAISpeech:
            request.url = base.appending(path: "audio/speech")
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": model, "input": spoken, "voice": voice, "response_format": "pcm"
            ])

        case .miMoChat:
            request.url = base.appending(path: "chat/completions")
            // MiMo accepts either header; Bearer is the one the assistant already uses.
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue(key, forHTTPHeaderField: "api-key")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": model,
                "messages": [
                    ["role": "user", "content": L10n.text("Read in a natural, steady voice.")],
                    ["role": "assistant", "content": spoken],
                ],
                "audio": ["format": "pcm16", "voice": voice],
            ])

        case .doubaoJSONL:
            request.url = base.appending(path: "api/v3/tts/unidirectional")
            request.setValue(key, forHTTPHeaderField: "X-Api-Key")
            request.setValue(model, forHTTPHeaderField: "X-Api-Resource-Id")
            request.setValue(requestID.uuidString, forHTTPHeaderField: "X-Api-Request-Id")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "req_params": [
                    "text": spoken,
                    "speaker": voice,
                    "audio_params": ["format": "pcm", "sample_rate": 24_000],
                ],
            ])
        }
        return request
    }

    /// Maps an HTTP status to the failure shown to the viewer. 401/403 are key problems; 400/404/422 mean the endpoint
    /// or model doesn't speak the wire format we sent.
    public static func failure(status: Int) -> NovelAISpeechError? {
        switch status {
        case 200..<300: return nil
        case 401, 403:
            return NovelAISpeechError(.unauthorized, L10n.text("The API key was refused. Check it in AI Voice settings."), status: status)
        case 400, 404, 405, 415, 422:
            return NovelAISpeechError(.incompatible, L10n.text("The service didn't accept this request. Check the endpoint, model and voice."), status: status)
        case 429:
            return NovelAISpeechError(.server, L10n.text("The service is busy or out of credit. Try again later."), status: status)
        default:
            return NovelAISpeechError(.server, L10n.text("The speech service failed (%lld). Try again later.", Int64(status)), status: status)
        }
    }

    /// Reads speech bytes from a successful response. Binary for OpenAI-compatible, Base64 in JSON for MiMo, Base64 in
    /// JSON lines for Doubao. Each format is kept here so a malformed answer is an `incompatible` error, not a crash.
    public static func audioData(_ data: Data, contentType: String?, wire: NovelAISpeechWire) throws -> Data {
        switch wire {
        case .openAISpeech:
            guard !data.isEmpty else { throw NovelAISpeechError(.noAudio, L10n.text("The service returned no audio.")) }
            // An OpenAI-style error is JSON even on a non-2xx status; don't hand it to the decoder as audio.
            let head = data.prefix(1)
            if head == Data([0x7B]) { try rejectJSONError(data) }
            return data

        case .miMoChat:
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let audio = message["audio"] as? [String: Any],
                  let encoded = audio["data"] as? String,
                  let decoded = Data(base64Encoded: encoded), !decoded.isEmpty else {
                throw NovelAISpeechError(.incompatible, L10n.text("The speech service answered in a format this app can't read. Check the model."))
            }
            return decoded

        case .doubaoJSONL:
            let text = String(decoding: data, as: UTF8.self)
            var audio = Data()
            for line in text.split(separator: "\n") where !line.isEmpty {
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                if let code = json["code"] as? Int, code != 0, code != 20_000_000 {
                    // The code only: the service's message may quote the request.
                    Diagnostics.shared.record(.warning, "readaloud", "AI speech refused code=\(code)")
                    throw NovelAISpeechError(.incompatible, L10n.text("The speech service refused the voice. Check the model and voice."))
                }
                if let encoded = json["data"] as? String, let decoded = Data(base64Encoded: encoded) { audio.append(decoded) }
            }
            guard !audio.isEmpty else { throw NovelAISpeechError(.noAudio, L10n.text("The service returned no audio.")) }
            return audio
        }
    }

    private static func rejectJSONError(_ data: Data) throws {
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return }
        // Not the service's message: some quote part of the key back.
        Diagnostics.shared.record(.warning, "readaloud", "AI speech answered JSON instead of audio")
        throw NovelAISpeechError(.incompatible, L10n.text("The service didn't accept this request. Check the endpoint, model and voice."))
    }
}

/// Runs one speech request. Kept in the core so the request, status and decoding rules can be exercised in tests with
/// an injected URLSession.
public struct NovelAISpeechClient: Sendable {
    public static let shared = NovelAISpeechClient()

    public init() {}

    public func audio(for text: String, config: NovelAISpeechConfig, session: URLSession = .shared) async throws -> [Float] {
        let request = try NovelAISpeech.request(config, text: text)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await BoundedHTTPData.load(request, session: session, maximumBytes: 32_000_000)
        } catch {
            // Reading stopped, or another sentence was asked for: not a failure to show.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw NovelAISpeechError(.network, L10n.text("Couldn't reach the speech service. Check your connection."))
        }
        if let http = response as? HTTPURLResponse, let failure = NovelAISpeech.failure(status: http.statusCode) { throw failure }
        let audio = try NovelAISpeech.audioData(data, contentType: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"),
                                                wire: config.provider.wire)
        return try NovelAISpeechFormat.samples(from: audio, sampleRate: 24_000)
    }
}

/// The tone used when no style instruction is configured; a user message in MiMo isn't spoken, so it is safe to send.
public enum NovelAISpeechFormat {
    /// Decodes service audio to mono floats at Kokoro's sample rate, so the existing player and cache are unchanged.
    /// WAV, MP3 and raw PCM16 (24 kHz, little endian) are what the presets return.
    public static func samples(from data: Data, sampleRate: Int) throws -> [Float] {
        guard !data.isEmpty else { throw NovelAISpeechError(.noAudio, L10n.text("The service returned no audio.")) }
        if isRawPCM(data) { return pcm16(data, sampleRate: sampleRate) }
        let url = FileManager.default.temporaryDirectory.appending(path: "novel-ai-speech-\(UUID().uuidString).audio")
        defer { try? FileManager.default.removeItem(at: url) }
        guard (try? data.write(to: url)) != nil,
              let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false) else {
            throw NovelAISpeechError(.incompatible, L10n.text("The service's audio could not be played on this device."))
        }
        let count = AVAudioFrameCount(file.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count),
              (try? file.read(into: buffer)) != nil, let channel = buffer.floatChannelData?[0] else {
            throw NovelAISpeechError(.incompatible, L10n.text("The service's audio could not be played on this device."))
        }
        let values = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        return resample(values, from: Int(file.processingFormat.sampleRate), to: sampleRate)
    }

    /// WAV and MP3 carry a signature; a bare stream of 16-bit samples does not.
    private static func isRawPCM(_ data: Data) -> Bool {
        let head = data.prefix(12)
        if head.count >= 4 {
            let bytes = [UInt8](head.prefix(4))
            if bytes == Array("RIFF".utf8) || bytes == Array("ID3".utf8) ||
                (bytes[0] == 0xFF && bytes[1] & 0xE0 == 0xE0) { return false }
        }
        return data.count >= 2 && data.count % 2 == 0
    }

    private static func pcm16(_ data: Data, sampleRate: Int) -> [Float] {
        data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            let values = samples.map { Float($0.littleEndian) / 32767 }
            return resample(values, from: sampleRate, to: sampleRate)
        }
    }

    /// Linear resampling is enough for speech (24 kHz sources are already at the player's rate).
    private static func resample(_ values: [Float], from source: Int, to target: Int) -> [Float] {
        guard source > 0, target > 0, source != target, !values.isEmpty else { return values }
        let count = max(1, Int((Double(values.count) * Double(target) / Double(source)).rounded(.down)))
        var result = [Float]()
        result.reserveCapacity(count)
        for i in 0..<count {
            let position = Double(i) * Double(source) / Double(target)
            let low = Int(position), high = min(low + 1, values.count - 1)
            let part = Float(position - Double(low))
            result.append(values[low] * (1 - part) + values[high] * part)
        }
        return result
    }
}
