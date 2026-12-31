import AVFoundation
import CryptoKit
import SwiftUI
import TVCore
#if os(iOS)
import MediaPlayer
import UIKit
#endif

// Read Aloud in the novel reader (Docs/novel-read-aloud.md): the chapter is cut into sentences
// (`NovelSpeechText`), each spoken by Kokoro on the device (or the system voice on Apple TV and until Kokoro is
// downloaded), played back to back through one audio engine while the next ones are made ahead, and the sentence being
// read is highlighted on the page, which turns with it. What was made is kept for the book being read, so going back
// a few sentences or reopening the chapter plays at once; another book's sounds are cleared when a new book starts.

/// One sentence of a chapter as it is read aloud.
struct NovelUtterance: Hashable, Sendable {
    let chapter: Int
    /// Its place among the chapter's sentences.
    let index: Int
    /// Where it is in the chapter's set text (`NovelTypeStyle.text`): what is highlighted.
    let range: NSRange
    let text: String
    /// The chapter's heading, read before its first sentence.
    var heading = false
}

enum NovelSpeechScript {
    /// The chapter's sentences in reading order: the heading, then the paragraphs', with places in the set text.
    static func utterances(_ content: NovelContent, chapter: Int) -> [NovelUtterance] {
        let body = NovelTypeStyle.paragraphs(content).joined(separator: "\n")
        let decoration = NovelTypeStyle.length(content) - (body as NSString).length
        var result: [NovelUtterance] = []
        let opening = NovelTypeStyle.opening(content.title)
        let kicker = opening.kicker.map { ($0 as NSString).length + 1 } ?? 0
        let spokenTitle = [opening.kicker, opening.title].compactMap { $0 }.joined(separator: "，")
        if spokenTitle.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) {
            // The set text starts with an empty line, then the kicker's line and the title's.
            result.append(NovelUtterance(chapter: chapter, index: 0, range: NSRange(location: 1, length: kicker + (opening.title as NSString).length),
                                         text: spokenTitle + "。", heading: true))
        }
        for sentence in NovelSpeechText.sentences(in: body) {
            result.append(NovelUtterance(chapter: chapter, index: result.count,
                                         range: NSRange(location: decoration + sentence.range.location, length: sentence.range.length), text: sentence.text))
        }
        return result
    }
}

/// A voice to read with: one of Kokoro's (its speaker index), the system's, or the viewer's own speech service (#8192).
enum NovelVoice: Hashable, Identifiable {
    case kokoro(Int)
    case system
    /// One of the system's installed voices, by its identifier (#10311): on Apple TV, where Kokoro can't
    /// run, these are the voices there are to choose from.
    case systemVoice(String)
    case ai

    static let defaultKokoro = NovelVoice.kokoro(Kokoro.speakers.firstIndex(of: "zf_001") ?? 3)

    var id: String {
        switch self {
        case .kokoro(let speaker): "kokoro:" + (Kokoro.speakers.indices.contains(speaker) ? Kokoro.speakers[speaker] : "\(speaker)")
        case .system: "system"
        case .systemVoice(let identifier): "system:" + identifier
        case .ai: "ai"
        }
    }

    init?(id: String) {
        if id == "system" { self = .system; return }
        if id.hasPrefix("system:") { self = .systemVoice(String(id.dropFirst("system:".count))); return }
        if id == "ai" { self = .ai; return }
        guard id.hasPrefix("kokoro:"), Kokoro.isAvailable else { return nil }
        let name = String(id.dropFirst("kokoro:".count))
        guard let index = Kokoro.speakers.firstIndex(of: name) else { return nil }
        self = .kokoro(index)
    }

    var isKokoro: Bool { if case .kokoro = self { true } else { false } }

    /// "Female 3", "Male 12", "English · Maple", "System Voice", or "AI Voice".
    @MainActor var title: String {
        switch self {
        case .system: return L10n.text("System Voice")
        case .systemVoice(let identifier):
            return SystemVoices.shared.name(of: identifier) ?? L10n.text("System Voice")
        case .ai: return L10n.text("AI Voice")
        case .kokoro(let speaker):
            guard Kokoro.speakers.indices.contains(speaker) else { return "\(speaker)" }
            let name = Kokoro.speakers[speaker]
            if name.hasPrefix("zf_") { return L10n.text("Female %lld", Int64(Self.number(of: speaker, prefix: "zf_"))) }
            if name.hasPrefix("zm_") { return L10n.text("Male %lld", Int64(Self.number(of: speaker, prefix: "zm_"))) }
            let english = name.split(separator: "_").last.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? name
            return L10n.text("English · %@", english)
        }
    }

    /// The voice's place among the voices of its kind, from 1.
    private static func number(of speaker: Int, prefix: String) -> Int {
        (Kokoro.speakers[..<speaker].filter { $0.hasPrefix(prefix) }.count) + 1
    }

    static var kokoroWomen: [NovelVoice] { Kokoro.speakers.indices.filter { Kokoro.speakers[$0].hasPrefix("zf_") }.map(NovelVoice.kokoro) }
    static var kokoroMen: [NovelVoice] { Kokoro.speakers.indices.filter { Kokoro.speakers[$0].hasPrefix("zm_") }.map(NovelVoice.kokoro) }
    static var kokoroEnglish: [NovelVoice] { Kokoro.speakers.indices.filter { !Kokoro.speakers[$0].hasPrefix("z") }.map(NovelVoice.kokoro) }

    /// The system's installed Chinese voices, then its English ones, by name (#10311), without its joke voices (Bells,
    /// Bubbles). Empty until they were listed.
    @MainActor static var systemVoices: [NovelVoice] { SystemVoices.shared.all.map { .systemVoice($0.id) } }
    /// The system voice that reads while Kokoro can't (the screen is locked, or memory is short): for one of its men an
    /// installed Chinese man's voice, the best one, where there is one. The system's own choice is a woman's, so a book
    /// set to a man's voice went on in a woman's with the screen off (#10605).
    @MainActor var standIn: NovelVoice {
        guard case .kokoro(let speaker) = self, Kokoro.speakers.indices.contains(speaker), Kokoro.speakers[speaker].hasPrefix("zm_") else { return .system }
        return SystemVoices.shared.all.filter(\.isChineseMan).max { $0.quality < $1.quality }.map { .systemVoice($0.id) } ?? .system
    }
}

/// The system's installed voices, with what the app shows of them. Every question about a voice, even its name, waits for
/// the system's speech service, which answers nothing for seconds while it starts to read: the voice list asked for each
/// row's name as it drew, and the system stopped the app (#10960). They are asked for once, in the background, and again
/// when they change.
@MainActor @Observable final class SystemVoices {
    struct Voice: Sendable {
        let id: String, name: String, isChineseMan: Bool, quality: Int
    }
    static let shared = SystemVoices()
    private(set) var all: [Voice] = []

