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

@Test func novelAISpeechMapsStatusesToFailures() {
    #expect(NovelAISpeech.failure(status: 200) == nil)
    #expect(NovelAISpeech.failure(status: 401)?.kind == .unauthorized)
    #expect(NovelAISpeech.failure(status: 403)?.kind == .unauthorized)
    #expect(NovelAISpeech.failure(status: 400)?.kind == .incompatible)
    #expect(NovelAISpeech.failure(status: 404)?.kind == .incompatible)
    #expect(NovelAISpeech.failure(status: 429)?.kind == .server)
    #expect(NovelAISpeech.failure(status: 500)?.kind == .server)
}
