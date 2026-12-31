import CryptoKit
import Foundation
import Observation
#if canImport(SherpaOnnxC) && arch(arm64)
import SherpaOnnxC
#endif

/// Kokoro (hexgrad/Kokoro-82M v1.1-zh, Apache-2.0), the voice the novel reader reads aloud with: a small neural
/// text-to-speech model that runs on the device through sherpa-onnx and ONNX Runtime (`Scripts/build-apple-sherpa-onnx.sh`),
/// with Chinese and English voices. The model isn't shipped in the app: `KokoroModel` downloads it from the CDN the first
/// time Read Aloud is used. Apple TV (no ONNX Runtime) and Intel Macs (not needed there) read with the system voice
/// instead: the engines are only built for arm64.
public enum Kokoro {
    /// Whether this build can run the model: iPhone, iPad and Apple silicon Macs, not Apple TV or the Intel slice.
    public static var isAvailable: Bool {
        #if canImport(SherpaOnnxC) && arch(arm64)
        true
        #else
        false
        #endif
    }

    /// The model's output: mono float samples at 24 kHz.
    public static let sampleRate = 24_000

    /// The model's voices, in its own order (the index is the speaker id): three English, then the Chinese women's
    /// (zf_) and men's (zm_) voices of the v1.1-zh release.
    public static let speakers: [String] = [
        "af_maple", "af_sol", "bf_vale",
        "zf_001", "zf_002", "zf_003", "zf_004", "zf_005", "zf_006", "zf_007", "zf_008", "zf_017", "zf_018", "zf_019", "zf_021",
        "zf_022", "zf_023", "zf_024", "zf_026", "zf_027", "zf_028", "zf_032", "zf_036", "zf_038", "zf_039", "zf_040", "zf_042",
        "zf_043", "zf_044", "zf_046", "zf_047", "zf_048", "zf_049", "zf_051", "zf_059", "zf_060", "zf_067", "zf_070", "zf_071",
        "zf_072", "zf_073", "zf_074", "zf_075", "zf_076", "zf_077", "zf_078", "zf_079", "zf_083", "zf_084", "zf_085", "zf_086",
        "zf_087", "zf_088", "zf_090", "zf_092", "zf_093", "zf_094", "zf_099",
        "zm_009", "zm_010", "zm_011", "zm_012", "zm_013", "zm_014", "zm_015", "zm_016", "zm_020", "zm_025", "zm_029", "zm_030",
        "zm_031", "zm_033", "zm_034", "zm_035", "zm_037", "zm_041", "zm_045", "zm_050", "zm_052", "zm_053", "zm_054", "zm_055",
        "zm_056", "zm_057", "zm_058", "zm_061", "zm_062", "zm_063", "zm_064", "zm_065", "zm_066", "zm_068", "zm_069", "zm_080",
        "zm_081", "zm_082", "zm_089", "zm_091", "zm_095", "zm_096", "zm_097", "zm_098", "zm_100",
    ]

    /// The files a model folder holds; `model` is the one network file, named in the catalog.
    static let supportFiles = ["voices.bin", "tokens.txt", "lexicon-zh.txt", "lexicon-us-en.txt", "number-zh.fst", "date-zh.fst", "phone-zh.fst"]
}

#if canImport(SherpaOnnxC) && arch(arm64)
/// One loaded Kokoro model. Loading takes about a second and some 200 MB; synthesis runs one sentence at a time, on the
/// caller's thread, so callers keep it off the main thread.
public final class KokoroVoice: @unchecked Sendable {
    private let tts: OpaquePointer
    private let lock = NSLock()
    public let sampleRate: Int
    public let speakerCount: Int