    private init() {
        NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SystemVoices.shared.list() }
        }
        list()
    }

    func name(of id: String) -> String? { all.first { $0.id == id }?.name }

    private func list() {
        Task {
            all = await Task.detached(priority: .userInitiated) {
                let voices = AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
                return ["zh", "en"].flatMap { language in
                    voices.filter { $0.language.hasPrefix(language) }
                        .map { Voice(id: $0.identifier, name: $0.name, isChineseMan: $0.language == "zh-CN" && $0.gender == .male, quality: $0.quality.rawValue) }
                        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                }
            }.value
        }
    }
}

/// A voice's sample in the voice list (#6424): a sentence of a book in that voice, kept with the book's sounds (so a
/// new book clears them like the rest, `NovelSpeechCache.prune`). The system voice's is made each time.
private enum NovelVoiceSample {
    static let chinese = "你好，我会用这个声音为你朗读。夜深了，窗外下起了小雨。"
    static let english = "Hello, this is the voice that will read your book to you."

    static func text(for voice: NovelVoice) -> String {
        if case .kokoro(let speaker) = voice, Kokoro.speakers.indices.contains(speaker), !Kokoro.speakers[speaker].hasPrefix("z") { return english }
        return chinese
    }

    static func samples(for voice: NovelVoice) async throws -> [Float] {
        let file = NovelSpeechCache.root.appending(path: "samples/" + voice.id.replacingOccurrences(of: ":", with: "-") + ".pcm")
        if voice.isKokoro, let kept = await Task.detached(priority: .userInitiated, operation: { NovelSpeechCache.read(file) }).value, !kept.isEmpty {
            return kept
        }
        let made = NovelReadAloud.trimmed(try await NovelSpeechMaker.shared.audio(text(for: voice), voice: voice))
        guard !made.isEmpty else { throw KokoroError.load }
        if voice.isKokoro { Task.detached(priority: .utility) { NovelSpeechCache.write(made, to: file) } }
        return made
    }
}

/// When reading stops by itself.
enum NovelSleepTimer: Hashable {
    case minutes(Int)
    /// Once this many chapters have been read to their end, the one being read included (#11221).
    case chapters(Int)

    static let endOfChapter = chapters(1)
    /// The choices of the audiobook and music timers.
    @MainActor static let choices: [NovelSleepTimer] = SleepTimer.durations.map { .minutes($0) } + [.endOfChapter] + SleepTimer.itemCounts.map { .chapters($0) }

    @MainActor var title: String {
        switch self {
        case .minutes(let minutes): SleepTimer.label(minutes: minutes)
        case .chapters(1): L10n.text("End of Chapter")
        case .chapters(let count): L10n.text("After %d Chapters", count)
        }
    }
}

/// Sounds made for the book being read, as 16-bit samples at 24 kHz, one file per sentence keyed by its words and
/// the voice. Only one book's are kept: starting another book clears the rest, and the book's own stop at 400 MB
/// (the oldest go first). Everything is in Caches, which the system may also clear.
enum NovelSpeechCache {
    static var root: URL { URL.cachesDirectory.appending(path: "NovelReadAloud", directoryHint: .isDirectory) }
    private static let limit: Int64 = 400 << 20

    static func folder(book: String, voice: NovelVoice) -> URL {
        // The AI voice's sounds belong to the service, model and voice set up when they were made: another set-up reads anew.
        let service = voice == .ai ? NovelAISpeechSettings.stored.map { "-" + digest("\($0.provider.rawValue)|\($0.endpoint)|\($0.model)|\($0.voice)").prefix(12) } ?? "" : ""
        return root.appending(path: digest(book).prefix(20) + "/" + voice.id.replacingOccurrences(of: ":", with: "-") + service, directoryHint: .isDirectory)
    }

    static func file(_ text: String, in folder: URL) -> URL { folder.appending(path: digest(text).prefix(32) + ".pcm") }

