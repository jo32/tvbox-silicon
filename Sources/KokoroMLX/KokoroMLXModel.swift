// Adapted from mlx-audio-swift (MIT, LICENSE.mlx-audio-swift; UPSTREAM.md), Sources/MLXAudioTTS/Models/StyleTTS2/
// Kokoro/KokoroModel.swift: the network, its forward pass and its weight loading, unchanged. Not taken: Hugging Face
// downloads, the text processors and the voice files. The app makes the token IDs itself (KokoroTokenizer, the same
// front end sherpa-onnx runs for Kokoro v1.1-zh) and picks the style vector from the model's voices.bin.
// Yingxia: every MLX call goes through `run` (GPU or CPU, MLX's errors thrown instead of stopping the app).
import Foundation
@preconcurrency import MLX
import MLXNN

/// Kokoro (StyleTTS 2 + iSTFTNet) on the GPU through MLX.
public final class KokoroMLXModel: Module, @unchecked Sendable {
    let config: KokoroConfig

    @ModuleInfo var bert: Albert
    @ModuleInfo(key: "bert_encoder") var bertEncoder: Linear
    @ModuleInfo var predictor: KokoroProsodyPredictor
    @ModuleInfo(key: "text_encoder") var textEncoder: KokoroTextEncoder
    @ModuleInfo var decoder: KokoroDecoder

    public var sampleRate: Int { config.sampleRate }
    /// The style vector's length (acoustic + prosodic halves).
    public var styleSize: Int { config.styleDim * 2 }

    private init(config: KokoroConfig) {
        self.config = config
        _bert = ModuleInfo(wrappedValue: Albert(config: config.plbert, vocabSize: config.nToken))
        _bertEncoder = ModuleInfo(wrappedValue: Linear(config.plbert.hiddenSize, config.hiddenDim), key: "bert_encoder")
        _predictor = ModuleInfo(wrappedValue: KokoroProsodyPredictor(
            styleDim: config.styleDim, dHid: config.hiddenDim,
            nLayers: config.nLayer, maxDur: config.maxDur, dropout: 0.0
        ))
        _textEncoder = ModuleInfo(wrappedValue: KokoroTextEncoder(
            channels: config.hiddenDim, kernelSize: config.textEncoderKernelSize,
            depth: config.nLayer, nSymbols: config.nToken
        ), key: "text_encoder")
        _decoder = ModuleInfo(wrappedValue: KokoroDecoder(config: config))
    }

    /// Keeps MLX's buffer cache small: Read Aloud makes one sentence at a time, and the cache otherwise grows to
    /// gigabytes on a Mac (2.7 GB measured), memory a phone can't spare.
    public static func limitMemoryCache(bytes: Int = 64 << 20) {
        MLX.GPU.set(cacheLimit: bytes)
    }

    /// Yingxia: runs `body` on the GPU or on the CPU, with MLX's errors thrown (`MLXError`) instead of passed to MLX's
    /// default handler, which calls `fatalError`. iOS refuses GPU work from an app in the background: reloading the
    /// voice there stopped the app (12-12). Every MLX call of the model goes through here.
    public static func run<R>(onGPU: Bool, _ body: () throws -> R) throws -> R {
        try Device.withDefaultDevice(onGPU ? .gpu : .cpu) {
            try withError { try body() }
        }
    }

    /// Yingxia: gives back what MLX keeps for reuse once the model is gone (Read Aloud frees it in the background).
    public static func clearCache() {
        Memory.clearCache()
    }

    /// Yingxia: a call that fails (ten numbers reshaped to 3 x 7) through `run`, for the tests.
    public static func failingCall(onGPU: Bool) throws {
        _ = try run(onGPU: onGPU) {
            let samples = MLXArray(Array(repeating: Float(0), count: 10)).reshaped([3, 7])
            MLX.eval(samples)
            return samples.shape
        }
    }

    /// Loads `config.json` and `model.safetensors` (hexgrad's checkpoint with PyTorch's names,
    /// Scripts/read-aloud/convert-mlx.py) from `folder`. The weights serve both devices afterwards (unified memory).
    public static func load(folder: URL, onGPU: Bool = true) throws -> KokoroMLXModel {
        let config = try JSONDecoder().decode(KokoroConfig.self, from: Data(contentsOf: folder.appending(path: "config.json")))
        return try run(onGPU: onGPU) {
            let model = KokoroMLXModel(config: config)
            let weights = try MLX.loadArrays(url: folder.appending(path: "model.safetensors"))
            try model.update(parameters: ModuleParameters.unflattened(model.sanitize(weights: weights)), verify: .noUnusedKeys)
            model.train(false)
            MLX.eval(model.parameters())
            return model
        }
    }

    /// Speech for `tokens` (the model's token IDs with the PAD, 0, at both ends) in the voice `style` (`styleSize`
    /// floats: the voice's row for this many tokens), as mono samples at `sampleRate`, made on the GPU or the CPU.
    public func synthesize(tokens: [Int32], style: [Float], speed: Float = 1, onGPU: Bool = true) throws -> [Float] {
        try Self.run(onGPU: onGPU) {
            let ids = MLXArray(tokens).reshaped([1, tokens.count])
            let refS = MLXArray(style).reshaped([1, style.count])
            let (audio, _) = try self(inputIds: ids, refS: refS, speed: speed)
            let samples = audio.asType(.float32).reshaped([-1])
            // Checked before the samples are read: an array that failed to evaluate has no data to read.
            try withError { MLX.eval(samples) }
            if ProcessInfo.processInfo.environment["KOKORO_PEAK"] == "1" {
                print("  GPU peak \(Memory.peakMemory >> 20) MB for \(tokens.count) tokens, \(Memory.activeMemory >> 20) MB held")
                Memory.peakMemory = 0
            }
            return samples.asArray(Float.self)
        }
    }