    /// `folder` is a downloaded model (`KokoroModel.installed`). `threads`: ONNX Runtime's intra-op threads. `debug`
    /// logs sherpa-onnx's normalized text and token IDs to stderr (`TVBoxProbe --tts-tokens`).
    public init(folder: URL, threads: Int, debug: Bool = false) throws {
        guard let model = try FileManager.default.contentsOfDirectory(atPath: folder.path).first(where: { $0.hasSuffix(".onnx") }) else {
            throw KokoroError.missingModel
        }
        var strings: [UnsafeMutablePointer<CChar>] = []
        defer { strings.forEach { free($0) } }
        func c(_ value: String) -> UnsafePointer<CChar> {
            let pointer = strdup(value)!
            strings.append(pointer)
            return UnsafePointer(pointer)
        }
        func path(_ name: String) -> String { folder.appending(path: name).path }
        var config = SherpaOnnxOfflineTtsConfig()
        config.model.kokoro.model = c(path(model))
        config.model.kokoro.voices = c(path("voices.bin"))
        config.model.kokoro.tokens = c(path("tokens.txt"))
        config.model.kokoro.lexicon = c([path("lexicon-us-en.txt"), path("lexicon-zh.txt")].joined(separator: ","))
        config.model.kokoro.length_scale = 1
        config.model.num_threads = Int32(max(1, threads))
        config.model.provider = c("cpu")
        config.model.debug = debug ? 1 : 0
        // Numbers, dates and phone numbers read as words: "1998年" as 一九九八年, "3.5" as 三点五.
        let rules = ["date-zh.fst", "phone-zh.fst", "number-zh.fst"].map(path).filter { FileManager.default.fileExists(atPath: $0) }
        if !rules.isEmpty { config.rule_fsts = c(rules.joined(separator: ",")) }
        config.max_num_sentences = 1
        config.silence_scale = 0.2
        guard let tts = SherpaOnnxCreateOfflineTts(&config) else { throw KokoroError.load }
        self.tts = tts
        sampleRate = Int(SherpaOnnxOfflineTtsSampleRate(tts))
        speakerCount = Int(SherpaOnnxOfflineTtsNumSpeakers(tts))
    }

    deinit { SherpaOnnxDestroyOfflineTts(tts) }

    /// `text` spoken by `speaker` (an index into `Kokoro.speakers`), as samples at `sampleRate`; nil when the model
    /// gave nothing (only punctuation, or a failure). One sentence goes in whole: the model's own splitting would
    /// pause in the middle of it.
    public func speak(_ text: String, speaker: Int, speed: Float = 1) -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        var generation = SherpaOnnxGenerationConfig()
        generation.sid = Int32(min(max(0, speaker), max(0, speakerCount - 1)))
        generation.speed = speed
        generation.silence_scale = 0.2
        let extra = #"{"min_words_in_sentence": 1, "max_words_in_sentence": 120}"#
        return text.withCString { text in
            extra.withCString { extra -> [Float]? in
                generation.extra = extra
                guard let audio = SherpaOnnxOfflineTtsGenerateWithConfig(tts, text, &generation, nil, nil) else { return nil }
                defer { SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio) }
                let count = Int(audio.pointee.n)
                guard count > 0, let samples = audio.pointee.samples else { return nil }
                return Array(UnsafeBufferPointer(start: samples, count: count))
            }
        }
    }
}