    static func read(_ url: URL) -> [Float]? {
        guard let data = try? Data(contentsOf: url), data.count >= 2 else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map { Float(Int16(littleEndian: $0)) / 32767 } }
    }

    static func write(_ samples: [Float], to url: URL) {
        let pcm = samples.map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }
        let data = pcm.withUnsafeBytes { Data($0) }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// Clears every book's sounds but `book`'s, then the book's own oldest past the limit.
    static func prune(keeping book: String) {
        let manager = FileManager.default
        let kept = String(digest(book).prefix(20))
        for folder in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where folder.lastPathComponent != kept {
            try? manager.removeItem(at: folder)
        }
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = manager.enumerator(at: root.appending(path: kept), includingPropertiesForKeys: keys) else { return }
        var entries: [(url: URL, size: Int64, date: Date)] = []
        for case let url as URL in files {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), let size = values.fileSize else { continue }
            entries.append((url, Int64(size), values.contentModificationDate ?? .distantPast))
        }
        var total = entries.reduce(0) { $0 + $1.size }
        for entry in entries.sorted(by: { $0.date < $1.date }) where total > limit {
            try? manager.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    static func size() -> Int64 {
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    static func removeAll() { try? FileManager.default.removeItem(at: root) }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Whether Kokoro may use the GPU now: on iOS only while the app is active, since iOS refuses GPU work from an app in
/// the background (Metal fails, and MLX's default handler then stopped the app: 12-12). Always on the Mac.
@MainActor func readAloudMayUseGPU() -> Bool {
    #if os(iOS)
    UIApplication.shared.applicationState == .active
    #else
    true
    #endif
}

/// Makes a sentence's sound: Kokoro's model, loaded once and dropped a while after reading stops, or the system's
/// synthesizer, written to samples rather than spoken so both play the same way.
private actor NovelSpeechMaker {
    static let shared = NovelSpeechMaker()
    private var kokoro: (any KokoroSpeaking)?
    private var unload: Task<Void, Never>?

    /// Mono samples at `Kokoro.sampleRate`.
    func audio(_ text: String, voice: NovelVoice) async throws -> [Float] {
        unload?.cancel(); unload = nil
        switch voice {
        case .kokoro(let speaker):
            // Never on the GPU from the background (iOS refuses it; loading the voice there stopped the app, 12-12):
            // the caller reads with the system voice meanwhile (`NovelReadAloud.sound(for:)`).
            guard await readAloudMayUseGPU() || !Kokoro.usesGPU else { throw NovelSpeechMaker.Background() }
            if kokoro == nil {
                guard let folder = KokoroModel.installed else { throw KokoroError.missingModel }
                // On the CPU, two to four threads: enough to stay well ahead of the voice without heating the phone.
                let threads = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
                let start = ContinuousClock.now
                let loaded: any KokoroSpeaking
                do {
                    loaded = try Kokoro.loadVoice(folder: folder, threads: threads)
                } catch {
                    throw await Self.failure(error)
                }
                kokoro = loaded
                Diagnostics.shared.record(.debug, "readaloud", "Kokoro loaded in \((ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds]))) on the \(loaded.summary)")
            }
            guard let kokoro else { throw KokoroError.load }
            do {
                return try kokoro.speak(text, speaker: speaker, speed: 1) ?? []
            } catch {
                // An MLX error (thrown since 12-13, no longer fatal). The model may be in a bad state: load it again next time.
                self.kokoro = nil
                throw await Self.failure(error)
            }
        case .system:
            return try await SystemSpeech.audio(text)
        case .systemVoice(let identifier):
            return try await SystemSpeech.audio(text, voiceIdentifier: identifier)
        case .ai:
            // The viewer's own service (#8192): one request per sentence, decoded to the same 24 kHz samples so the
            // player, cache and highlighting don't change. A missing key is checked before the request is built.
            guard let config = NovelAISpeechSettings.config, config.isComplete else {
                throw NovelAISpeechError(.missingConfiguration, L10n.text("Set up AI Voice in the voice picker first."))
            }
            do {
                return try await NovelAISpeechClient.shared.audio(for: text, config: config)
            } catch let error as NovelAISpeechError where error.kind == .network || error.kind == .server {
                // A dropped connection or a busy moment shouldn't end the reading: one more try after a pause.
                try await Task.sleep(for: .seconds(1.5))
                return try await NovelAISpeechClient.shared.audio(for: text, config: config)
            }
        }
    }

    /// Thrown when the GPU voice can't run because the app isn't in front.
    struct Background: Error {}

    /// What a failed load or sentence is reported as: `Background` when the app went to the background meanwhile (the
    /// GPU was refused), else the voice failed.
    private static func failure(_ error: Error) async -> Error {
        if Kokoro.usesGPU, await !readAloudMayUseGPU() {
            Diagnostics.shared.record(.debug, "readaloud", "Kokoro stopped: the app went to the background (\(Diagnostics.describe(error)))")
            return Background()
        }
        Diagnostics.shared.record(.warning, "readaloud", "Kokoro failed: \(Diagnostics.describe(error))")
        return error is KokoroError ? error : KokoroError.load
    }

    /// Frees the model's memory a minute after reading stops (or at once, on a memory warning). While reading goes on
    /// it stays: every sentence made cancels this, and it is only asked for on pause and stop.
    func release(after seconds: Double) {
        unload?.cancel()
        unload = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            kokoro = nil
        }
    }
}

/// The system's voice for Chinese, written to samples at 24 kHz.
enum SystemSpeech {
    @MainActor private static let endings = Endings()
    @MainActor private static let synthesizer: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = endings
        return synthesizer
    }()

    /// A voice handed from the background to the main thread; nothing else holds it.
    private struct Found: @unchecked Sendable { let voice: AVSpeechSynthesisVoice? }

    static func audio(_ text: String, voiceIdentifier: String? = nil) async throws -> [Float] {
        let collector = Collector()
        return try await withCheckedThrowingContinuation { continuation in
            collector.continuation = continuation
            Task { @MainActor in
                // Finding the voice waits for the speech service (`SystemVoices`).
                let found = await Task.detached(priority: .userInitiated) {
                    Found(voice: voiceIdentifier.flatMap { AVSpeechSynthesisVoice(identifier: $0) } ?? AVSpeechSynthesisVoice(language: "zh-CN"))
                }.value
                let utterance = AVSpeechUtterance(string: text)
                utterance.voice = found.voice
                endings.add(collector, for: utterance)
                synthesizer.write(utterance) { buffer in collector.take(buffer) }
                // A voice that never answers (no Chinese voice installed) must not hold reading forever.
                try? await Task.sleep(for: .seconds(15))
                collector.finish(error: KokoroError.unavailable)
                endings.remove(utterance)
            }
        }
    }

    /// Ends a sentence when the synthesizer says it is done, which comes after its last sound. An empty buffer was the
    /// only sign before, and macOS 27 ends with a one-frame buffer instead: every sentence then waited out the 15
    /// seconds, and reading stopped to prepare after each one (#8110).
    private final class Endings: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var collectors: [ObjectIdentifier: Collector] = [:]

        func add(_ collector: Collector, for utterance: AVSpeechUtterance) {
            lock.withLock { collectors[ObjectIdentifier(utterance)] = collector }
        }
        @discardableResult func remove(_ utterance: AVSpeechUtterance) -> Collector? {
            lock.withLock { collectors.removeValue(forKey: ObjectIdentifier(utterance)) }
        }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            remove(utterance)?.finish(error: nil)
        }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            remove(utterance)?.finish(error: KokoroError.unavailable)
        }
    }

    private final class Collector: @unchecked Sendable {
        var continuation: CheckedContinuation<[Float], Error>?
        private var samples: [Float] = []
        private var converter: AVAudioConverter?
        private let lock = NSLock()
        private let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Kokoro.sampleRate), channels: 1, interleaved: false)!

        func take(_ buffer: AVAudioBuffer) {
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            guard pcm.frameLength > 0 else { finish(error: nil); return }
            lock.lock(); defer { lock.unlock() }
            if converter == nil || converter?.inputFormat != pcm.format { converter = AVAudioConverter(from: pcm.format, to: output) }
            guard let converter else { return }
            let capacity = AVAudioFrameCount(Double(pcm.frameLength) * output.sampleRate / pcm.format.sampleRate) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
            var given = false
            converter.convert(to: converted, error: nil) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true
                status.pointee = .haveData
                return pcm
            }
            if let channel = converted.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
            }
        }

        func finish(error: Error?) {
            lock.lock()
            let continuation = continuation
            self.continuation = nil
            let samples = samples
            lock.unlock()
            if let error, samples.isEmpty { continuation?.resume(throwing: error) } else { continuation?.resume(returning: samples) }
        }
    }
}

/// Read Aloud: one reading at a time, for the reader open now.
@MainActor @Observable final class NovelReadAloud {
    static let shared = NovelReadAloud()

    enum Phase: Equatable { case idle, starting, playing, paused, buffering }

