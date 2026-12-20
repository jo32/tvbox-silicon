import Foundation
import Testing
@testable import TVCore

/// #8192: the reader calls the viewer's own speech service. These cover the parts that decide whether a request is
/// usable and whether an answer is speech: config validation, the three wire formats, status mapping and audio bytes.
/// They don't make network calls.

@Test func novelAISpeechOpenAIRequestCarriesKeyModelVoiceAndPCM() throws {
    let config = NovelAISpeechConfig(provider: .openAI, endpoint: "https://api.openai.com/v1/", model: "gpt-4o-mini-tts",
                                     voice: "alloy", apiKey: "sk-test")
    let request = try NovelAISpeech.request(config, text: "你好，世界")
    #expect(request.url?.absoluteString == "https://api.openai.com/v1/audio/speech")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
    let body = try #require(request.httpBody)
    let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect(json["model"] as? String == "gpt-4o-mini-tts")
    #expect(json["input"] as? String == "你好，世界")
    #expect(json["voice"] as? String == "alloy")
    #expect(json["response_format"] as? String == "pcm")
}

@Test func novelAISpeechMiMoRequestPutsTextInAssistantMessage() throws {
    let config = NovelAISpeechConfig(provider: .miMo, endpoint: "https://api.xiaomimimo.com/v1",
                                     model: "mimo-v2.5-tts", voice: "冰糖", apiKey: "mimo-test")
    let request = try NovelAISpeech.request(config, text: "正文")
    #expect(request.url?.absoluteString == "https://api.xiaomimimo.com/v1/chat/completions")
    #expect(request.value(forHTTPHeaderField: "api-key") == "mimo-test")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer mimo-test")
    let body = try #require(request.httpBody)
    let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    let messages = try #require(json["messages"] as? [[String: Any]])
    #expect(messages.last?["role"] as? String == "assistant")
    #expect(messages.last?["content"] as? String == "正文")
    let audio = try #require(json["audio"] as? [String: Any])
    #expect(audio["voice"] as? String == "冰糖")
    #expect(audio["format"] as? String == "pcm16")
}

@Test func novelAISpeechDoubaoRequestUsesResourceIdAndJSONLWire() throws {
    let config = NovelAISpeechConfig(provider: .doubao, endpoint: "https://openspeech.bytedance.com",
                                     model: "seed-tts-2.0", voice: "zh_female_vv_uranus_bigtts", apiKey: "doubao-test")
    let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    let request = try NovelAISpeech.request(config, text: "你好", requestID: id)
    #expect(request.url?.absoluteString == "https://openspeech.bytedance.com/api/v3/tts/unidirectional")
    #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "doubao-test")
    #expect(request.value(forHTTPHeaderField: "X-Api-Resource-Id") == "seed-tts-2.0")
    #expect(request.value(forHTTPHeaderField: "X-Api-Request-Id") == id.uuidString)
    let body = try #require(request.httpBody)
    let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    let params = try #require(json["req_params"] as? [String: Any])
    #expect(params["text"] as? String == "你好")
    #expect(params["speaker"] as? String == "zh_female_vv_uranus_bigtts")
}

@Test func novelAISpeechRejectsMissingAndInsecureConfig() {
    let noKey = NovelAISpeechConfig(provider: .openAI, endpoint: "https://api.openai.com/v1", model: "m", voice: "v")
    #expect(throws: NovelAISpeechError.self) { try NovelAISpeech.request(noKey, text: "x") }

    let insecure = NovelAISpeechConfig(provider: .custom, endpoint: "http://example.com/v1", model: "m", voice: "v", apiKey: "k")
    #expect(throws: NovelAISpeechError.self) { try NovelAISpeech.request(insecure, text: "x") }

    let local = NovelAISpeechConfig(provider: .custom, endpoint: "http://127.0.0.1:8080/v1", model: "m", voice: "v", apiKey: "k")
    let request = try? NovelAISpeech.request(local, text: "x")
    #expect(request?.url?.host() == "127.0.0.1")
}