extension Kokoro {
    /// `--tts <model folder> <out.wav> <text> [speaker] [threads]`: the novel reader's Kokoro voice on this Mac, timed. Each
    /// sentence of the text is spoken as Read Aloud speaks it; prints the load time and each sentence's real-time factor.
    public static func benchmark(_ args: [String]) throws {
        let folder = URL(fileURLWithPath: args[0]), output = URL(fileURLWithPath: args[1])
        let text = FileManager.default.fileExists(atPath: args[2]) ? try String(contentsOfFile: args[2], encoding: .utf8) : args[2]
        let speaker = args.count > 3 ? Kokoro.speakers.firstIndex(of: args[3]) ?? Int(args[3]) ?? 3 : 3
        let threads = args.count > 4 ? Int(args[4]) ?? 2 : 2
        // KOKORO_MLX_CPU=1: the MLX model on the CPU, as the app runs it in the background on iOS.
        let gpu = ProcessInfo.processInfo.environment["KOKORO_MLX_CPU"] != "1"
        let loading = ContinuousClock.now
        let voice: any KokoroSpeaking = ProcessInfo.processInfo.environment["KOKORO_DEBUG"] == "1"
            ? try KokoroVoice(folder: folder, threads: threads, debug: true)
            : try Kokoro.loadVoice(folder: folder, threads: threads, gpu: gpu)
        print("loaded in \(ContinuousClock.now - loading) on the \(voice.summary)\(gpu ? "" : " (MLX on the CPU)"), speaker \(Kokoro.speakers[speaker]), \(threads) threads")
        // The first sentence also compiles the GPU's kernels: warm up so the timings below are steady-state.
        _ = try voice.speak("你好。", speaker: speaker, speed: 1, gpu: gpu)
        print("warmed up after \(ContinuousClock.now - loading)")
        var all: [Float] = []
        var spoken = 0.0, spent = 0.0
        for sentence in NovelSpeechText.sentences(in: text) {
            let start = ContinuousClock.now
            let samples = try voice.speak(sentence.text, speaker: speaker, speed: 1, gpu: gpu) ?? []
            let elapsed = (ContinuousClock.now - start) / .seconds(1)
            let seconds = Double(samples.count) / Double(Kokoro.sampleRate)
            spoken += seconds; spent += elapsed
            print(String(format: "%5.2f s audio in %5.2f s (RTF %.2f)  %@", seconds, elapsed, seconds > 0 ? elapsed / seconds : 0.0, sentence.text))
            all += samples
        }
        print(String(format: "total %.1f s audio in %.1f s, RTF %.3f", spoken, spent, spoken > 0 ? spent / spoken : 0.0))
        var data = Data()
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        let pcm = all.map { Int16(max(-1, min(1, $0)) * 32767) }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + pcm.count * 2).littleEndian)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16).littleEndian); append(UInt16(1).littleEndian); append(UInt16(1).littleEndian)
        append(UInt32(Kokoro.sampleRate).littleEndian); append(UInt32(Kokoro.sampleRate * 2).littleEndian); append(UInt16(2).littleEndian); append(UInt16(16).littleEndian)
        data.append(contentsOf: Array("data".utf8)); append(UInt32(pcm.count * 2).littleEndian)
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: output)
    }

    /// `--tts-tokens <model folder> <file> [sentences]`: the GPU voice's front end (`KokoroTokenizer`) on each line of
    /// the file (or each of Read Aloud's sentences in it, as `--tts` speaks them),
    /// one `norm: <text after the rule FSTs>` and one `ids: <token IDs>` line each, to compare with sherpa-onnx's own
    /// (`KOKORO_DEBUG=1 TVBoxProbe --tts …` logs its "After normalizing" text and "Sentence n tokens").
    public static func printTokens(_ args: [String]) throws {
        let tokenizer = try KokoroTokenizer(folder: URL(fileURLWithPath: args[0]))
        let text = try String(contentsOfFile: args[1], encoding: .utf8)
        let pieces = args.count > 2 ? NovelSpeechText.sentences(in: text).map(\.text) : text.split(separator: "\n").map(String.init)
        for line in pieces {
            print("norm: \(tokenizer.normalized(String(line)))")
            print("ids: \(tokenizer.tokens(String(line)).map(String.init).joined(separator: " "))")
        }
    }
}

#else
/// Apple TV: no ONNX Runtime, so no Kokoro; the reader reads with the system voice.
public final class KokoroVoice: @unchecked Sendable {
    public let sampleRate = Kokoro.sampleRate
    public let speakerCount = 0
    public init(folder: URL, threads: Int) throws { throw KokoroError.unavailable }
    public func speak(_ text: String, speaker: Int, speed: Float = 1) -> [Float]? { nil }
}
#endif

public enum KokoroError: LocalizedError, Sendable {
    case missingModel, load, download(String), corrupt(String), unavailable

    public var errorDescription: String? {
        switch self {
        case .missingModel: L10n.text("The voice model isn't downloaded.")
        case .load: L10n.text("The voice model couldn't be loaded.")
        case .download(let name): L10n.text("Couldn't download %@.", name)
        case .corrupt(let name): L10n.text("The download of %@ was damaged.", name)
        case .unavailable: L10n.text("The voice model isn't available.")
        }
    }
}

/// The Kokoro model on this device: downloaded once from the app's CDN (the same `models.json` as the upscaling
/// models, kind "kokoro": entry `kokoro-zh-v1_1-mlx` where `Kokoro.usesGPU`, else `kokoro-zh-v1_1`), file by file with each file's SHA-256 checked, into
/// Application Support. A download cut short keeps the files that arrived whole and goes on from there.
@MainActor @Observable public final class KokoroModel {
    public static let shared = KokoroModel()
    /// The GPU model holds MLX's weights (model.safetensors, half precision) where the CPU one holds sherpa-onnx's
    /// model.onnx; the voices and text files are the same.
    public nonisolated static let modelID = Kokoro.usesGPU ? "kokoro-zh-v1_1-mlx" : "kokoro-zh-v1_1"

    public enum State: Equatable, Sendable {
        case missing
        /// 0–1.
        case downloading(Double)
        case ready
        case failed(String)
    }

