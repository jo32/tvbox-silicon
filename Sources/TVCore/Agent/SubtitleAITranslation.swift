import CryptoKit
import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// Subtitles the assistant's model translates while they play: the player's Subtitles menu › Translate with Assistant,
/// offered once Settings › Assistant is set up. The lines at the playhead go first, a batch at a time and a few
/// minutes ahead; each line shows translated as soon as its answer streams in, and is kept
/// (`SubtitleTranslationMemory`), so the same line is never paid for twice. A seek drops the batch for the old place
/// and starts again at the new one.
///
/// The requests are laid out for the provider's prompt cache. The instructions stay the same for a video. The batches
/// of one stretch of playback form one conversation, so each request repeats the one before word for word and adds
/// only its new lines. On OpenAI and ChatGPT a `prompt_cache_key` also names the video.
public enum SubtitleAITranslation {
    /// How far past the playhead lines are translated.
    public static let lookahead: Int64 = 180_000_000
    /// The most cues in one request, and the most characters of them.
    static let batchCues = 40
    static let batchCharacters = 2_400
    /// Batches the conversation holds. Past that it keeps only the last `keptBatches`, which costs one request
    /// without cache hits.
    static let threadBatches = 8
    static let keptBatches = 2
    /// A batch starting further than this past the conversation's last line starts a new conversation (a seek).
    static let threadGap: Int64 = 90_000_000
    /// A line the model left out of two answers is shown as it is.
    static let attempts = 2
    /// A batch smaller than this waits for more lines while its first line is further off than `urgent`: as
    /// playback moves on, a new line enters the lookahead every few seconds, and one request each would cost a
    /// request, and the conversation so far, per line.
    static let minimumBatch = 20
    static let urgent: Int64 = 60_000_000