    private(set) var phase: Phase = .idle
    /// The sentence being read (or about to be, while buffering): the one highlighted.
    private(set) var current: NovelUtterance?
    /// How long `current` plays, in seconds at normal speed, and when it started; for turning a page in the middle
    /// of a sentence that runs over it.
    private(set) var currentDuration: Double = 0
    private(set) var currentStarted = Date()
    /// Why reading stopped by itself, until reading starts again.
    private(set) var failure: String?
    /// Kokoro couldn't load or speak during this reading (#7007: the phone was out of memory), so the system voice reads
    /// the rest of it. Starting or resuming, or picking a voice, tries Kokoro again.
    private(set) var kokoroFailed = false
    /// A reading asked for before the voice was downloaded: it starts once the download finishes.
    private(set) var waitsForModel = false
    var sleepTimer: NovelSleepTimer?
    /// When the timer stops reading, once it is counting. Nil while reading hasn't started (or is paused):
    /// the minutes are spent reading, not waiting for the voice or for the listener to come back.
    private(set) var sleepDeadline: Date?
    /// Minutes still to read when the timer isn't counting yet, or was paused part-way through.
    @ObservationIgnored private var sleepRemaining: TimeInterval?

    var voice: NovelVoice {
        didSet {
            guard voice != oldValue, !restoringBook else { return }
            UserDefaults.standard.set(voice.id, forKey: Self.voiceKey)
            kokoroFailed = false
            rememberForBook()
            // The sentence being read again in the new voice.
            if isActive, let current { restart(at: Cursor(chapter: current.chapter, index: current.index)) }
        }
    }
    /// 0.5–2.5, applied while playing (the sounds are made at normal speed, so the cache holds for every speed).
    var rate: Double {
        didSet {
            madeOutput?.rate = Float(rate)
            previewOutput?.rate = Float(rate)
            guard !restoringBook else { return }
            UserDefaults.standard.set(rate, forKey: Self.rateKey)
            rememberForBook()
            updateNowPlaying()
        }
    }
    /// The book `voice` and `rate` belong to (#6825): each book keeps its own (`NovelReadAloudMemory`), and the panel
    /// shows a book's as soon as it opens. The keys above hold the ones chosen last, for a book never read aloud.
    @ObservationIgnored private var settingsBook: String?
    /// Set while a book's own voice and speed are put back: that is no choice to keep or to restart reading for.
    @ObservationIgnored private var restoringBook = false
    /// The voice whose sample plays (or is being made) in the voice list (#6424).
    private(set) var previewing: NovelVoice?
    private(set) var previewLoading = false
    @ObservationIgnored private var previewOutput: NovelSpeechOutput?
    @ObservationIgnored private var previewRun = 0