@Test func novelAISpeechMapsStatusesToFailures() {
    #expect(NovelAISpeech.failure(status: 200) == nil)
    #expect(NovelAISpeech.failure(status: 401)?.kind == .unauthorized)
    #expect(NovelAISpeech.failure(status: 403)?.kind == .unauthorized)
    #expect(NovelAISpeech.failure(status: 400)?.kind == .incompatible)
    #expect(NovelAISpeech.failure(status: 404)?.kind == .incompatible)
    #expect(NovelAISpeech.failure(status: 429)?.kind == .server)
    #expect(NovelAISpeech.failure(status: 500)?.kind == .server)
}

@Test func novelAISpeechReadsOpenAIBinaryAndRejectsJSONError() throws {
    let pcm = Data([0, 0, 1, 0])
    let audio = try NovelAISpeech.audioData(pcm, contentType: "audio/pcm", wire: .openAISpeech)
    #expect(audio == pcm)
    let error = Data(#"{"error":{"message":"bad request"}}"#.utf8)
    #expect(throws: NovelAISpeechError.self) { try NovelAISpeech.audioData(error, contentType: "application/json", wire: .openAISpeech) }
}

@Test func novelAISpeechReadsMiMoBase64Audio() throws {
    let bytes = Data([1, 2, 3, 4])
    let json = Data(#"{"choices":[{"message":{"audio":{"data":"\#(bytes.base64EncodedString())"}}}]}"#.utf8)
    let audio = try NovelAISpeech.audioData(json, contentType: "application/json", wire: .miMoChat)
    #expect(audio == bytes)
    let malformed = Data(#"{"choices":[]}"#.utf8)
    #expect(throws: NovelAISpeechError.self) { try NovelAISpeech.audioData(malformed, contentType: "application/json", wire: .miMoChat) }
}

@Test func novelAISpeechReadsDoubaoJSONLAudioAndBusinessErrors() throws {
    let first = Data([5, 6]).base64EncodedString()
    let second = Data([7, 8]).base64EncodedString()
    let lines = "{\"code\":0,\"data\":\"\(first)\"}\n{\"code\":0,\"data\":\"\(second)\"}\n{\"code\":20000000,\"data\":null}\n"
    let audio = try NovelAISpeech.audioData(Data(lines.utf8), contentType: "text/plain", wire: .doubaoJSONL)
    #expect(audio == Data([5, 6, 7, 8]))
    let refused = "{\"code\":55000000,\"message\":\"resource mismatched\"}\n"
    #expect(throws: NovelAISpeechError.self) { try NovelAISpeech.audioData(Data(refused.utf8), contentType: "text/plain", wire: .doubaoJSONL) }
}

@Test func novelAISpeechDecodesRawPCM16() throws {
    let samples: [Int16] = [0, 16_384, -16_384]
    var data = Data()
    for sample in samples { var s = sample.littleEndian; data.append(Data(bytes: &s, count: 2)) }
    let decoded = try NovelAISpeechFormat.samples(from: data, sampleRate: 24_000)
    #expect(decoded.count == samples.count)
    #expect(abs(decoded[1] - 0.5) < 0.001)
    #expect(abs(decoded[2] + 0.5) < 0.001)
}

@Test func novelAISpeechProviderPresetsAreComplete() {
    for provider in NovelAISpeechProvider.allCases {
        if provider != .custom {
            #expect(!provider.defaultEndpoint.isEmpty)
            #expect(!provider.defaultModel.isEmpty)
            #expect(!provider.defaultVoice.isEmpty)
        }
        #expect(!provider.title.isEmpty)
    }
    #expect(NovelAISpeechProvider.miMo.wire == .miMoChat)
    #expect(NovelAISpeechProvider.doubao.wire == .doubaoJSONL)
    #expect(NovelAISpeechProvider.openAI.wire == .openAISpeech)
    #expect(NovelAISpeechProvider.custom.wire == .openAISpeech)
}