    // MARK: - Forward pass (upstream)

    func callAsFunction(inputIds: MLXArray, refS: MLXArray, speed: Float = 1.0) throws -> (audio: MLXArray, predDur: MLXArray) {
        let seqLen = inputIds.shape[inputIds.ndim - 1]
        let inputLengths = MLXArray([Int32(seqLen)])
        var textMask = MLXArray(Array(0..<Int32(seqLen))).reshaped([1, -1])
        textMask = (textMask + 1) .> inputLengths.reshaped([-1, 1])

        let attMask = MLXArray(1) - textMask.asType(.int32)
        let (bertOut, _) = bert(inputIds, attentionMask: attMask)
        let dEn = bertEncoder(bertOut).transposed(0, 2, 1)

        let globalStyle = refS[0..., 128...]
        let acousticStyle = refS[0..., ..<128]

        let d = predictor.textEncoder(dEn, style: globalStyle, textLengths: inputLengths, mask: textMask)
        let (x, _) = predictor.lstm(d)
        let duration = predictor.durationProj(x)
        // Defensive: quantized encoders may produce NaN durations for certain inputs.
        // Cap at maxFramesPerPhoneme to prevent OOM from garbage int32 casts.
        let maxFramesPerPhoneme = 100
        let durRaw = MLX.sigmoid(duration).sum(axis: -1) / speed
        let durSafe = nanToNum(durRaw, nan: 1.0)
        let predDur = MLX.clip(MLX.round(durSafe), min: 1, max: Float(maxFramesPerPhoneme)).asType(.int32)[0]

        // Yingxia: an MLX error so far is thrown here, before the durations are read (see `run`).
        try withError { MLX.eval(predDur) }
        let durArray: [Int32] = predDur.asArray(Int32.self)
        var indices = [MLXArray]()
        for (i, n) in durArray.enumerated() {
            let count = min(max(Int(n), 0), maxFramesPerPhoneme)
            if count > 0 {
                indices.append(MLX.repeated(MLXArray(Int32(i)), count: count))
            }
        }

        // All durations collapsed to zero — return silence instead of crashing on empty concat
        guard !indices.isEmpty else {
            let silence = MLXArray.zeros([1, 1])
            return (silence, predDur)
        }
        let allIndices = MLX.concatenated(indices, axis: 0)

        let predAlnTrg = MLXArray.zeros([inputIds.shape[1], allIndices.shape[0]])
        predAlnTrg[allIndices, MLXArray(Array(0..<Int32(allIndices.shape[0])))] = MLXArray(Float(1))
        let predAln = predAlnTrg.expandedDimensions(axis: 0)

        let en = MLX.matmul(d.transposed(0, 2, 1), predAln)
        let (f0Pred, nPred) = predictor.predict(en, globalStyle)

        let tEn = textEncoder(inputIds, inputLengths: inputLengths, mask: textMask)
        let asr = MLX.matmul(tEn, predAln)

        let audio = decoder(asr, f0Pred, nPred, acousticStyle)
        return (audio[0], predDur)
    }

    // MARK: - Weight sanitization (upstream)

    func sanitize(weights: [String: MLXArray]) -> [String: MLXArray] {
        let hasPackedQuantizedWeights = weights.keys.contains {
            $0.hasSuffix(".scales") || $0.hasSuffix(".biases")
        }
        let needsConvTranspose = !hasPackedQuantizedWeights

        var result = [String: MLXArray]()
        for (k, v) in weights {
            if k.contains("position_ids") { continue }

            var nk = k

            // LSTM: remap reverse FIRST to avoid partial match with forward keys
            nk = nk.replacingOccurrences(of: ".weight_ih_l0_reverse", with: ".Wx_backward")
            nk = nk.replacingOccurrences(of: ".weight_hh_l0_reverse", with: ".Wh_backward")
            nk = nk.replacingOccurrences(of: ".bias_ih_l0_reverse", with: ".bias_ih_backward")
            nk = nk.replacingOccurrences(of: ".bias_hh_l0_reverse", with: ".bias_hh_backward")
            nk = nk.replacingOccurrences(of: ".weight_ih_l0", with: ".Wx_forward")
            nk = nk.replacingOccurrences(of: ".weight_hh_l0", with: ".Wh_forward")
            nk = nk.replacingOccurrences(of: ".bias_ih_l0", with: ".bias_ih_forward")
            nk = nk.replacingOccurrences(of: ".bias_hh_l0", with: ".bias_hh_forward")

            nk = nk.replacingOccurrences(of: ".gamma", with: ".weight")
            nk = nk.replacingOccurrences(of: ".beta", with: ".bias")
            nk = nk.replacingOccurrences(of: ".alpha1.", with: ".alpha1_")
            nk = nk.replacingOccurrences(of: ".alpha2.", with: ".alpha2_")

            var value = v
            if needsConvTranspose {
                if (nk.contains("F0_proj.weight") || nk.contains("N_proj.weight")) && v.ndim == 3 {
                    value = v.transposed(0, 2, 1)
                } else if nk.contains("noise_convs") && nk.hasSuffix(".weight") && v.ndim == 3 {
                    value = v.transposed(0, 2, 1)
                } else if nk.hasSuffix("weight_v") && v.ndim == 3 {
                    let (o, h, w) = (v.shape[0], v.shape[1], v.shape[2])
                    if !(o >= h && o >= w && h == w) {
                        value = v.transposed(0, 2, 1)
                    }
                }
            }

            result[nk] = value
        }
        return result
    }
}