    @ObservationIgnored private(set) weak var reader: NovelReaderModel?
    /// The book read on after its reader was closed (#10124), held here as the reader no longer does. Nil while its reader
    /// is open: a book closed without asking for this stops, as ever.
    private(set) var kept: NovelReaderModel?
    /// The kept book on its way back into its reader (`NovelListeningHost`).
    var reopening: NovelReading?
    /// Why the kept book stopped by itself.
    var keptFailure: String?
    /// The cover in the bar, which the reader grows out of.
    @ObservationIgnored let barCover = CoverZoom()
    /// The audio engine, made the first time something is read (#6746). Made with the reader at launch, where Now
    /// Playing's state asks `isActive`, its engine's output started the audio session with the app's default category,
    /// which doesn't mix: opening Yingxia stopped the music another app was playing.
    @ObservationIgnored private var madeOutput: NovelSpeechOutput?
    private var output: NovelSpeechOutput {
        if let madeOutput { return madeOutput }
        let made = NovelSpeechOutput()
        made.rate = Float(rate)
        madeOutput = made
        return made
    }
    @ObservationIgnored private var generation = 0
    /// Bumped by every start, skip, restart and stop: a start or skip still loading its chapter when a newer one
    /// (or a stop) comes along must not begin reading once the load lands.
    @ObservationIgnored private var startGeneration = 0
    @ObservationIgnored private var producer: Task<Void, Never>?
    @ObservationIgnored private var scheduled: [(utterance: NovelUtterance, seconds: Double)] = []
    @ObservationIgnored private var wake: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var chapters: [Int: [NovelUtterance]] = [:]
    @ObservationIgnored private var pending: (reader: NovelReaderModel, chapter: Int, location: Int, containing: Bool)?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Reading was playing when an interruption (a call, another app's voice) took the sound, so it may play again
    /// when the system allows it (#7603). Reading the viewer paused stays paused.
    @ObservationIgnored private var resumesAfterInterruption = false
    #if os(iOS)
    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []
    /// The book's cover for Now Playing, by book: what the Lock Screen and the Dynamic Island show while it is read
    /// (#7212). One book's at a time; nil while it loads or when the book has none.
    @ObservationIgnored private var cover: (book: String, artwork: MPMediaItemArtwork?)?
    @ObservationIgnored private var coverTask: Task<Void, Never>?
    #endif

    static let voiceKey = "novel.readAloud.voice"
    static let rateKey = "novel.readAloud.rate"
    static let rates: [Double] = [0.75, 1, 1.25, 1.5, 1.75, 2]
    /// Sound made ahead of the voice: enough to ride out a slow sentence or a chapter fetch.
    private static let ahead: Double = 40
    /// The system voice is reading for Kokoro while the app is in the background (`sound(for:)`).
    @ObservationIgnored private var systemVoiceStandsIn = false

    private struct Cursor: Equatable { var chapter: Int; var index: Int }

    private init() {
        let stored = UserDefaults.standard.string(forKey: Self.voiceKey).flatMap(NovelVoice.init(id:))
        voice = stored ?? (Kokoro.isAvailable ? NovelVoice.defaultKokoro : .system)
        let savedRate = UserDefaults.standard.double(forKey: Self.rateKey)
        rate = savedRate > 0 ? min(2.5, max(0.5, savedRate)) : 1
        observe()
    }

    var isActive: Bool { phase != .idle }
    var isPlaying: Bool { phase == .playing || phase == .buffering || phase == .starting }

    /// Read Aloud is on for this reader's book.
    func isReading(_ model: NovelReaderModel) -> Bool { isActive && reader === model }

    /// The voice needs the Kokoro model, which isn't on the device yet.
    var needsModel: Bool { voice.isKokoro && KokoroModel.installed == nil }

    // MARK: Control

    /// Starts reading `model`'s book in `chapter` at `location` (a place in the chapter's set text): from the sentence
    /// holding it (`containing`, a line picked by hand), or from the first sentence that starts there or after (the
    /// page on screen), else the one running into it.
    func start(_ model: NovelReaderModel, chapter: Int, location: Int, containing: Bool) {
        failure = nil
        kokoroFailed = false
        // The book's own voice and speed (#6825), before asking whether that voice needs the download.
        if reader !== model { useSettings(of: model.book.id) }
        _ = SystemVoices.shared // Listed by the time a stand-in is needed (`NovelVoice.standIn`).
        startGeneration += 1
        let attempt = startGeneration
        if needsModel {
            pending = (model, chapter, location, containing)
            waitsForModel = true
            KokoroModel.shared.download()
            watchDownload()
            return
        }
        pending = nil; waitsForModel = false
        stopPreview()
        kept = nil; keptFailure = nil
        if reader !== model {
            chapters = [:]
            let book = model.book.id
            Task.detached(priority: .utility) { NovelSpeechCache.prune(keeping: book) }
        }
        reader = model
        rememberForBook()
        // Active while the chapter loads, so the panel shows it preparing and stopping (or closing the book)
        // reaches `stop()`; a reading already under way keeps its phase, paused included.
        let ownsPhase = producer == nil && phase != .playing && phase != .buffering
        if phase == .idle { phase = .starting }
        Task {
            do {
                let utterances = try await self.utterances(of: chapter)
                guard attempt == startGeneration else { return }
                restart(at: Cursor(chapter: chapter, index: Self.startIndex(in: utterances, at: location, containing: containing)))
            } catch {
                guard attempt == startGeneration else { return }
                if ownsPhase { phase = .idle }
                failure = error.novelMessage
            }
        }
    }

    private static func startIndex(in utterances: [NovelUtterance], at location: Int, containing: Bool) -> Int {
        guard !utterances.isEmpty else { return 0 }
        if containing { return utterances.lastIndex { $0.range.location <= location } ?? 0 }
        guard let after = utterances.firstIndex(where: { $0.range.location >= location }) else { return utterances.count - 1 }
        // A page that opens in the middle of a sentence starts at the next one, unless that one is far down: then the
        // sentence running in is read from its start.
        let running = after > 0 && NSMaxRange(utterances[after - 1].range) > location
        return running && utterances[after].range.location - location > 120 ? after - 1 : after
    }

    /// Download finished: the reading asked for before it starts now.
    func modelArrived() {
        guard let pending, KokoroModel.installed != nil else { return }
        start(pending.reader, chapter: pending.chapter, location: pending.location, containing: pending.containing)
    }

    /// Starts the waiting reading when the download finishes; a failed one waits for Try Again, a cancelled one gives up.
    private func watchDownload() {
        Task {
            while pending != nil {
                switch KokoroModel.shared.state {
                case .ready: return modelArrived()
                case .missing: return cancelPending()
                default: try? await Task.sleep(for: .milliseconds(400))
                }
            }
        }
    }

    func cancelPending() { startGeneration += 1; pending = nil; waitsForModel = false }

    // MARK: Without the reader (#10124)

    /// `model`'s reader is about to close, and its reading goes on.
    func keep(_ model: NovelReaderModel) {
        guard isReading(model) else { return }
        kept = model
        if let current { model.followAloud(current) }
    }

    /// The kept book at the sentence being read, to open its reader with.
    var keptReading: NovelReading? {
        kept.map { NovelReading(book: $0.book, chapters: $0.chapters, chapter: current?.chapter ?? $0.currentChapter, position: $0.here?.position ?? 0) }
    }

    /// The model a reader opening `reading` takes over: the kept one for that very book and its chapters.
    func model(for reading: NovelReading) -> NovelReaderModel? {
        guard let kept, isActive, kept.book.id == reading.book.id, kept.chapters.count == reading.chapters.count else { return nil }
        return kept
    }

    /// A reader opened. With the kept book in it the bar goes; the same book opened anew (its chapter list grew) takes the
    /// reading over where the chapter being read is the same one in both, and ends it otherwise (#10525). Apple TV has no
    /// bar inside a reader, so any other book ends it there.
    func opened(_ model: NovelReaderModel) {
        guard let kept else { return }
        if kept === model { self.kept = nil; return }
        if kept.book.id == model.book.id, isActive, let chapter = current?.chapter,
           kept.chapters.indices.contains(chapter), model.chapters.indices.contains(chapter),
           kept.chapters[chapter].url == model.chapters[chapter].url {
            reader = model
            self.kept = nil
            return
        }
        #if os(tvOS)
        stop()
        #else
        if kept.book.id == model.book.id { stop() }
        #endif
    }

    /// A reader closed: its reading ends with it, unless it was kept.
    func closed(_ model: NovelReaderModel) {
        if isReading(model) { if kept !== model { stop() } }
        else if waitsForModel { if isActive { cancelPending() } else { stop() } }
    }

    func togglePause() {
        switch phase {
        case .paused: resume()
        case .idle: break
        default: pause()
        }
    }

    func pause() {
        resumesAfterInterruption = false
        guard isActive, phase != .paused else { return }
        freezeSleepTimer()
        output.pause()
        phase = .paused
        updateNowPlaying()
        // A pause can last all night: the voice's memory goes after a minute and comes back on resume (under a second).
        Task { await NovelSpeechMaker.shared.release(after: 60) }
    }

    func resume() {
        guard phase == .paused else { return }
        kokoroFailed = false
        activateSession()
        do { try output.resume() } catch { return fail(error) }
        phase = scheduled.isEmpty ? .buffering : .playing
        // Time spent paused doesn't count towards the page turned in the middle of a sentence.
        currentStarted = Date()
        startSleepTimer()
        updateNowPlaying()
    }

    func stop() {
        resumesAfterInterruption = false
        startGeneration += 1
        generation += 1
        producer?.cancel(); producer = nil
        wakeProducer()
        // The engine stops too, before the session is switched off below. Only the player stopped before, so the
        // engine's sound was still running when the session went off, and the system then has to stop it itself
        // (AVAudioSession: "deactivating a session with running I/O"): closing a book while reading held the main thread
        // for a second in that switch-off (MetricKit hang b2865baab665, from the reader's onDisappear). The switch-off
        // stays here, on the main thread, so music or a video started right after always comes after it.
        madeOutput?.close()
        scheduled = []
        phase = .idle
        kept?.save(force: true)
        kept = nil
        kokoroFailed = false
        current = nil
        sleepTimer = nil
        sleepDeadline = nil; sleepRemaining = nil
        sleepTask?.cancel(); sleepTask = nil
        pending = nil; waitsForModel = false
        removeRemote()
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        Task { await NovelSpeechMaker.shared.release(after: 60) }
    }

    /// The sentence `delta` before or after the one being read.
    func skip(_ delta: Int) {
        guard isActive, let current else { return }
        startGeneration += 1
        let attempt = startGeneration
        Task {
            var cursor = Cursor(chapter: current.chapter, index: current.index + delta)
            if cursor.index < 0 {
                guard let reader, let previous = reader.previous(current.chapter),
                      let before = try? await utterances(of: previous) else {
                    guard attempt == startGeneration else { return }
                    cursor.index = 0; return restart(at: cursor)
                }
                guard attempt == startGeneration else { return }
                cursor = Cursor(chapter: previous, index: max(0, before.count - 1))
            }
            restart(at: cursor)
        }
    }

    /// The next or previous chapter, from its start.
    func skipChapter(forward: Bool) {
        guard isActive, let current, let reader,
              let chapter = forward ? reader.next(current.chapter) : reader.previous(current.chapter) else { return }
        restart(at: Cursor(chapter: chapter, index: 0))
    }

    // MARK: Each book's voice and speed (#6825)

    /// The panel opened for `book`: it shows the voice and speed the book was read with last, unless another book is
    /// being read, whose they stay.
    func showSettings(for book: String) {
        guard !isActive || reader?.book.id == book else { return }
        useSettings(of: book)
    }

    /// `book`'s own voice and speed, or the ones chosen last for a book never read aloud.
    private func useSettings(of book: String) {
        guard settingsBook != book else { return }
        settingsBook = book
        let kept = NovelReadAloudMemory().settings(for: book)
        let voiceID = kept?.voice ?? UserDefaults.standard.string(forKey: Self.voiceKey)
        let savedRate = kept?.rate ?? UserDefaults.standard.double(forKey: Self.rateKey)
        restoringBook = true
        if let chosen = voiceID.flatMap(NovelVoice.init(id:)) { voice = chosen }
        if savedRate > 0 { rate = min(2.5, max(0.5, savedRate)) }
        restoringBook = false
    }

    private func rememberForBook() {
        guard let settingsBook else { return }
        NovelReadAloudMemory().remember(settingsBook, voice: voice.id, rate: rate)
    }

    // MARK: Voice samples (#6424)

    /// Plays a sentence in `voice`, or stops it when it is the one playing. Reading pauses meanwhile.
    func preview(_ voice: NovelVoice) {
        if previewing == voice { return stopPreview() }
        stopPreview()
        // The model couldn't run during this reading (#7007): no sample asks for its memory again.
        if voice.isKokoro, kokoroFailed { return }
        previewRun += 1
        let run = previewRun
        previewing = voice
        previewLoading = true
        if isPlaying { pause() }
        Task {
            do {
                let samples = try await NovelVoiceSample.samples(for: voice)
                guard run == previewRun else { return }
                previewLoading = false
                activateSession()
                let output = previewOutput ?? NovelSpeechOutput()
                previewOutput = output
                output.rate = Float(rate)
                try output.start(paused: false)
                output.schedule(samples, pause: 0.2) {
                    Task { @MainActor in if run == NovelReadAloud.shared.previewRun { NovelReadAloud.shared.stopPreview() } }
                }
            } catch {
                guard run == previewRun else { return }
                Diagnostics.shared.record(.debug, "readaloud", "voice sample failed: \(Diagnostics.describe(error))")
                stopPreview()
            }
        }
    }

    /// Deletes the downloaded voices and the sound they made (#10143). Reading in one stops first; the panel then offers
    /// the download again.
    func deleteVoices() {
        stopPreview()
        if voice.isKokoro { stop() }
        KokoroModel.shared.remove()
        NovelSpeechCache.removeAll()
    }

    func stopPreview() {
        previewRun += 1
        guard previewing != nil || previewOutput != nil else { return }
        previewing = nil
        previewLoading = false
        previewOutput?.close()
        previewOutput = nil
        guard !isActive else { return }
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        Task { await NovelSpeechMaker.shared.release(after: 60) }
    }

    // MARK: Producing and playing

    private func restart(at cursor: Cursor) {
        startGeneration += 1
        generation += 1
        let run = generation
        producer?.cancel()
        wakeProducer()
        output.stop()
        scheduled = []
        let wasPaused = phase == .paused
        phase = wasPaused ? .paused : .starting
        activateSession()
        do { try output.start(paused: wasPaused) } catch { return fail(error) }
        claimRemote()
        startSleepTimer()
        producer = Task { await self.produce(from: cursor, run: run) }
    }

    /// Makes the sentences from `cursor` on and hands them to the player, keeping `ahead` seconds queued.
    private func produce(from start: Cursor, run: Int) async {
        var cursor: Cursor? = start
        var failures = 0
        while generation == run, !Task.isCancelled {
            let queued = scheduled.reduce(0) { $0 + $1.seconds }
            if queued >= Self.ahead || scheduled.count >= 30 {
                await waitForPlayback(run)
                continue
            }
            guard let at = cursor else {
                // The book's end: done once the last sentence has played.
                if scheduled.isEmpty { finish(); return }
                await waitForPlayback(run)
                continue
            }
            let utterance: NovelUtterance?
            do {
                utterance = try await next(at)
            } catch {
                // A chapter that won't load: try again a few times, then stop with the reason.
                failures += 1
                if failures >= 3 { if scheduled.isEmpty { fail(error) } else { cursor = nil }; continue }
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            guard generation == run else { return }
            guard let utterance else { cursor = nil; continue }
            failures = 0
            if scheduled.isEmpty {
                // Nothing left to play: this one is the next heard, highlighted while it is made.
                current = utterance
                if phase != .paused { phase = scheduled.isEmpty && phase == .playing ? .buffering : phase }
            }
            let samples: [Float]
            do {
                samples = try await sound(for: utterance)
            } catch {
                if generation == run { fail(error) }
                return
            }
            guard generation == run, !Task.isCancelled else { return }
            cursor = Cursor(chapter: utterance.chapter, index: utterance.index + 1)
            guard !samples.isEmpty else { continue }
            let pause = Self.pause(after: utterance)
            let seconds = Double(samples.count) / Double(Kokoro.sampleRate) + pause
            let first = scheduled.isEmpty
            scheduled.append((utterance, seconds))
            output.schedule(samples, pause: pause) { [weak self] in
                Task { @MainActor in self?.played(run) }
            }
            if first { began(scheduled[0]) }
        }
    }

    /// The sentence after `cursor`'s place: on in the chapter, else the next chapter's first; nil at the book's end.
    private func next(_ cursor: Cursor) async throws -> NovelUtterance? {
        var chapter = cursor.chapter, index = cursor.index
        for _ in 0..<8 {
            let list = try await utterances(of: chapter)
            if list.indices.contains(index) { return list[index] }
            guard let reader, let following = reader.next(chapter) else { return nil }
            chapter = following; index = 0
        }
        return nil
    }

    private func utterances(of chapter: Int) async throws -> [NovelUtterance] {
        if let list = chapters[chapter] { return list }
        guard let reader else { throw CancellationError() }
        let content = try await reader.load(chapter)
        let list = NovelSpeechScript.utterances(content, chapter: chapter)
        chapters[chapter] = list
        // Keep a few chapters around the voice.
        if chapters.count > 4, let far = chapters.keys.max(by: { abs($0 - chapter) < abs($1 - chapter) }) { chapters[far] = nil }
        return list
    }

    /// A sentence's sound, from the book's cache or made now (then kept).
    private func sound(for utterance: NovelUtterance) async throws -> [Float] {
        let voice = voice
        let file = NovelSpeechCache.file(utterance.text, in: NovelSpeechCache.folder(book: reader?.book.id ?? "", voice: voice))
        if let cached = await Task.detached(priority: .userInitiated, operation: { NovelSpeechCache.read(file) }).value, !cached.isEmpty {
            return cached
        }
        // Not tried again for each sentence: loading the model takes time, and more of the memory it ran out of.
        if voice.isKokoro, kokoroFailed { return try await sound(for: utterance, voice: voice.standIn) }
        let run = generation
        do {
            let made = try await NovelSpeechMaker.shared.audio(utterance.text, voice: voice)
            if systemVoiceStandsIn {
                systemVoiceStandsIn = false
                Diagnostics.shared.record(.debug, "readaloud", "in front again: Kokoro reads on")
            }
            let trimmed = Self.trimmed(made)
            Task.detached(priority: .utility) { NovelSpeechCache.write(trimmed, to: file) }
            return trimmed
        } catch is NovelSpeechMaker.Background {
            // The app is in the background (screen locked) and Kokoro's GPU model can't run there: on the CPU it is far
            // slower than speech (MLX, RTF about 6 on an M5). Reading goes on in the system voice until the app is in
            // front again; what was made ahead in Kokoro's voice still plays first.
            if !systemVoiceStandsIn {
                systemVoiceStandsIn = true
                Diagnostics.shared.record(.debug, "readaloud", "in the background: the system voice reads until the app is in front")
            }
            return try await sound(for: utterance, voice: voice.standIn)
        } catch let error as KokoroError where voice.isKokoro {
            // Reading stopped here, two or three sentences in, on a phone short of memory (#7007).
            guard run == generation else { throw error }
            kokoroFailed = true
            Diagnostics.shared.record(.warning, "readaloud", "the system voice reads on")
            return try await sound(for: utterance, voice: voice.standIn)
        }
    }

    /// `utterance` in `voice`, from the cache or made now; for the system voice standing in for Kokoro.
    private func sound(for utterance: NovelUtterance, voice: NovelVoice) async throws -> [Float] {
        let file = NovelSpeechCache.file(utterance.text, in: NovelSpeechCache.folder(book: reader?.book.id ?? "", voice: voice))
        if let cached = await Task.detached(priority: .userInitiated, operation: { NovelSpeechCache.read(file) }).value, !cached.isEmpty {
            return cached
        }
        let trimmed = Self.trimmed(try await NovelSpeechMaker.shared.audio(utterance.text, voice: voice))
        Task.detached(priority: .utility) { NovelSpeechCache.write(trimmed, to: file) }
        return trimmed
    }

    /// The silence at either end of a made sentence cut off: the pauses between sentences are set here instead, the
    /// same for every voice.
    nonisolated static func trimmed(_ samples: [Float]) -> [Float] {
        let threshold: Float = 0.004
        guard let first = samples.firstIndex(where: { abs($0) > threshold }),
              let last = samples.lastIndex(where: { abs($0) > threshold }) else { return [] }
        let pad = Kokoro.sampleRate / 50
        return Array(samples[max(0, first - pad)...min(samples.count - 1, last + pad)])
    }

    /// The silence after a sentence: longer at a paragraph's end and after the heading, short inside a cut sentence.
    private static func pause(after utterance: NovelUtterance) -> Double {
        if utterance.heading { return 0.7 }
        guard let last = utterance.text.unicodeScalars.last(where: { !"”’」』）)》】\"'".unicodeScalars.contains($0) }) else { return 0.3 }
        if "。！？!?…".unicodeScalars.contains(last) { return 0.32 }
        if "；;：:".unicodeScalars.contains(last) { return 0.22 }
        return 0.12
    }

    private func began(_ item: (utterance: NovelUtterance, seconds: Double)) {
        current = item.utterance
        currentDuration = item.seconds
        currentStarted = Date()
        if phase != .paused { phase = .playing }
        kept?.followAloud(item.utterance)
        updateNowPlaying()
    }

    /// The sentence at the head of the queue finished playing.
    private func played(_ run: Int) {
        guard run == generation, !scheduled.isEmpty else { return }
        let done = scheduled.removeFirst().utterance
        wakeProducer()
        // A chapter read to its end counts; one skipped or jumped out of doesn't come through here.
        if case .chapters(let left) = sleepTimer, let list = chapters[done.chapter], done.index == list.count - 1 {
            guard left > 1 else { sleepTimer = nil; stop(); return }
            sleepTimer = .chapters(left - 1)
        }
        if let head = scheduled.first {
            began(head)
        } else if phase != .paused {
            phase = .buffering
        }
    }

    private func waitForPlayback(_ run: Int) async {
        guard generation == run else { return }
        // Made ahead while paused: the voice isn't needed again until playback goes on.
        if phase == .paused { Task { await NovelSpeechMaker.shared.release(after: 60) } }
        await withCheckedContinuation { continuation in
            if let old = wake { old.resume() }
            wake = continuation
        }
    }

    private func wakeProducer() {
        let continuation = wake
        wake = nil
        continuation?.resume()
    }

    private func finish() {
        stop()
    }

    private func fail(_ error: Error) {
        let message = error.novelMessage
        Diagnostics.shared.record(.warning, "readaloud", "stopped: \(Diagnostics.describe(error))")
        let wasKept = kept != nil
        stop()
        if wasKept { keptFailure = message } else { failure = message }
    }

    /// Starts (or resumes) counting the timer's minutes against reading. Called when reading starts and
    /// when it resumes; a restart mid-reading keeps the deadline it already had.
    private func startSleepTimer() {
        sleepTask?.cancel(); sleepTask = nil
        guard case .minutes(let minutes) = sleepTimer, phase != .paused, phase != .idle else { return }
        let deadline = sleepDeadline ?? Date().addingTimeInterval(sleepRemaining ?? Double(minutes) * 60)
        sleepDeadline = deadline; sleepRemaining = nil
        sleepTask = Task {
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            sleepTimer = nil; sleepDeadline = nil; sleepRemaining = nil
            pause()
        }
    }

    /// What the timer has left, for its label: the minutes ticking down, or the chapters.
    func sleepCountdown(at now: Date) -> String? {
        guard let sleepTimer else { return nil }
        guard let left = sleepDeadline.map({ max(0, $0.timeIntervalSince(now)) }) ?? sleepRemaining else { return sleepTimer.title }
        let seconds = Int(left.rounded(.up))
        return Duration.seconds(seconds).formatted(seconds >= 3600 ? .time(pattern: .hourMinuteSecond) : .time(pattern: .minuteSecond))
    }

    /// Pausing holds the timer where it is: what's left is spent once reading goes on.
    private func freezeSleepTimer() {
        if let deadline = sleepDeadline { sleepRemaining = max(0, deadline.timeIntervalSinceNow) }
        sleepDeadline = nil
        sleepTask?.cancel(); sleepTask = nil
    }

    /// Sets the timer. Its minutes count from when reading starts (or goes on), so one set before
    /// pressing play — or while the voice downloads — hasn't run out by the first sentence.
    func setSleepTimer(_ timer: NovelSleepTimer?) {
        sleepTimer = timer
        sleepDeadline = nil; sleepRemaining = nil
        sleepTask?.cancel(); sleepTask = nil
        if isActive, phase != .paused { startSleepTimer() }
    }

    // MARK: The system

    private func activateSession() {
        #if os(iOS) || os(tvOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [])
        try? session.setActive(true)
        #endif
        #if os(iOS)
        // Music and the reader's voice don't talk over each other.
        if Store.shared.music.phase == .playing { Store.shared.music.pause() }
        #endif
    }

    private func observe() {
        let center = NotificationCenter.default
        #if os(iOS) || os(tvOS)
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init) ?? []
            MainActor.assumeIsolated {
                let reading = NovelReadAloud.shared
                switch type {
                case .began:
                    let wasPlaying = reading.isPlaying
                    reading.pause()
                    reading.resumesAfterInterruption = wasPlaying
                case .ended:
                    let resumes = reading.resumesAfterInterruption
                    reading.resumesAfterInterruption = false
                    if resumes, options.contains(.shouldResume) { reading.resume() }
                default: break
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            // Headphones taken off: stop talking out loud.
            guard reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { NovelReadAloud.shared.pause() }
        })
        #endif
        #if os(iOS)
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                guard !NovelReadAloud.shared.isActive || NovelReadAloud.shared.phase == .paused else { return }
                Task { await NovelSpeechMaker.shared.release(after: 0) }
            }
        })
        #endif
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { note in
            let sender = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                // A new output (another speaker, AirPods) stops the engine: carry on from the sentence being read.
                let reading = NovelReadAloud.shared
                guard reading.isActive, let output = reading.madeOutput, sender == ObjectIdentifier(output.engine), let current = reading.current else { return }
                reading.restart(at: Cursor(chapter: current.chapter, index: current.index))
            }
        })
    }

    // MARK: Lock Screen

    private func claimRemote() {
        #if os(iOS)
        guard remoteTargets.isEmpty else { return updateNowPlaying() }
        let commands = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (NovelReadAloud) -> Void) {
            command.isEnabled = true
            let target = command.addTarget { _ in
                MainActor.assumeIsolated {
                    let reading = NovelReadAloud.shared
                    guard reading.isActive else { return .noActionableNowPlayingItem }
                    action(reading)
                    return .success
                }
            }
            remoteTargets.append((command, target))
        }
        on(commands.playCommand) { $0.resume() }
        on(commands.pauseCommand) { $0.pause() }
        on(commands.togglePlayPauseCommand) { $0.togglePause() }
        on(commands.nextTrackCommand) { $0.skipChapter(forward: true) }
        on(commands.previousTrackCommand) { $0.skipChapter(forward: false) }
        updateNowPlaying()
        #endif
    }

    private func removeRemote() {
        #if os(iOS)
        guard !remoteTargets.isEmpty else { return }
        for (command, target) in remoteTargets { command.removeTarget(target) }
        remoteTargets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        #endif
    }

    private func updateNowPlaying() {
        #if os(iOS)
        guard !remoteTargets.isEmpty, let reader else { return }
        let chapter = current?.chapter ?? reader.currentChapter
        let center = MPNowPlayingInfoCenter.default()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: reader.title(of: chapter),
            MPMediaItemPropertyArtist: ContentText.display(reader.book.name),
            MPMediaItemPropertyAlbumTitle: voice.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: phase == .paused ? 0.0 : rate,
        ]
        if cover?.book == reader.book.id {
            if let artwork = cover?.artwork { info[MPMediaItemPropertyArtwork] = artwork }
        } else {
            loadCover(of: reader.book)
        }
        center.nowPlayingInfo = info
        center.playbackState = phase == .paused ? .paused : .playing
        #endif
    }

    #if os(iOS)
    /// The book's cover, from its source with the headers it asks for, at the size the Lock Screen shows; Now Playing
    /// is written again once it is in.
    private func loadCover(of book: NovelBook) {
        cover = (book.id, nil)
        coverTask?.cancel()
        guard let request = (NovelStore.shared.shelfBook(book)?.displayBook ?? book).coverRequest else { return }
        coverTask = Task { [weak self] in
            guard let image = await PosterPalette.image(request.url, headers: request.headers, pixels: 600), !Task.isCancelled,
                  let self, self.cover?.book == book.id else { return }
            self.cover = (book.id, Self.artwork(UIImage(cgImage: image)))
            self.updateNowPlaying()
        }
    }

    /// MediaPlayer asks for the picture on its own queue: a closure made on the main actor would trap there.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
    #endif
}

