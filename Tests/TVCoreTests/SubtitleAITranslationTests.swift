import Foundation
import Testing
@testable import TVCore

private func cue(_ seconds: Double, _ text: String, length: Double = 2) -> SubtitleDocument.Cue {
    SubtitleDocument.Cue(start: Int64(seconds * 1_000_000), end: Int64((seconds + length) * 1_000_000), text: text)
}

/// A model that answers each request with "N: <text> (ko)" for every line it was sent, and remembers what it was sent.
private final class EchoModel: AgentModelClient, @unchecked Sendable {
    struct Request { var messages: [AgentMessage]; var instructions: String; var cacheKey: String? }
    private let lock = NSLock()
    private var _requests: [Request] = []
    var requests: [Request] { lock.withLock { _requests } }
    /// Held requests wait for `release()` before they answer.
    var holds = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func stream(model: String, instructions: String, messages: [AgentMessage], tools: [AgentToolSpec]) -> AsyncThrowingStream<AgentEvent, Error> {
        stream(model: model, instructions: instructions, messages: messages, tools: tools, cacheKey: nil)
    }

    func stream(model: String, instructions: String, messages: [AgentMessage], tools: [AgentToolSpec], cacheKey: String?) -> AsyncThrowingStream<AgentEvent, Error> {
        lock.withLock { _requests.append(Request(messages: messages, instructions: instructions, cacheKey: cacheKey)) }
        let lines = (messages.last?.text ?? "").split(separator: "\n").compactMap { SubtitleAITranslation.ReplyReader.parse(String($0)) }
        let holds = holds
        return AsyncThrowingStream { continuation in
            let task = Task {
                if holds { await withCheckedContinuation { c in self.lock.withLock { self.waiting.append(c) } } }
                // Split mid-line, as a stream does.
                let reply = lines.map { "\($0.number): \($0.text) (ko)" }.joined(separator: "\n")
                let middle = reply.index(reply.startIndex, offsetBy: reply.count / 2)
                continuation.yield(.text(String(reply[..<middle])))
                continuation.yield(.text(String(reply[middle...])))
                continuation.yield(.finished(inputTokens: nil, outputTokens: nil))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func release() { lock.withLock { let all = waiting; waiting = []; return all }.forEach { $0.resume() } }
    func models() async throws -> [AgentModelInfo] { [AgentModelInfo(id: "m", name: "m")] }
}

/// A model that leaves most of its first batch out (one line translated, one copied back as it was, the rest
/// omitted, as DeepSeek did on the owner's manga page), then answers a fresh conversation in full.
private final class OmittingModel: AgentModelClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [[AgentMessage]] = []
    var requests: [[AgentMessage]] { lock.withLock { _requests } }

    func stream(model: String, instructions: String, messages: [AgentMessage], tools: [AgentToolSpec]) -> AsyncThrowingStream<AgentEvent, Error> {
        stream(model: model, instructions: instructions, messages: messages, tools: tools, cacheKey: nil)
    }

    func stream(model: String, instructions: String, messages: [AgentMessage], tools: [AgentToolSpec], cacheKey: String?) -> AsyncThrowingStream<AgentEvent, Error> {
        let first = lock.withLock { _requests.append(messages); return _requests.count == 1 }
        let lines = (messages.last?.text ?? "").split(separator: "\n").compactMap { SubtitleAITranslation.ReplyReader.parse(String($0)) }
        return AsyncThrowingStream { continuation in
            let reply = first
                ? lines.prefix(1).map { "\($0.number): \($0.text) (ko)" } + lines.dropFirst().prefix(1).map { "\($0.number): \($0.text)" }
                : lines.map { "\($0.number): \($0.text) (ko)" }
            continuation.yield(.text(reply.joined(separator: "\n")))
            continuation.yield(.finished(inputTokens: nil, outputTokens: nil))
            continuation.finish()
        }
    }

    func models() async throws -> [AgentModelInfo] { [AgentModelInfo(id: "m", name: "m")] }
}

@MainActor private func settle(_ translator: LiveSubtitleTranslator, _ model: EchoModel, requests: Int) async {
    for _ in 0..<300 where model.requests.count < requests || translator.state == .translating {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@Suite struct SubtitleAITranslationTests {
    @Test func promptAndStreamedRepliesRoundTrip() {
        let cues = [cue(1, "Hello"), cue(3, "Two\nlines")]
        #expect(SubtitleAITranslation.prompt(cues) == "1: Hello\n2: Two\\nlines")
        var reader = SubtitleAITranslation.ReplyReader()
        #expect(reader.feed("Sure:\n1: 안녕").isEmpty)
        let first = reader.feed("하세요\n2：두\\n줄\n")
        #expect(first.map(\.number) == [1, 2])
        #expect(first.map(\.text) == ["안녕하세요", "두\n줄"])
        #expect(reader.feed("3. 끝").isEmpty)
        #expect(reader.finish().map(\.text) == ["끝"])
        // Decorated numbers (DeepSeek's markdown and brackets) are lines, not dropped whole.
        #expect(SubtitleAITranslation.ReplyReader.parse("**2:** 둘")?.text == "둘")
        #expect(SubtitleAITranslation.ReplyReader.parse("- 3: 셋")?.number == 3)
        #expect(SubtitleAITranslation.ReplyReader.parse("【4】넷")?.number == 4)
        #expect(SubtitleAITranslation.ReplyReader.parse("５：다섯")?.number == 5)
        #expect(SubtitleAITranslation.ReplyReader.parse("```") == nil)
        #expect(SubtitleAITranslation.ReplyReader.parse("4:") == nil)
    }

    @Test func batchesStartAtThePlayheadAndSkipWhatIsDone() {
        let cues = (0..<100).map { cue(Double($0) * 4, "line \($0)") } + [cue(400, "line 1")]
        let batch = SubtitleAITranslation.batch(cues, at: 20_000_000) { $0 == "line 6" }
        #expect(batch.first?.text == "line 5")
        #expect(!batch.contains { $0.text == "line 6" })
        #expect(batch.count == SubtitleAITranslation.batchCues)
        // Past the lookahead nothing is asked for.
        let late = SubtitleAITranslation.batch([cue(500, "far")], at: 0) { _ in false }
        #expect(late.isEmpty)
        // A line said twice goes once.
        #expect(SubtitleAITranslation.batch([cue(1, "Yes"), cue(4, "Yes"), cue(6, "No")], at: 0) { _ in false }.map(\.text) == ["Yes", "No"])
    }

    @Test func documentWindowsReachBackForLongCues() throws {
        let srt = "1\n00:00:01,000 --> 00:01:00,000\nLong\n\n2\n00:00:05,000 --> 00:00:06,000\nShort\n\n3\n00:02:00,000 --> 00:02:02,000\nLater\n"
        let document = try SubtitleDocument(id: "d", name: "a.srt", data: Data(srt.utf8))
        #expect(document.cues(from: 30_000_000, to: 130_000_000).map(\.text) == ["Long", "Later"])
        #expect(document.cues(from: 0, to: 5_500_000).map(\.text) == ["Long", "Short"])
        #expect(document.cues(from: 200_000_000, to: 300_000_000).isEmpty)
    }

    @Test func memoryKeepsLinesAcrossLaunches() throws {
        let directory = URL.temporaryDirectory.appending(path: "subtitle-memory-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let memory = SubtitleTranslationMemory(directory: directory)
        memory.remember("안녕", for: "Hello", into: "ko")
        memory.save()
        let again = SubtitleTranslationMemory(directory: directory)
        #expect(again.translation("Hello", into: "ko") == "안녕")
        #expect(again.translation("Hello", into: "ja") == nil)
    }

    @Test func requestsCarryTheCacheKeyOnlyWhereTheServerTakesOne() {
        let responses = ResponsesClient.body(model: "m", instructions: "i", messages: [], tools: [], cacheKey: "k")
        #expect(responses["prompt_cache_key"]?.string == "k")
        #expect(ResponsesClient.body(model: "m", instructions: "i", messages: [], tools: [])["prompt_cache_key"] == nil)
        #expect(ChatCompletionsClient.body(model: "m", instructions: "i", messages: [], tools: [], cacheKey: "k")["prompt_cache_key"]?.string == "k")
        #expect(AgentHTTP.isOpenAI(URL(string: "https://api.openai.com/v1")!))
        #expect(!AgentHTTP.isOpenAI(URL(string: "https://api.deepseek.com/v1")!))
        // One key for a video, another for the next; nothing of the title readable in it.
        let key = SubtitleAITranslation.cacheKey(target: "ko", title: "Film")
        #expect(key == SubtitleAITranslation.cacheKey(target: "ko", title: "Film"))
        #expect(key != SubtitleAITranslation.cacheKey(target: "ko", title: "Other"))
        #expect(!key.contains("Film"))
    }

    @MainActor @Test func translatesAheadOfThePlayheadAsOneConversation() async {
        let cues = (0..<60).map { cue(Double($0) * 3, "Line number \($0) of the film") }
        let model = EchoModel()
        let memory = SubtitleTranslationMemory(directory: nil)
        let translator = LiveSubtitleTranslator(target: "ko", title: "Film", memory: memory,
                                                cues: { from, to in cues.filter { $0.end > from && $0.start < to } },
                                                connect: { (model, "m") })
        translator.lookInterval = 0
        translator.advance(to: 0)
        await settle(translator, model, requests: 2)
        // 60 lines: a batch of 40, then the 20 after it, the second sent after the first in one conversation.
        #expect(model.requests.count == 2)
        #expect(model.requests.map(\.messages.count) == [1, 3])
        #expect(model.requests.allSatisfy { $0.cacheKey == SubtitleAITranslation.cacheKey(target: "ko", title: "Film") })
        #expect(model.requests[0].instructions == model.requests[1].instructions)
        #expect(translator.lines(["Line number 0 of the film", "Line number 59 of the film"]) ==
                ["Line number 0 of the film (ko)", "Line number 59 of the film (ko)"])
        // Played again: everything comes from memory.
        let again = LiveSubtitleTranslator(target: "ko", title: "Film", memory: memory,
                                           cues: { from, to in cues.filter { $0.end > from && $0.start < to } }, connect: { (model, "m") })
        again.lookInterval = 0
        again.advance(to: 0)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(model.requests.count == 2)
    }

    /// A slow model no longer holds every line behind one batch (#9090, #7589): while the first batch is still
    /// out, the next lines go in a second request beside it, and neither asks for the other's lines.
    @MainActor @Test func aSecondBatchGoesBesideASlowFirstOne() async {
        let cues = (0..<60).map { cue(Double($0) * 3, "Line number \($0) of the film") }
        let model = EchoModel()
        model.holds = true
        let translator = LiveSubtitleTranslator(target: "ko", title: "Film", memory: SubtitleTranslationMemory(directory: nil),
                                                cues: { from, to in cues.filter { $0.end > from && $0.start < to } },
                                                connect: { (model, "m") })
        translator.lookInterval = 0
        translator.advance(to: 0)
        for _ in 0..<100 where model.requests.count < 1 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(model.requests.count == 1)
        // The clock ticks on while the first batch is held: the lines after it are asked for at once.
        translator.advance(to: 1_000_000)
        for _ in 0..<100 where model.requests.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(model.requests.count == 2)
        #expect(model.requests[1].messages.count == 1)
        #expect(model.requests[1].messages.first?.text.hasPrefix("1: Line number 40") == true)
        try? await Task.sleep(for: .milliseconds(50))
        model.holds = false
        model.release()
        await settle(translator, model, requests: 2)
        #expect(translator.lines(["Line number 0 of the film", "Line number 59 of the film"]) ==
                ["Line number 0 of the film (ko)", "Line number 59 of the film (ko)"])
    }

    @MainActor @Test func aFewNewLinesWaitUntilTheyAreClose() async {
        // 45 lines: after the first 40, the last 5 are four minutes on and wait; a minute before them they go.
        let cues = (0..<40).map { cue(Double($0) * 3, "Opening line \($0) of the film") } + (0..<5).map { cue(240 + Double($0) * 3, "Closing line \($0) of the film") }
        let model = EchoModel()
        let translator = LiveSubtitleTranslator(target: "ko", title: nil, memory: SubtitleTranslationMemory(directory: nil),
                                                cues: { from, to in cues.filter { $0.end > from && $0.start < to } }, connect: { (model, "m") })
        translator.lookInterval = 0
        translator.advance(to: 0)
        await settle(translator, model, requests: 1)
        // At 1:10 the closing lines are in the lookahead, but nearly three minutes off: they wait.
        translator.advance(to: 70_000_000)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(model.requests.count == 1)
        translator.advance(to: 185_000_000)
        await settle(translator, model, requests: 2)
        #expect(model.requests.count == 2)
        #expect(model.requests.last?.messages.last?.text.hasPrefix("1: Closing line 0") == true)
    }

    @MainActor @Test func aSeekDropsTheBatchAndStartsANewConversation() async {
        let cues = (0..<400).map { cue(Double($0) * 3, "Line \($0) here") }
        let model = EchoModel()
        model.holds = true
        let translator = LiveSubtitleTranslator(target: "ko", title: nil, memory: SubtitleTranslationMemory(directory: nil),
                                                cues: { from, to in cues.filter { $0.end > from && $0.start < to } },
                                                connect: { (model, "m") })
        translator.lookInterval = 0
        translator.advance(to: 0)
        await settle(translator, model, requests: 1)
        #expect(model.requests.count == 1)
        #expect(translator.state == .translating)
        // Jump ten minutes on: the held batch for the start is dropped, the new place asked for at once.
        translator.advance(to: 600_000_000)
        #expect(model.requests.count == 1)
        for _ in 0..<100 where model.requests.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(model.requests.count == 2)
        #expect(model.requests.last?.messages.count == 1)
        #expect(model.requests.last?.messages.first?.text.hasPrefix("1: Line 199 ") == false)
        #expect(model.requests.last?.messages.first?.text.hasPrefix("1: Line 200 ") == true)
        model.holds = false
        model.release()
        await settle(translator, model, requests: 2)
        #expect(translator.lines(["Line 200 here", "Line 0 here"]) == ["Line 200 here (ko)", "Line 0 here"])
    }
}

/// The device's translator, as Apple's Translation stands in it: "<line> [ko]" for each line, and what it was asked.
private final class FakeDevice: SubtitleTranslating, @unchecked Sendable {
    let target = Locale.Language(identifier: "ko")
    let supported: Bool
    private let lock = NSLock()
    private var _requests: [(lines: [String], source: String?)] = []
    var requests: [(lines: [String], source: String?)] { lock.withLock { _requests } }

    init(supported: Bool = true) { self.supported = supported }

    func supports(_ source: Locale.Language) async -> Bool { supported }

    func translate(_ lines: [String], from source: Locale.Language) async throws -> [String] {
        lock.withLock { _requests.append((lines, source.languageCode?.identifier)) }
        return lines.map { "\($0) [ko]" }
    }
}

@MainActor private func settle(_ translator: LiveSubtitleTranslator, _ device: FakeDevice, requests: Int) async {
    for _ in 0..<300 where device.requests.count < requests || translator.state == .translating {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@Suite struct SubtitleDeviceTranslationTests {
    private static let cues = (0..<60).map { cue(Double($0) * 3, "This is line number \($0) of the film") }
    private static func window(_ from: Int64, _ to: Int64) -> [SubtitleDocument.Cue] { cues.filter { $0.end > from && $0.start < to } }

    @MainActor @Test func translatesOnTheDeviceInBatchesAndRemembersApartFromTheModel() async {
        let device = FakeDevice()
        let memory = SubtitleTranslationMemory(directory: nil)
        let translator = LiveSubtitleTranslator(target: "ko", title: "Film", memory: memory, cues: Self.window, device: device)
        #expect(translator.isOnDevice)
        translator.lookInterval = 0
        translator.advance(to: 0)
        await settle(translator, device, requests: 2)
        // A batch of 40, then the other 20 at once: the device has no request cost to wait for.
        #expect(device.requests.map(\.lines.count) == [40, 20])
        // Told the language NaturalLanguage found.
        #expect(device.requests.allSatisfy { $0.source == "en" })
        #expect(translator.lines(["This is line number 0 of the film", "Not a subtitle"]) == ["This is line number 0 of the film [ko]", "Not a subtitle"])
        // Kept beside the model's lines, not as them.
        #expect(memory.translation("This is line number 59 of the film", into: "ko.device") == "This is line number 59 of the film [ko]")
        #expect(memory.translation("This is line number 59 of the film", into: "ko") == nil)
        // Played again: all from memory.
        let again = LiveSubtitleTranslator(target: "ko", title: "Film", memory: memory, cues: Self.window, device: device)
        again.lookInterval = 0
        again.advance(to: 0)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(device.requests.count == 2)
        #expect(again.lines(["This is line number 30 of the film"]) == ["This is line number 30 of the film [ko]"])
    }

    @MainActor @Test func aLanguageTheDeviceCantTranslateSaysSoAndAsksNothing() async {
        let device = FakeDevice(supported: false)
        let translator = LiveSubtitleTranslator(target: "ko", title: nil, memory: SubtitleTranslationMemory(directory: nil), cues: Self.window, device: device)
        translator.lookInterval = 0
        translator.advance(to: 0)
        for _ in 0..<100 where translator.state == .translating || translator.state == .ready { try? await Task.sleep(for: .milliseconds(10)) }
        guard case .failed = translator.state else { Issue.record("state \(translator.state)"); return }
        #expect(device.requests.isEmpty)
        translator.advance(to: 10_000_000)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(device.requests.isEmpty)
    }

    @MainActor @Test func subtitlesAlreadyInTheLanguageAreLeftAlone() async {
        let korean = (0..<30).map { cue(Double($0) * 3, "이것은 영화의 \($0)번째 대사입니다") }
        let device = FakeDevice()
        let translator = LiveSubtitleTranslator(target: "ko", title: nil, memory: SubtitleTranslationMemory(directory: nil),
                                                cues: { from, to in korean.filter { $0.end > from && $0.start < to } }, device: device)
        translator.lookInterval = 0
        translator.advance(to: 0)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(translator.state == .sameLanguage)
        #expect(device.requests.isEmpty)
    }

    @Test func theAssistantTranslatesWhereItIsSetUpUnlessTheDeviceIsChosen() {
        typealias Engine = SubtitleTranslationEngine
        // No choice yet: the assistant when it is set up, else the device.
        #expect(Engine.resolve(chosen: nil, onDevice: true, assistant: true) == .assistant)
        #expect(Engine.resolve(chosen: nil, onDevice: true, assistant: false) == .onDevice)
        #expect(Engine.resolve(chosen: nil, onDevice: false, assistant: false) == nil)
        // A choice wins while it can run here, and falls back when it can't.
        #expect(Engine.resolve(chosen: .onDevice, onDevice: true, assistant: true) == .onDevice)
        #expect(Engine.resolve(chosen: .assistant, onDevice: true, assistant: false) == .onDevice)
        #expect(Engine.resolve(chosen: .onDevice, onDevice: false, assistant: true) == .assistant)
        #expect(SubtitleAITranslation.memoryKey(target: "zh-Hans", onDevice: true) == "zh-Hans.device")
        #expect(SubtitleAITranslation.memoryKey(target: "zh-Hans", onDevice: false) == "zh-Hans")
    }

    @MainActor @Test func linesTheModelLeftOutAreAskedAgainInAFreshConversation() async {
        // The owner's page: six bubbles, one translated, the rest omitted or copied back. The copied line
        // used to count as done and the omitted ones were re-asked after the model's own omission, so the
        // page stayed at one label; now every line ends up translated, in two requests.
        let texts = (0..<6).map { "Bubble line \($0) of the page" }
        let cues = SubtitleAITranslation.cues(texts)
        let model = OmittingModel()
        let translator = LiveSubtitleTranslator(target: "ko", title: nil, memory: SubtitleTranslationMemory(directory: nil),
                                                cues: { _, _ in cues }, connect: { (model, "m") })
        translator.lookInterval = 0
        translator.advance(to: 0)
        for _ in 0..<300 where model.requests.count < 2 || translator.state == .translating {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.requests.count == 2)
        // The retry is a fresh conversation (one message), not a follow-up to the omission.
        #expect(model.requests.map(\.count) == [1, 1])
        #expect(translator.lines(texts) == texts.map { "\($0) (ko)" })
    }
}
