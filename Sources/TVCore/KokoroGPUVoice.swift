import Foundation
#if canImport(KokoroMLX) && canImport(SherpaOnnxC) && arch(arm64)
import KokoroMLX
import Metal
#endif

/// Something that speaks a sentence in one of Kokoro's voices: the GPU voice where the device has one MLX can use,
/// else sherpa-onnx on the CPU.
public protocol KokoroSpeaking: AnyObject, Sendable {
    /// `text` spoken by `speaker` (an index into `Kokoro.speakers`), as mono samples at `Kokoro.sampleRate`; nil
    /// when there is nothing to say in it. `gpu: false` keeps the GPU voice off the GPU: iOS refuses GPU work from an
    /// app in the background, so it then runs the same model on the CPU. Throws when the model fails (an MLX error).
    func speak(_ text: String, speaker: Int, speed: Float, gpu: Bool) throws -> [Float]?
    /// "GPU" or "CPU, n threads", for the log.
    var summary: String { get }
}

extension KokoroSpeaking {
    public func speak(_ text: String, speaker: Int, speed: Float) throws -> [Float]? {
        try speak(text, speaker: speaker, speed: speed, gpu: true)
    }
}

extension KokoroVoice: KokoroSpeaking {
    public var summary: String { "CPU" }
    public func speak(_ text: String, speaker: Int, speed: Float, gpu: Bool) throws -> [Float]? {
        speak(text, speaker: speaker, speed: speed)
    }
}

extension Kokoro {
    /// Whether this device reads with Kokoro on the GPU (MLX): an Apple silicon GPU of the A14 / M1 generation or
    /// newer. Not the simulator (MLX has no simulator GPU) and not Intel Macs. Decides which model downloads.
    public static let usesGPU: Bool = {
        #if canImport(KokoroMLX) && canImport(SherpaOnnxC) && arch(arm64) && !targetEnvironment(simulator)
        guard ProcessInfo.processInfo.environment["YINGXIA_KOKORO_CPU"] != "1",
              let device = MTLCreateSystemDefaultDevice() else { return false }
        return device.supportsFamily(.apple7)
        #else
        return false
        #endif
    }()

    /// Frees what MLX keeps after the GPU model is let go (its buffer cache).
    public static func releaseGPUMemory() {
        #if canImport(KokoroMLX) && canImport(SherpaOnnxC) && arch(arm64)
        KokoroMLXModel.clearCache()
        #endif
    }

    /// `TVBoxProbe --tts-mlx-errors`: a failing MLX call on the GPU and on the CPU must throw, not stop the process.
    /// (`swift test` covers the CPU; the GPU needs MLX's Metal shaders, which only an xcodebuild build has.)
    public static func checkMLXErrors() {
        #if canImport(KokoroMLX) && canImport(SherpaOnnxC) && arch(arm64)
        for gpu in [true, false] {
            do {
                try KokoroGPUVoice.failingMLXCall(gpu: gpu)
                print("\(gpu ? "GPU" : "CPU"): no error (unexpected)")
            } catch {
                print("\(gpu ? "GPU" : "CPU"): threw \(error.localizedDescription)")
            }
        }
        #else
        print("no MLX in this build")
        #endif
    }

    /// The voice for a downloaded model folder: the GPU one when it holds the MLX weights, else the CPU one. `gpu: false`
    /// loads the MLX weights without the GPU (the app is in the background).
    public static func loadVoice(folder: URL, threads: Int, gpu: Bool = true) throws -> any KokoroSpeaking {
        #if canImport(KokoroMLX) && canImport(SherpaOnnxC) && arch(arm64)
        if FileManager.default.fileExists(atPath: folder.appending(path: "model.safetensors").path) {
            return try KokoroGPUVoice(folder: folder, gpu: gpu)
        }
        #endif
        return try KokoroVoice(folder: folder, threads: threads)
    }
}

#if canImport(KokoroMLX) && canImport(SherpaOnnxC) && arch(arm64)
/// Kokoro v1.1-zh on the GPU: the same model and voices as `KokoroVoice`, run by MLX (`Sources/KokoroMLX`), with
/// sherpa-onnx's text front end ported to Swift (`KokoroTokenizer`). About seven times faster than the CPU on an M5,
/// and a sentence is spoken in one piece (sherpa-onnx speaks each clause on its own).
public final class KokoroGPUVoice: KokoroSpeaking, @unchecked Sendable {
    private let model: KokoroMLXModel
    private let tokenizer: KokoroTokenizer
    /// voices.bin: per speaker, one style row for each token count (510 rows of 256 floats).
    private let voices: Data
    private let rows = 510
    private let lock = NSLock()
    public let speakerCount: Int
    public var summary: String { "GPU" }