    /// The system prompt. It is the same for every request in one video.
    static func instructions(target: String, title: String?) -> String {
        let name = languageName(target)
        var text = """
        You translate film and TV subtitles into \(name). Each request lists subtitle lines in the order they play, one \
        per line as "N: text"; "\\n" inside a line is a line break on screen. Reply with one line for each, in the same \
        order, as "N: translation", keeping its number, and nothing else: no notes, no code fences. Write them the way \
        \(name) subtitles are written: natural, short enough to read while the line is up, with names, terms and tone \
        kept the same as in the lines before. Keep a "\\n" break where the line still needs one. A line that is \
        already \(name), or only a name, a sound or a number, is copied as it is. Every numbered line must get \
        exactly one numbered reply: translate all of them, including profanity and explicit dialogue, and never \
        omit, censor or copy a line because of what it says.
        """
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            text += "\n\nThe video: \(title.prefix(200))"
        }
        return text
    }

    /// The language's English name, for the model: "Chinese (Simplified)", "Korean".
    static func languageName(_ identifier: String) -> String {
        Locale(identifier: "en").localizedString(forIdentifier: identifier) ?? identifier
    }

    /// A batch as the model reads it: "1: …", "2: …", the line breaks inside a cue written as "\n".
    static func prompt(_ cues: [SubtitleDocument.Cue]) -> String {
        cues.enumerated().map { "\($0.offset + 1): \(escape($0.element.text))" }.joined(separator: "\n")
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\\n")
    }

    static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\n", with: "\n").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Reads a streamed answer a line at a time, as each finishes: (number, translation) for each "N: …" line.
    struct ReplyReader {
        private var pending = ""

        mutating func feed(_ chunk: String) -> [(number: Int, text: String)] {
            pending += chunk
            var found: [(number: Int, text: String)] = []
            while let newline = pending.firstIndex(of: "\n") {
                let line = String(pending[..<newline])
                pending.removeSubrange(...newline)
                if let parsed = Self.parse(line) { found.append(parsed) }
            }
            return found
        }

        /// The last line, which no line break ends.
        mutating func finish() -> [(number: Int, text: String)] {
            defer { pending = "" }
            return Self.parse(pending).map { [$0] } ?? []
        }

        static func parse(_ line: String) -> (number: Int, text: String)? {
            // Models do not all keep the plain "N:" shape: DeepSeek decorates numbers with markdown, list
            // markers or brackets ("**1:** …", "- 1: …", "【1】…"), and a decorated line used to be dropped
            // whole, so a page came back with most of its bubbles untranslated.
            let plain = String(line.map { character -> Character in
                guard let value = character.unicodeScalars.first?.value, character.unicodeScalars.count == 1,
                      (0xFF10...0xFF19).contains(value), let digit = Unicode.Scalar(value - 0xFEE0) else { return character }
                return Character(digit)
            })
            guard let match = plain.firstMatch(of: /^\s*(?:[-*•]\s*)?(?:\*\*)?(?:[\[【(（]\s*(\d{1,4})\s*[\]】)）]\s*[:：.)、]?\s*|(\d{1,4})\s*(?:\*\*)?\s*[:：.)、]\s*)(?:\*\*)?\s*(.*)$/),
                  let number = (match.1 ?? match.2).flatMap({ Int(String($0)) }) else { return nil }
            let text = unescape(String(match.3)).trimmingCharacters(in: CharacterSet(charactersIn: "* "))
            return text.isEmpty ? nil : (number, text)
        }
    }

    /// The lines to translate next at `time`: from the first line on screen or still to come that has no translation,
    /// in order, as many as one request takes, up to `lookahead` ahead. A line repeated in the batch goes once.
    static func batch(_ cues: [SubtitleDocument.Cue], at time: Int64, isDone: (String) -> Bool) -> [SubtitleDocument.Cue] {
        var chosen: [SubtitleDocument.Cue] = []
        var seen = Set<String>()
        var characters = 0
        for cue in cues where cue.end > time {
            if cue.start > time + lookahead { break }
            guard !cue.text.isEmpty, !isDone(cue.text), seen.insert(cue.text).inserted else { continue }
            if !chosen.isEmpty, characters + cue.text.count > batchCharacters { break }
            chosen.append(cue)
            characters += cue.text.count
            if chosen.count == batchCues { break }
        }
        return chosen
    }

    /// Whether `batch` should go now (`minimumBatch`): it is big enough, or its first line is close.
    static func isWorthSending(_ batch: [SubtitleDocument.Cue], at time: Int64) -> Bool {
        guard let first = batch.first else { return false }
        return batch.count >= minimumBatch || batch.reduce(0) { $0 + $1.text.count } >= batchCharacters / 2 || first.start <= time + urgent
    }

    /// Whether the lines are already in `target`'s language (Traditional and Simplified Chinese count as one: the
    /// style's script setting converts between them). Nil while there are too few words to tell.
    static func isAlready(_ cues: [SubtitleDocument.Cue], in target: String) -> Bool? {
        language(of: cues).map { $0.languageCode == Locale.Language(identifier: target).languageCode }
    }

    /// Words to translate outside a subtitle (a video page's title and synopsis, #6673) as cues a translator reads
    /// all at once: each starts at 0 and lasts a second.
    public static func cues(_ texts: [String]) -> [SubtitleDocument.Cue] {
        texts.filter { !$0.isEmpty }.map { SubtitleDocument.Cue(start: 0, end: 1_000_000, text: $0) }
    }

    /// The language the words are in, when that is clear; as `language(of:)` reads a subtitle.
    public static func language(ofTexts texts: [String]) -> Locale.Language? { language(of: cues(texts)) }

    /// The language most of the lines are in, when that is clear. Nil while there are too few words to tell.
    static func language(of cues: [SubtitleDocument.Cue]) -> Locale.Language? {
        #if canImport(NaturalLanguage)
        let sample = cues.prefix(80).map(\.text).joined(separator: "\n")
        guard sample.count >= 40 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let (language, probability) = recognizer.languageHypotheses(withMaximum: 1).first, probability >= 0.6,
              language != .undetermined else { return nil }
        return Locale.Language(identifier: language.rawValue)
        #else
        return nil
        #endif
    }

    /// The cache's name for an engine's lines: the model's under the language, the device's beside them
    /// (`zh-Hans.device`), so choosing the other engine translates again rather than showing the first one's lines.
    static func memoryKey(target: String, onDevice: Bool) -> String { onDevice ? target + ".device" : target }

    /// What the menu says when the device has no translation between the two languages.
    static func unsupportedMessage(from source: Locale.Language, to target: String) -> String {
        let locale = Locale(identifier: L10n.resolvedLanguage())
        let sourceName = source.languageCode.flatMap { locale.localizedString(forLanguageCode: $0.identifier) } ?? source.minimalIdentifier
        let targetName = locale.localizedString(forIdentifier: target) ?? target
        return L10n.text("This device can't translate %@ into %@.", sourceName, targetName)
    }

    /// The provider's cache key for a video's requests: the same for each of them, nothing readable in it.
    static func cacheKey(target: String, title: String?) -> String {
        let digest = SHA256.hash(data: Data("\(target)\n\(title ?? "")".utf8))
        return "yingxia-subtitles-" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

/// Who translates subtitles (#3616): the device, with Apple's Translation (iPhone and iPad from iOS 18, Mac from
/// macOS 15; free, private, each language downloaded once when first needed), or the assistant's model.
public enum SubtitleTranslationEngine: String, CaseIterable, Sendable {
    case onDevice, assistant

    /// The engine that translates, given the viewer's choice (nil until they make one) and what runs here. Until
    /// someone chooses, the assistant translates where it is set up and the device everywhere else; a choice that
    /// can't run here falls back to the other.
    public static func resolve(chosen: Self?, onDevice: Bool, assistant: Bool) -> Self? {
        switch chosen {
        case .onDevice? where onDevice: .onDevice
        case .assistant? where assistant: .assistant
        default: assistant ? .assistant : onDevice ? .onDevice : nil
        }
    }
}

/// Lines translated before, by target language and exact words, kept in Caches across launches. A line met again, in
/// this video or another, is not sent to the model again.
///
/// The lines are rows of a SQLite file in `directory` (`Database`), looked up one at a time: a language's lines (up to
/// 40,000) are no longer decoded into memory for the first lookup and written back whole after each batch. Lines looked
/// up or added this session stay in a small table in memory, so the player's lookups while it draws rarely reach the file.
public final class SubtitleTranslationMemory: @unchecked Sendable {
    public static let shared = SubtitleTranslationMemory(directory: URL.cachesDirectory.appending(path: "com.tvbox.yingxia/subtitle-translations"))
    /// Lines kept per language; past it the least recently used go, a fifth of them at a time.
    static let most = 40_000
    /// Lines (and misses) held in memory per language; past it they are dropped and read from the file again.
    static let recentLimit = 2_000

    private let lock = NSLock()
    private let url: URL
    private let temporary: Bool
    /// Only touched under `lock`.
    private var opened = false
    private var file: Database?
    /// Per language: lines looked up or added this session, nil for a line the file doesn't have.
    private var recent: [String: [String: String?]] = [:]
    /// Per language: lines added since the last `save`, and lines found in the file (their last use renewed by `save`).
    private var added: [String: [String: String]] = [:]
    private var touched: [String: Set<String>] = [:]

    /// Nil `directory` keeps it in a temporary file, deleted with the instance (tests).
    public init(directory: URL?) {
        temporary = directory == nil
        url = (directory ?? FileManager.default.temporaryDirectory.appending(path: "subtitle-memory-\(UUID().uuidString)"))
            .appending(path: "translations.sqlite")
    }

    deinit {
        file = nil
        if temporary { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    public func translation(_ text: String, into target: String) -> String? {
        if let known = lock.withLock({ known(text, target) }) { return known }
        let found = (try? database?.read { db in
            try db.query("SELECT translation FROM lines WHERE target = ? AND text = ?", [.text(target), .text(text)]) { $0.string(0) ?? "" }
        })?.first
        return lock.withLock {
            // A line added while the file was read wins.
            if let known = known(text, target) { return known }
            if recent[target, default: [:]].count >= Self.recentLimit { recent[target] = [:] }
            recent[target, default: [:]][text] = .some(found)
            if found != nil { touched[target, default: []].insert(text) }
            return found
        }
    }

    public func remember(_ translation: String, for text: String, into target: String) {
        lock.withLock {
            if recent[target, default: [:]].count >= Self.recentLimit { recent[target] = [:] }
            recent[target, default: [:]][text] = .some(translation)
            added[target, default: [:]][text] = translation
        }
    }

    /// Opens the file ahead of the first lookup, off the main thread.
    public func load(_ target: String) { _ = database }

    /// Writes the lines added since the last save, renews the last use of those found again, and drops the least
    /// recently used of a language past `most`.
    public func save() {
        let (added, touched) = lock.withLock {
            defer { self.added = [:]; self.touched = [:] }
            return (self.added, self.touched)
        }
        guard !added.isEmpty || !touched.isEmpty, let database = self.database else { return }
        let now = Date().timeIntervalSince1970
        try? database.write { db in
            for (target, lines) in added {
                for (text, translation) in lines {
                    try db.execute("INSERT OR REPLACE INTO lines(target, text, translation, used) VALUES (?, ?, ?, ?)",
                                   [.text(target), .text(text), .text(translation), .real(now)])
                }
            }
            for (target, texts) in touched {
                for text in texts { try db.execute("UPDATE lines SET used = ? WHERE target = ? AND text = ?", [.real(now), .text(target), .text(text)]) }
            }
            for target in added.keys {
                let count = try db.scalar("SELECT count(*) FROM lines WHERE target = ?", [.text(target)]) ?? 0
                guard count > Self.most else { continue }
                try db.execute("DELETE FROM lines WHERE target = ? AND text IN (SELECT text FROM lines WHERE target = ? ORDER BY used LIMIT ?)",
                               [.text(target), .text(target), .init(count - Self.most + Self.most / 5)])
            }
        }
    }

    /// How many lines the file keeps for a language, for tests.
    func count(_ target: String) -> Int {
        (try? database?.read { try $0.scalar("SELECT count(*) FROM lines WHERE target = ?", [.text(target)]) ?? 0 }) ?? 0
    }

    /// Called with `lock` held: the line as this session knows it; `.some(nil)` when the file doesn't have it, nil when
    /// it hasn't been looked up.
    private func known(_ text: String, _ target: String) -> String?? {
        if let line = added[target]?[text] { return .some(line) }
        guard let lines = recent[target], let index = lines.index(forKey: text) else { return nil }
        return .some(lines[index].value)
    }

    private var database: Database? {
        lock.withLock {
            if !opened {
                opened = true
                file = Self.open(url)
            }
            return file
        }
    }

    private static func open(_ url: URL) -> Database? {
        let directory = url.deletingLastPathComponent()
        // Until build 82 each language was one JSON file here, read whole: not carried over (they are only a cache).
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasSuffix(".json") {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
        let database = try? Database(url: url, disposable: true, migrations: [Database.Migration(1, sql: """
            CREATE TABLE lines(target TEXT NOT NULL, text TEXT NOT NULL, translation TEXT NOT NULL, used REAL NOT NULL,
                PRIMARY KEY(target, text)) WITHOUT ROWID;
            CREATE INDEX lines_used ON lines(target, used);
            """)])
        _ = try? database?.read { try $0.execute("PRAGMA cache_size = -512") }
        return database
    }
}

/// Translates one subtitle while it plays (`SubtitleAITranslation`). The player tells it where it is (`advance`), in
/// the subtitle's own clock, and draws `lines(_:)` instead of the lines it found.
///
/// Two engines do the translating, through the same batches at the playhead and the same memory: the assistant's
/// model (`connect`), or the device itself (`device`: Apple's Translation, #3616), which needs no account and sends
/// nothing anywhere. The device is told the language the lines are in, as NaturalLanguage reads it, and has no
/// conversation or prompt cache to keep; its lines are kept apart from the model's (`memoryKey`).
@MainActor public final class LiveSubtitleTranslator {
    public enum State: Equatable, Sendable {
        /// Nothing left to translate near the playhead.
        case ready
        case translating
        /// The subtitle is already in the language it would be translated into.
        case sameLanguage
        case failed(String)
    }

    public private(set) var state: State = .ready { didSet { if state != oldValue { stateChanged() } } }
    public var stateChanged: () -> Void = {}
    /// Runs when lines got their translation, for a paused picture to show it.
    public var linesChanged: () -> Void = {}
    public let target: String

    public typealias Connection = (client: any AgentModelClient, model: String)
    private let title: String?
    /// The cues showing or starting between two times, in start order, their text plain as `lines(_:)` gets it.
    private let cues: (Int64, Int64) -> [SubtitleDocument.Cue]
    private let connect: () async throws -> Connection
    /// The device's translator, when it translates instead of the model.
    private let device: (any SubtitleTranslating)?
    private let memory: SubtitleTranslationMemory
    /// The memory's name for this engine's lines in `target`.
    private let memoryKey: String
    private let instructions: String
    private let cacheKey: String
    /// The language the lines are in, once NaturalLanguage has enough of them to tell; the device needs it.
    private var source: Locale.Language?
    /// Whether the device said it translates `source` into `target`.
    private var deviceSupports = false

    private var connection: Connection?
    /// Lines the model was asked for and left out, with how many times.
    private var missed: [String: Int] = [:]
    /// The conversation so far (`threadBatches`), and where its last line starts.
    private var thread: [AgentMessage] = []
    private var threadEnd: Int64?
    /// The batches being translated, by their generation: when each one's first line starts, its last ends, and
    /// the lines it was asked for. The model runs two at once (see `advance`); the device, one.
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var running: [Int: (start: Int64, end: Int64, texts: Set<String>)] = [:]
    /// Lines a running batch was already asked for, so the next batch starts after them instead of asking again.
    private var inFlight: Set<String> = []
    private var generation = 0
    /// Batches the model may run at once. One at a time could not keep up with a slow model (#9090, #7589):
    /// playback overtook the batch, it was dropped, and the next started again at the playhead, so lines kept
    /// arriving after they had played. The second batch covers the lines after the first, in a conversation of
    /// its own; only the prompt-cache thread is given up for it, not the lines.
    static let modelBatches = 2
    /// Falls to one when a request beside another fails: some providers take one at a time.
    private var batchLimit = LiveSubtitleTranslator.modelBatches
    private var lastTime: Int64?
    private var lastLook = Date.distantPast
    /// How often the clock's ticks look for lines to translate.
    var lookInterval: TimeInterval = 0.5
    private var failures = 0
    private var pausedUntil: Date?
    private var checkedLanguage = false

    /// Translates with the assistant's model.
    public convenience init(target: String, title: String?, memory: SubtitleTranslationMemory = .shared,
                            cues: @escaping (Int64, Int64) -> [SubtitleDocument.Cue], connect: @escaping () async throws -> Connection) {
        self.init(target: target, title: title, memory: memory, cues: cues, connect: connect, device: nil)
    }

    /// Translates on the device, with its translator; `target` names the language it translates into.
    public convenience init(target: String, title: String?, memory: SubtitleTranslationMemory = .shared,
                            cues: @escaping (Int64, Int64) -> [SubtitleDocument.Cue], device: any SubtitleTranslating) {
        self.init(target: target, title: title, memory: memory, cues: cues,
                  connect: { throw AgentFailure(.unsupported, "no model") }, device: device)
    }

    private init(target: String, title: String?, memory: SubtitleTranslationMemory, cues: @escaping (Int64, Int64) -> [SubtitleDocument.Cue],
                 connect: @escaping () async throws -> Connection, device: (any SubtitleTranslating)?) {
        self.target = target; self.title = title; self.memory = memory; self.cues = cues; self.connect = connect; self.device = device
        let memoryKey = SubtitleAITranslation.memoryKey(target: target, onDevice: device != nil)
        self.memoryKey = memoryKey
        instructions = SubtitleAITranslation.instructions(target: target, title: title)
        cacheKey = SubtitleAITranslation.cacheKey(target: target, title: title)
        Task.detached(priority: .utility) { memory.load(memoryKey) }
    }

    /// Whether the device translates, rather than the assistant's model.
    public var isOnDevice: Bool { device != nil }

    /// The lines to draw: each translated when it has been, else as it was.
    public func lines(_ originals: [String]) -> [String] {
        originals.map { memory.translation($0, into: memoryKey) ?? $0 }
    }

    /// Where playback is now, in microseconds of the subtitle's clock. Starts the next batch when none is running.
    public func advance(to time: Int64) {
        lastTime = time
        for (id, batch) in running where time > batch.end || time + SubtitleAITranslation.lookahead < batch.start {
            // A seek, or playback overtook the batch: its lines are no longer the ones coming up. What already arrived stays.
            Diagnostics.shared.record(.info, "subtitles", "ai translate dropped batch at=\(time / 1_000_000)s")
            cancel(id)
        }
        guard tasks.count < (isOnDevice ? 1 : batchLimit), state != .sameLanguage,
              Date() >= pausedUntil ?? .distantPast,
              Date().timeIntervalSince(lastLook) >= lookInterval else { return }
        lastLook = Date()
        let window = cues(time, time + SubtitleAITranslation.lookahead)
        if !checkedLanguage, let language = SubtitleAITranslation.language(of: window) {
            checkedLanguage = true
            source = language
            if language.languageCode == Locale.Language(identifier: target).languageCode { state = .sameLanguage; return }
        }
        // The device translates from a language it is told, so it waits until there are words enough to tell.
        if isOnDevice, source == nil { return }
        let batch = SubtitleAITranslation.batch(window, at: time) { [memory, memoryKey, missed, inFlight] text in
            memory.translation(text, into: memoryKey) != nil || inFlight.contains(text)
                || missed[text, default: 0] >= SubtitleAITranslation.attempts
        }
        // The device costs nothing per request: whatever is new goes at once.
        guard isOnDevice ? !batch.isEmpty : SubtitleAITranslation.isWorthSending(batch, at: time) else {
            if state == .translating, tasks.isEmpty { state = .ready }
            return
        }
        start(batch)
    }

    /// Stops for good: the subtitle or the choice changed.
    public func stop() {
        cancel()
        saveMemory()
    }

    /// Writes the cache off the main thread: a full language is a few megabytes of JSON.
    private func saveMemory() {
        Task.detached(priority: .utility) { [memory] in memory.save() }
    }

    private func cancel() {
        for task in tasks.values { task.cancel() }
        tasks = [:]
        running = [:]
        inFlight = []
        generation += 1
        if state == .translating { state = .ready }
    }

    /// Drops one batch (a seek, or playback overtook it); the others carry on.
    private func cancel(_ id: Int) {
        tasks[id]?.cancel()
        tasks[id] = nil
        if let batch = running[id] { inFlight.subtract(batch.texts) }
        running[id] = nil
        if state == .translating, tasks.isEmpty { state = .ready }
    }

    /// Whether a batch is still the one running under `generation` (not dropped, not superseded by `stop`).
    private func isLive(_ generation: Int) -> Bool { tasks[generation] != nil }

    private func start(_ batch: [SubtitleDocument.Cue]) {
        let first = batch[0].start
        generation += 1
        let generation = generation
        running[generation] = (first, batch.map(\.end).max() ?? first, Set(batch.map(\.text)))
        inFlight.formUnion(batch.map(\.text))
        state = .translating
        if let device, let source {
            tasks[generation] = Task { [weak self] in await self?.run(batch, on: device, from: source, generation: generation) }
            return
        }
        // Beside a batch already running, this one starts a conversation of its own: the thread belongs to the
        // batch ahead of it, and waiting for that thread was what left the lines behind (#9090, #7589).
        let beside = !tasks.isEmpty
        if beside {
            let messages = [AgentMessage(role: .user, text: SubtitleAITranslation.prompt(batch))]
            tasks[generation] = Task { [weak self] in await self?.run(batch, messages: messages, generation: generation) }
            return
        }
        // Another stretch of playback (a seek): a new conversation, whose only cached part is the instructions.
        if let threadEnd, first >= threadEnd - 2_000_000, first <= threadEnd + SubtitleAITranslation.threadGap {} else { thread = []; threadEnd = nil }
        if thread.count >= SubtitleAITranslation.threadBatches * 2 { thread = Array(thread.suffix(SubtitleAITranslation.keptBatches * 2)) }
        let messages = thread + [AgentMessage(role: .user, text: SubtitleAITranslation.prompt(batch))]
        tasks[generation] = Task { [weak self] in await self?.run(batch, messages: messages, generation: generation) }
    }

    private func run(_ batch: [SubtitleDocument.Cue], messages: [AgentMessage], generation: Int) async {
        let started = Date()
        var reader = SubtitleAITranslation.ReplyReader()
        var reply = ""
        var translated = 0
        do {
            let connection = try await connected()
            let stream = connection.client.stream(model: connection.model, instructions: instructions, messages: messages, tools: [], cacheKey: cacheKey)
            for try await event in stream {
                guard case .text(let words) = event else { continue }
                reply += words
                translated += apply(reader.feed(words), to: batch)
            }
            translated += apply(reader.finish(), to: batch)
            guard isLive(generation) else { return }
            // The conversation the next batch continues is the furthest one finished; a batch beside another
            // that ends earlier does not pull it back.
            if let end = batch.map(\.start).max(), end >= threadEnd ?? .min {
                thread = messages + [AgentMessage(role: .assistant, text: reply)]
                threadEnd = end
            }
            failures = 0
            for cue in batch where memory.translation(cue.text, into: memoryKey) == nil { missed[cue.text, default: 0] += 1 }
            // Lines the model left out are asked again in a fresh conversation, not after its own omission:
            // in the same thread it tends to repeat the omission (and to keep the old numbering, which no
            // longer matches the renumbered retry), so the lines stayed untranslated for good.
            if batch.contains(where: { memory.translation($0.text, into: memoryKey) == nil }),
               threadEnd == batch.map(\.start).max() {
                thread = []
                threadEnd = nil
            }
            Diagnostics.shared.record(.info, "subtitles", "ai translate batch lines=\(batch.count) translated=\(translated) turns=\(messages.count) \(String(format: "%.1fs", Date().timeIntervalSince(started)))")
        } catch {
            guard isLive(generation), !(error is CancellationError), !Task.isCancelled else { return }
            let failure = error as? AgentFailure ?? AgentFailures.failure(error)
            if failure.kind == .cancelled { return }
            // Signing in, a plan's limit or a missing model won't fix itself in a minute; a network or server failure may.
            let lasting: Set<AgentFailure.Kind> = [.notSignedIn, .unauthorized, .usageLimit, .unsupported]
            if !lasting.contains(failure.kind), tasks.count > 1 {
                // The other batch goes on, and from here on they go one at a time: not a failure to show or to count.
                batchLimit = 1
                Diagnostics.shared.record(.warning, "subtitles", "ai translate one batch at a time after kind=\(failure.kind.rawValue)")
                return finish(generation)
            }
            failures += 1
            let until = lasting.contains(failure.kind) || failures >= 3 ? Date.distantFuture : Date().addingTimeInterval(20)
            pausedUntil = max(pausedUntil ?? .distantPast, until)
            Diagnostics.shared.record(.warning, "subtitles", "ai translate failed kind=\(failure.kind.rawValue) code=\(failure.code ?? "-") failures=\(failures)")
            state = .failed(failure.message)
        }
        finish(generation)
    }

    /// A batch on the device: its lines in one request, in the language NaturalLanguage found. The first asks whether
    /// the device translates that language at all; Translation itself asks to download a language it lacks.
    private func run(_ batch: [SubtitleDocument.Cue], on device: any SubtitleTranslating, from source: Locale.Language, generation: Int) async {
        let started = Date()
        do {
            if !deviceSupports {
                guard await device.supports(source) else {
                    guard isLive(generation) else { return }
                    pausedUntil = .distantFuture
                    Diagnostics.shared.record(.warning, "subtitles", "device translate unsupported from=\(source.minimalIdentifier) to=\(target)")
                    state = .failed(SubtitleAITranslation.unsupportedMessage(from: source, to: target))
                    return finish(generation)
                }
                deviceSupports = true
            }
            let words = try await device.translate(batch.map(\.text), from: source)
            // Lines that arrive after a seek are still right: they are kept, as the model's are.
            var translated = 0
            for (cue, line) in zip(batch, words) {
                let text = SubtitleAITranslation.unescape(line)
                guard !text.isEmpty else { continue }
                memory.remember(text, for: cue.text, into: memoryKey)
                translated += 1
            }
            if translated > 0 { linesChanged() }
            guard isLive(generation) else { return }
            failures = 0
            for cue in batch where memory.translation(cue.text, into: memoryKey) == nil { missed[cue.text, default: 0] += 1 }
            Diagnostics.shared.record(.info, "subtitles", "device translate batch lines=\(batch.count) translated=\(translated) from=\(source.minimalIdentifier) \(String(format: "%.1fs", Date().timeIntervalSince(started)))")
        } catch {
            guard isLive(generation), !(error is CancellationError), !Task.isCancelled else { return }
            // A language download declined, or one the device can't get: asking again for every batch would only
            // bring the same prompt back. Turning the translation off and on tries again.
            failures += 1
            pausedUntil = .distantFuture
            Diagnostics.shared.record(.warning, "subtitles", "device translate failed from=\(source.minimalIdentifier) error=\(String(describing: type(of: error)))")
            state = .failed(L10n.text("Couldn't translate on this device: %@", error.localizedDescription))
        }
        finish(generation)
    }

    /// After a batch: keeps what it learned and looks for the next one.
    private func finish(_ generation: Int) {
        guard isLive(generation) else { return }
        saveMemory()
        tasks[generation] = nil
        if let batch = running[generation] { inFlight.subtract(batch.texts) }
        running[generation] = nil
        if state == .translating, tasks.isEmpty { state = .ready }
        if let lastTime { lastLook = .distantPast; advance(to: lastTime) }
    }

    private func connected() async throws -> Connection {
        if let connection { return connection }
        let made = try await connect()
        connection = made
        return made
    }

    /// Keeps the answers that name a line of the batch. Returns how many.
    private func apply(_ answers: [(number: Int, text: String)], to batch: [SubtitleDocument.Cue]) -> Int {
        var count = 0
        for answer in answers where batch.indices.contains(answer.number - 1) {
            // A line copied back as it was is asked again once, like one the model left out. A short one is taken as it
            // is: a name, a sound or a number, which the instructions say to copy, and which nearly every batch has.
            let original = batch[answer.number - 1].text
            guard answer.text != original.trimmingCharacters(in: .whitespacesAndNewlines) || answer.text.count <= 12
                    || missed[original, default: 0] > 0 else { continue }
            memory.remember(answer.text, for: batch[answer.number - 1].text, into: memoryKey)
            count += 1
        }
        if count > 0 { linesChanged() }
        return count
    }
}