    public private(set) var state: State
    /// The download's size in bytes, once the catalog has been read.
    public private(set) var downloadSize: Int64?
    /// Bytes downloaded so far, while downloading.
    public private(set) var downloadedBytes: Int64 = 0
    /// The download's speed in bytes a second, smoothed; nil until it has run for a moment.
    public private(set) var bytesPerSecond: Double?
    @ObservationIgnored private var speedSample: (time: ContinuousClock.Instant, bytes: Int64)?
    @ObservationIgnored private var task: Task<Void, Never>?

    private init() { state = Self.installed != nil ? .ready : .missing }

    nonisolated static var root: URL { URL.applicationSupportDirectory.appending(path: "Voices", directoryHint: .isDirectory) }
    nonisolated static var folder: URL { root.appending(path: modelID, directoryHint: .isDirectory) }
    nonisolated static var partial: URL { root.appending(path: modelID + ".partial", directoryHint: .isDirectory) }

    /// The model's folder once every file is there.
    public nonisolated static var installed: URL? {
        let marker = folder.appending(path: ".complete")
        return FileManager.default.fileExists(atPath: marker.path) ? folder : nil
    }

    public var isReady: Bool { state == .ready }

    /// Starts the download, or does nothing while one runs or the model is here.
    public func download() {
        guard task == nil, Self.installed == nil else {
            if Self.installed != nil { state = .ready }
            return
        }
        state = .downloading(0)
        downloadedBytes = 0
        bytesPerSecond = nil
        speedSample = nil
        task = Task {
            defer { task = nil }
            do {
                try await Self.fetch { [weak self] done, total in
                    Task { @MainActor in
                        guard let self, case .downloading = self.state else { return }
                        self.downloadSize = total
                        self.downloadedBytes = done
                        self.measureSpeed(done)
                        self.state = .downloading(total > 0 ? min(1, Double(done) / Double(total)) : 0)
                    }
                }
                state = .ready
            } catch is CancellationError {
                state = .missing
            } catch {
                state = .failed(error.localizedDescription)
                Diagnostics.shared.record(.warning, "readaloud", "voice model not downloaded: \(Diagnostics.describe(error))")
            }
        }
    }

    /// Folds a new byte count into `bytesPerSecond` about twice a second (files already on the device count too,
    /// so the first sample only starts the clock).
    private func measureSpeed(_ bytes: Int64) {
        let now = ContinuousClock.now
        guard let sample = speedSample else { speedSample = (now, bytes); return }
        let elapsed = (now - sample.time) / .seconds(1)
        guard elapsed >= 0.5 else { return }
        let speed = Double(max(0, bytes - sample.bytes)) / elapsed
        bytesPerSecond = bytesPerSecond.map { $0 * 0.7 + speed * 0.3 } ?? speed
        speedSample = (now, bytes)
    }

    public func cancel() {
        task?.cancel()
        task = nil
        if case .downloading = state { state = .missing }
    }

    /// Deletes the model (Settings, or the panel's Remove).
    public func remove() {
        cancel()
        try? FileManager.default.removeItem(at: Self.root)
        state = .missing
    }