    public init(folder: URL, gpu: Bool = true) throws {
        tokenizer = try KokoroTokenizer(folder: folder)
        guard let voices = try? Data(contentsOf: folder.appending(path: "voices.bin"), options: .alwaysMapped) else {
            throw KokoroError.missingModel
        }
        self.voices = voices
        do {
            KokoroMLXModel.limitMemoryCache()
            model = try KokoroMLXModel.load(folder: folder, onGPU: gpu)
        } catch {
            Diagnostics.shared.record(.warning, "readaloud", "Kokoro GPU model not loaded: \(Diagnostics.describe(error))")
            throw KokoroError.load
        }
        speakerCount = voices.count / (rows * model.styleSize * MemoryLayout<Float>.size)
        guard speakerCount > 0 else { throw KokoroError.load }
    }

    public func speak(_ text: String, speaker: Int, speed: Float, gpu: Bool) throws -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        let pieces = pieces(of: text)
        var samples: [Float] = []
        for (index, piece) in pieces.enumerated() {
            var audio = try say(piece, speaker: speaker, speed: speed, gpu: gpu)[...]
            // Each piece comes with half a second of silence at both ends; where two meet, keep a comma's pause.
            if index > 0 { audio = Self.trimmed(audio, start: true) }
            if index < pieces.count - 1 { audio = Self.trimmed(audio, start: false) }
            samples += audio
        }
        return samples.isEmpty ? nil : samples
    }

    /// `audio` with the silence at its start (or end) cut to 0.12 s.
    static func trimmed(_ audio: ArraySlice<Float>, start: Bool) -> ArraySlice<Float> {
        let keep = Kokoro.sampleRate * 12 / 100
        if start {
            guard let first = audio.firstIndex(where: { abs($0) > 0.01 }) else { return audio }
            return audio[max(audio.startIndex, first - keep)...]
        }
        guard let last = audio.lastIndex(where: { abs($0) > 0.01 }) else { return audio }
        return audio[...min(audio.endIndex - 1, last + keep)]
    }

    /// Most tokens spoken in one go. The model's memory grows with the sentence (on an M5, 650 MB at 72 tokens, 1 GB
    /// at 148), so a long sentence is spoken clause by clause, as sherpa-onnx speaks every sentence.
    static let longest = 64

    /// `text` in pieces of at most `longest` tokens, cut after commas and the like; a single longer clause stays whole.
    func pieces(of text: String) -> [String] {
        guard tokenizer.tokens(text).count > Self.longest else { return [text] }
        var clauses: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if "，、；：,;:".contains(character) {
                clauses.append(current)
                current = ""
            }
        }
        if !current.isEmpty { clauses.append(current) }
        var pieces: [String] = []
        for clause in clauses {
            if let last = pieces.last, tokenizer.tokens(last + clause).count <= Self.longest {
                pieces[pieces.count - 1] = last + clause
            } else {
                pieces.append(clause)
            }
        }
        return pieces
    }

    private func say(_ text: String, speaker: Int, speed: Float, gpu: Bool) throws -> [Float] {
        var tokens = tokenizer.tokens(text)
        guard tokens.count > 2 else { return [] }
        // The model takes at most 510 tokens with the PADs.
        if tokens.count > rows {
            tokens = Array(tokens.prefix(rows - 1)) + [0]
        }
        let speaker = min(max(0, speaker), speakerCount - 1)
        let width = model.styleSize
        let row = (speaker * rows + (tokens.count - 2)) * width
        let style: [Float] = voices.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: Float.self)[row..<(row + width)])
        }
        return try model.synthesize(tokens: tokens, style: style, speed: speed, onGPU: gpu)
    }

    /// An MLX failure (a reshape that can't be done) on the GPU or the CPU, as Read Aloud's calls run it: it must
    /// throw, not stop the app (`KokoroGPUVoiceTests`).
    static func failingMLXCall(gpu: Bool) throws {
        try KokoroMLXModel.failingCall(onGPU: gpu)
    }
}
#endif
