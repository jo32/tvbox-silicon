import Foundation
import os
#if canImport(SherpaOnnxC) && arch(arm64)
import SherpaOnnxC
#endif

/// Turns sound into what was said: the generator feeds it chunks in order and takes the utterances that ended.
public protocol SpeechListening: AnyObject {
    /// The utterances that ended within the chunks fed so far.
    func accept(_ chunk: SpeechAudioChunk) -> [SpeechUtterance]
    /// Ends the utterance still being spoken: the sound stops here (a seek, or the end of the video).
    func flush() -> [SpeechUtterance]
    /// Starts over at `time`: the next chunk doesn't follow the last one.
    func reset(at time: Double)
}

/// The speech model on this device: SenseVoice-Small (FunAudioLLM; Chinese, Cantonese, English, Japanese, Korean)
/// through sherpa-onnx, with Silero VAD cutting the sound into utterances first. iPhone, iPad and Apple silicon Macs;
/// Apple TV has no ONNX Runtime (Docs/speech-subtitles.md).
public enum SpeechRecognition {
    public static var isAvailable: Bool {
        #if canImport(SherpaOnnxC) && arch(arm64)
        true
        #else
        false
        #endif
    }

    /// What the model takes while it listens: about 540 MB once loaded and 570 MB at most (`TVBoxProbe --speech-subs`
    /// on a Mac), with room to spare.
    public static let memoryNeeded = 800 << 20

    /// The system lets the app take the model as well as what it uses already (a phone or tablet; a Mac always can).
    public static func hasRoom() -> Bool {
        #if DEBUG
        // `-qaAvailableMemoryMB <n>`: as if the system let the app use only that much more.
        let pretended = UserDefaults.standard.integer(forKey: "qaAvailableMemoryMB")
        if pretended > 0 { return pretended << 20 >= memoryNeeded }
        #endif
        #if os(iOS)
        let left = os_proc_available_memory()
        return left == 0 || left >= memoryNeeded
        #else
        return true
        #endif
    }

    /// The model loaded from a downloaded folder (`SpeechModel.installed`); throws where it can't run.
    public static func listener(folder: URL, language: SpokenLanguage) throws -> SpeechListening {
        #if canImport(SherpaOnnxC) && arch(arm64)
        try SpeechListener(folder: folder, language: language)
        #else
        throw SpeechSubtitleError.unavailable
        #endif
    }

    /// The model folder's files: the network (`model.int8.onnx`), its tokens, and the voice activity detector.
    static let files = ["model.int8.onnx", "tokens.txt", "silero_vad.onnx"]

    /// The model's threads: two on a phone or tablet, which plays the video with the rest; four on a Mac.
    public static var threads: Int {
        #if os(macOS)
        min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
        #else
        2
        #endif
    }
}

#if canImport(SherpaOnnxC) && arch(arm64)
/// One loaded SenseVoice model and its voice activity detector. Loading takes a second or so; recognition runs on the
/// caller's thread (the generator's), never the main one.
public final class SpeechListener: SpeechListening {
    private let recognizer: OpaquePointer
    private let vad: OpaquePointer
    /// Where the detector's sample 0 is, in seconds of the player's clock.
    private var base = 0.0
    /// The sound fed since the last reset, its first sample at `kept` (detector samples): the detector notices speech a
    /// little after it starts, so each segment is read from here with `lead` before it, or its first word goes missing.
    private var history: [Float] = []
    private var kept = 0
    /// Seconds before and after a segment that go to the model with it.
    static let lead = 0.3, tail = 0.15
    /// The end of the last segment recognized: the next one's lead starts no earlier, so no sound is heard twice.
    private var heardUpTo = 0
    /// The longest stretch the detector lets run before it looks harder for a pause: short lines time better.
    static let longest: Float = 8