    public nonisolated static func size() -> Int64 {
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    /// Reads the catalog's size for the model, to show before downloading.
    public func loadSize() async {
        guard downloadSize == nil, let model = try? await Self.catalogEntry() else { return }
        downloadSize = model.files.reduce(0) { $0 + Int64($1.size) }
    }

    // MARK: Downloading

    struct Catalog: Decodable {
        struct File: Decodable { let path: String; let name: String; let size: Int; let sha256: String }
        struct Model: Decodable { let id: String; let kind: String; let files: [File] }
        let models: [Model]
    }

    private nonisolated static func catalogEntry() async throws -> Catalog.Model {
        var request = URLRequest(url: AIUpscaleModels.catalogURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await BoundedHTTPData.load(request, session: URLSession.shared, maximumBytes: 4_000_000)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw KokoroError.download(AIUpscaleModels.catalogURL.lastPathComponent) }
        guard let model = try JSONDecoder().decode(Catalog.self, from: data).models.first(where: { $0.id == modelID && $0.kind == "kokoro" }) else {
            throw KokoroError.unavailable
        }
        return model
    }

    private nonisolated static func fetch(progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        let model = try await catalogEntry()
        let manager = FileManager.default
        try manager.createDirectory(at: partial, withIntermediateDirectories: true)
        let total = model.files.reduce(Int64(0)) { $0 + Int64($1.size) }
        var done: Int64 = 0
        progress(0, total)
        // A file over the CDN's upload limit comes in parts: entries sharing a `name`, each with its own path and
        // checksum, joined in catalog order once all are here.
        for file in model.files {
            let staged = (file.path as NSString).lastPathComponent
            guard AIUpscaleModels.isInside(file.name), !file.name.contains("/"), !staged.isEmpty, staged != ".complete" else {
                throw KokoroError.corrupt(file.name)
            }
            let destination = partial.appending(path: staged)
            // Whole files from an earlier try stay.
            if let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size == file.size,
               (try? sha256(of: destination)) == file.sha256 {
                done += Int64(file.size)
                progress(done, total)
                continue
            }
            try? manager.removeItem(at: destination)
            guard let url = URL(string: file.path, relativeTo: AIUpscaleModels.catalogURL)?.absoluteURL else { throw KokoroError.download(file.name) }
            let base = done
            let temporary = try await FileDownload.run(url) { written in progress(base + written, total) }
            defer { try? manager.removeItem(at: temporary) }
            try Task.checkCancellation()
            let size = (try? temporary.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? -1
            let digest = try sha256(of: temporary)
            guard size == file.size, digest == file.sha256 else {
                Diagnostics.shared.record(.warning, "readaloud", "\(staged): got \(size) bytes sha256 \(digest.prefix(12)), expected \(file.size) bytes sha256 \(file.sha256.prefix(12))")
                throw KokoroError.corrupt(file.name)
            }
            try manager.moveItem(at: temporary, to: destination)
            done += Int64(file.size)
            progress(done, total)
        }
        var names: [String] = []
        for file in model.files where !names.contains(file.name) { names.append(file.name) }
        for name in names {
            let parts = model.files.filter { $0.name == name }.map { ($0.path as NSString).lastPathComponent }
            guard parts != [name] else { continue }
            try join(parts.map { partial.appending(path: $0) }, into: partial.appending(path: name))
        }
        try Data().write(to: partial.appending(path: ".complete"))
        try? manager.removeItem(at: folder)
        try manager.moveItem(at: partial, to: folder)
        // Not backed up: it downloads again.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = root
        try? excluded.setResourceValues(values)
    }

    /// Joins the parts of a file in order, then removes them.
    nonisolated static func join(_ parts: [URL], into destination: URL) throws {
        let manager = FileManager.default
        let joined = destination.appendingPathExtension("joining")
        try? manager.removeItem(at: joined)
        guard manager.createFile(atPath: joined.path, contents: nil) else { throw KokoroError.corrupt(destination.lastPathComponent) }
        let output = try FileHandle(forWritingTo: joined)
        do {
            for part in parts {
                let input = try FileHandle(forReadingFrom: part)
                defer { try? input.close() }
                while let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty { try output.write(contentsOf: chunk) }
            }
            try output.close()
        } catch {
            try? output.close()
            try? manager.removeItem(at: joined)
            throw error
        }
        try? manager.removeItem(at: destination)
        try manager.moveItem(at: joined, to: destination)
        for part in parts where part != destination { try? manager.removeItem(at: part) }
    }

    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// One file downloaded to a temporary file, with its progress: the model's network file is over 100 MB (Kokoro, and the
/// speech model of Generate Subtitles).
final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Int64) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var moved: URL?
    private let lock = NSLock()

    private init(progress: @escaping @Sendable (Int64) -> Void) { self.progress = progress }

    static func run(_ url: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let download = FileDownload(progress: progress)
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.lock.withLock { download.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
        // The file is gone once this returns: keep it.
        let kept = FileManager.default.temporaryDirectory.appending(path: "kokoro-" + UUID().uuidString)
        if (try? FileManager.default.moveItem(at: location, to: kept)) != nil { lock.withLock { moved = kept } }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, file) = lock.withLock { () -> (CheckedContinuation<URL, Error>?, URL?) in
            defer { self.continuation = nil }
            return (self.continuation, moved)
        }
        if let error {
            continuation?.resume(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error)
        } else if let file {
            continuation?.resume(returning: file)
        } else {
            continuation?.resume(throwing: KokoroError.download(task.originalRequest?.url?.lastPathComponent ?? "-"))
        }
    }
}