/// The audio engine reading plays through: sentence after sentence, at the chosen speed with the pitch kept.
@MainActor final class NovelSpeechOutput {
    let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let speed = AVAudioUnitTimePitch()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Kokoro.sampleRate), channels: 1, interleaved: false)!

    init() {
        engine.attach(player)
        engine.attach(speed)
        engine.connect(player, to: speed, format: format)
        engine.connect(speed, to: engine.mainMixerNode, format: format)
        #if DEBUG
        // `-qaMute 1`: QA runs on a shared Mac make no sound.
        if UserDefaults.standard.bool(forKey: "qaMute") { engine.mainMixerNode.outputVolume = 0 }
        #endif
    }

    var rate: Float {
        get { speed.rate }
        set { speed.rate = min(2.5, max(0.5, newValue)) }
    }

    func start(paused: Bool) throws {
        guard !paused else { return engine.prepare() }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        player.play()
    }

    func resume() throws {
        if !engine.isRunning { try engine.start() }
        player.play()
    }

    /// The engine pauses too. With only the player paused it went on playing silence, so iOS took the app for one that
    /// was still playing: a press on AirPods then said Pause again instead of Play (#10130).
    func pause() {
        player.pause()
        engine.pause()
    }

    /// Drops everything queued; their completions still arrive and are ignored by the caller.
    func stop() { player.stop() }

    /// Stops reading for good: drops everything queued and stops the engine, so no sound runs (`start` starts it again).
    func close() {
        player.stop()
        if engine.isRunning { engine.stop() }
    }

    /// Queues `samples` and `pause` seconds of silence after them; `played` once both have been heard.
    func schedule(_ samples: [Float], pause: Double, played: @escaping @Sendable () -> Void) {
        let silence = Int(pause * format.sampleRate)
        let frames = AVAudioFrameCount(samples.count + silence)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames), let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = frames
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        (channel + samples.count).update(repeating: 0, count: silence)
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in played() }
    }
}