    public init(folder: URL, language: SpokenLanguage, threads: Int = SpeechRecognition.threads) throws {
        let manager = FileManager.default
        for file in SpeechRecognition.files where !manager.fileExists(atPath: folder.appending(path: file).path) {
            throw SpeechSubtitleError.missingModel
        }
        var strings: [UnsafeMutablePointer<CChar>] = []
        defer { strings.forEach { free($0) } }
        func c(_ value: String) -> UnsafePointer<CChar> {
            let pointer = strdup(value)!
            strings.append(pointer)
            return UnsafePointer(pointer)
        }
        var config = SherpaOnnxOfflineRecognizerConfig()
        config.feat_config.sample_rate = Int32(SpeechAudio.rate)
        config.feat_config.feature_dim = 80
        config.model_config.sense_voice.model = c(folder.appending(path: "model.int8.onnx").path)
        config.model_config.sense_voice.language = c(language.rawValue)
        // Numbers and punctuation as written ("2024年", "$5"), not as spoken.
        config.model_config.sense_voice.use_itn = 1
        config.model_config.tokens = c(folder.appending(path: "tokens.txt").path)
        config.model_config.num_threads = Int32(max(1, threads))
        config.model_config.provider = c("cpu")
        config.decoding_method = c("greedy_search")
        guard let recognizer = SherpaOnnxCreateOfflineRecognizer(&config) else { throw SpeechSubtitleError.load }
        var vadConfig = SherpaOnnxVadModelConfig()
        vadConfig.silero_vad.model = c(folder.appending(path: "silero_vad.onnx").path)
        vadConfig.silero_vad.threshold = 0.5
        vadConfig.silero_vad.min_silence_duration = 0.3
        vadConfig.silero_vad.min_speech_duration = 0.25
        vadConfig.silero_vad.window_size = 512
        vadConfig.silero_vad.max_speech_duration = Self.longest
        vadConfig.sample_rate = Int32(SpeechAudio.rate)
        vadConfig.num_threads = 1
        vadConfig.provider = c("cpu")
        // The detector keeps up to this many seconds of sound for a segment still being spoken.
        guard let vad = SherpaOnnxCreateVoiceActivityDetector(&vadConfig, 30) else {
            SherpaOnnxDestroyOfflineRecognizer(recognizer)
            throw SpeechSubtitleError.load
        }
        self.recognizer = recognizer
        self.vad = vad
    }

    deinit {
        SherpaOnnxDestroyVoiceActivityDetector(vad)
        SherpaOnnxDestroyOfflineRecognizer(recognizer)
    }

    public func accept(_ chunk: SpeechAudioChunk) -> [SpeechUtterance] {
        history += chunk.samples
        // Kept as long as the longest segment the detector keeps, and the lead before it.
        let limit = (Int(Self.longest) + 4) * SpeechAudio.rate * 2
        if history.count > limit + SpeechAudio.rate * 10 {
            let drop = history.count - limit
            history.removeFirst(drop)
            kept += drop
        }
        chunk.samples.withUnsafeBufferPointer { samples in
            // In windows of a few hundred milliseconds, as sherpa-onnx asks.
            var at = 0
            while at < samples.count {
                let count = min(4096, samples.count - at)
                SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, samples.baseAddress! + at, Int32(count))
                at += count
            }
        }
        return finished()
    }

    public func flush() -> [SpeechUtterance] {
        SherpaOnnxVoiceActivityDetectorFlush(vad)
        return finished()
    }

    public func reset(at time: Double) {
        SherpaOnnxVoiceActivityDetectorReset(vad)
        base = time
        history = []
        kept = 0
        heardUpTo = 0
    }

    /// The segments the detector closed, each recognized.
    private func finished() -> [SpeechUtterance] {
        var utterances: [SpeechUtterance] = []
        while SherpaOnnxVoiceActivityDetectorEmpty(vad) == 0 {
            guard let segment = SherpaOnnxVoiceActivityDetectorFront(vad) else { break }
            let rate = SpeechAudio.rate
            let first = Int(segment.pointee.start), count = Int(segment.pointee.n)
            // The segment with its lead and tail from the history, when it still has them.
            let from = max(kept, heardUpTo, first - Int(Self.lead * Double(rate)))
            let to = min(kept + history.count, first + count + Int(Self.tail * Double(rate)))
            var heard: (text: String, language: String?)?
            var span = (first, first + count)
            if count > 0, from <= first, to >= first + count {
                heard = history[(from - kept)..<(to - kept)].withUnsafeBufferPointer { recognize($0.baseAddress!, count: $0.count) }
                span = (from, to)
                heardUpTo = to
            } else if count > 0, let samples = segment.pointee.samples {
                heard = recognize(samples, count: count)
            }
            if let heard {
                let start = base + Double(span.0) / Double(rate), end = base + Double(span.1) / Double(rate)
                utterances.append(SpeechUtterance(start: start, end: end, text: heard.text, language: heard.language))
            }
            SherpaOnnxDestroySpeechSegment(segment)
            SherpaOnnxVoiceActivityDetectorPop(vad)
        }
        return utterances
    }

    private func recognize(_ samples: UnsafePointer<Float>, count: Int) -> (text: String, language: String?)? {
        guard let stream = SherpaOnnxCreateOfflineStream(recognizer) else { return nil }
        defer { SherpaOnnxDestroyOfflineStream(stream) }
        SherpaOnnxAcceptWaveformOffline(stream, Int32(SpeechAudio.rate), samples, Int32(count))
        SherpaOnnxDecodeOfflineStream(recognizer, stream)
        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { return nil }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
        let text = result.pointee.text.map { String(cString: $0) } ?? ""
        // "<|ja|>" → "ja".
        let language = result.pointee.lang.map { String(cString: $0) }?.trimmingCharacters(in: CharacterSet(charactersIn: "<|>"))
        let cleaned = SpeechLines.clean(text)
        return cleaned.isEmpty ? nil : (cleaned, language?.isEmpty == false && language != "nospeech" ? language : nil)
    }
}
#endif

public enum SpeechSubtitleError: LocalizedError, Sendable {
    case missingModel, load, unavailable, download(String), corrupt(String)
    public var errorDescription: String? {
        switch self {
        case .missingModel: L10n.text("The speech model isn't on this device yet.")
        case .load: L10n.text("The speech model couldn't be loaded.")
        case .unavailable: L10n.text("The speech model isn't available for download yet.")
        case .download(let name): L10n.text("Couldn't download %@.", name)
        case .corrupt(let name): L10n.text("The download of %@ was damaged.", name)
        }
    }
}

#if canImport(SherpaOnnxC) && arch(arm64)
extension SpeechRecognition {
    /// `TVBoxProbe --speech-subs <model folder> <video file or address> [language] [threads]`: the whole video listened to
    /// as Generate Subtitles does (FFmpeg's sound, Silero VAD, SenseVoice), with the time each part took, the real-time
    /// factor and the process's peak memory. Prints the track as SubRip.
    public static func benchmark(_ args: [String]) throws {
        let folder = URL(fileURLWithPath: args[0])
        let target = args[1].contains("://") ? URL(string: args[1])! : URL(fileURLWithPath: args[1])
        let language = args.count > 2 ? SpokenLanguage(rawValue: args[2]) ?? .automatic : .automatic
        let threads = args.count > 3 ? Int(args[3]) ?? threads : threads
        let began = ContinuousClock.now
        print("footprint before \(footprint().now) MB")
        let listener = try SpeechListener(folder: folder, language: language, threads: threads)
        print("model loaded in \(ContinuousClock.now - began), footprint \(footprint().now) MB, \(threads) threads, language \(language.rawValue)")
        let audio = try SpeechAudio.open(target, headers: [:], cancelled: { false })
        var track = SpeechTrack(language: language)
        var decoding = Duration.zero, listening = Duration.zero, heard = 0.0
        listener.reset(at: 0)
        while true {
            let read = ContinuousClock.now
            guard let chunk = try audio.read(seconds: SpeechSubtitleGenerator.chunk) else { break }
            decoding += ContinuousClock.now - read
            heard = chunk.end
            let listen = ContinuousClock.now
            for utterance in listener.accept(chunk) { track.add(utterance) }
            listening += ContinuousClock.now - listen
        }
        let listen = ContinuousClock.now
        for utterance in listener.flush() { track.add(utterance) }
        listening += ContinuousClock.now - listen
        audio.close()
        let total = (decoding + listening) / .seconds(1)
        print(track.srt())
        print(String(format: "audio %.1f s: decoding %.2f s, listening %.2f s, RTF %.4f (decoding %.4f, model %.4f); heard %@; peak footprint %d MB",
                     heard, decoding / .seconds(1), listening / .seconds(1), total / max(heard, 0.001), (decoding / .seconds(1)) / max(heard, 0.001),
                     (listening / .seconds(1)) / max(heard, 0.001), track.heard.map { "\($0.key)=\(Int($0.value))s" }.sorted().joined(separator: ","), footprint().peak))
    }

    /// This process's memory footprint now and at its peak, in MB.
    static func footprint() -> (now: Int, peak: Int) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return (0, 0) }
        return (Int(info.phys_footprint >> 20), Int(info.ledger_phys_footprint_peak >> 20))
    }
}
#else
extension SpeechRecognition {
    public static func benchmark(_ args: [String]) throws { throw SpeechSubtitleError.unavailable }
}
#endif
