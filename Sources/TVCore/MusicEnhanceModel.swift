import Accelerate
import AVFoundation
import CoreML
import Foundation

/// Music Enhance (#10307): estimates what MP3 compression threw away, with Apollo (Kai Li and Yi Luo, 16.5M parameters),
/// a network trained on music at 24 to 128 kbps. It is an estimate, never the lost sound itself.
///
/// Only for MP3s of 128 kbps and less. Measured on nine songs against their originals (Docs/music-enhance.md): there
/// nearly every song came closer to the original in the range people hear; at 192 kbps and above the untouched MP3 is.
///
/// The network guesses loudness far better than timing, so below the MP3's cut-off its loudness goes on the MP3's own
/// phase, and only above it, where the MP3 has nothing, is the sound all its own. It runs on the Neural Engine (allowed in
/// the background, unlike the GPU), two seconds of sound at a time, so memory stays the same for a song of any length.
public actor MusicEnhanceModel {
    public static let shared = MusicEnhanceModel()
    public nonisolated static let modelID = "music-enhance-apollo"
    /// The highest bitrate it is used at, in kbps, with room for a variable one read as slightly more.
    public nonisolated static let highestBitrate = 130

    public nonisolated static func suits(_ format: MusicAudioFormat) -> Bool {
        guard format.codec == .mp3, let bitrate = format.bitrate, bitrate > 0 else { return false }
        return bitrate <= highestBitrate && (format.sampleRate ?? 44_100) == 44_100
    }

    /// Where an encoder at this bitrate stops keeping sound, in Hz (LAME's own low-pass).
    nonisolated static func cutoff(bitrate: Int) -> Double {
        switch bitrate {
        case ..<80: 11_000
        case ..<112: 15_000
        default: 16_500
        }
    }

    // The network's own transform: 20 ms windows, half overlapping.
    static let window = 882, hop = 441, bins = 442
    static let bandWidths = Array(repeating: 5, count: 79) + [47]
    /// Frames in one run (two seconds), and how many at each end only give it context: it looks 54 frames to each side.
    static let frames = 201, margin = 54

    private var model: MLModel?
    private var idle: Task<Void, Never>?

    /// Making the copy takes longer than playing the song.
    public struct TooSlow: Error {}
    /// Runs timed before deciding that, after the first, which also loads the network.
    private static let timedRuns = 8

    /// The enhanced copy of `song`, written to `target` (Apple Lossless, .m4a: AAC at 256 kbps took back
    /// half of what was gained at 128 kbps). `mayRun` is asked before every second of
    /// sound; while it says no, this waits with the network out of memory.
    public func enhance(_ song: URL, bitrate: Int, to target: URL, model file: URL, mayRun: @Sendable () -> Bool) async throws {
        defer { rest() }
        let source = try SongReader(song)
        let staging = target.deletingLastPathComponent().appending(path: UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 2,
                                           AVEncoderBitDepthHintKey: 16]
            let out = try AVAudioFile(forWriting: staging, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            var stream = SpectralStream(cutoff: Self.cutoff(bitrate: bitrate))
            var ended = false, runs = 0, spent = Duration.zero
            let clock = ContinuousClock()
            while !ended {
                try Task.checkCancellation()
                while !mayRun() {
                    close()
                    // Loading the network again isn't the device being slow: the timing starts over.
                    if runs <= Self.timedRuns { runs = 0; spent = .zero }
                    try await Task.sleep(for: .seconds(10))
                }
                let model = try open(file)
                let part = try source.read(Self.hop * (Self.frames - 2 * Self.margin))
                ended = part[0].isEmpty
                let made = try autoreleasepool { try stream.push(part, last: ended) { spectrum in
                    let start = clock.now
                    let clean = try Self.run(model, spectrum)
                    if runs > 0 { spent += clock.now - start }
                    runs += 1
                    return clean
                } }
                let sound = Double((Self.frames - 2 * Self.margin) * Self.hop) / 44_100
                if runs == Self.timedRuns + 1, spent > .seconds(sound * Double(Self.timedRuns)) { throw TooSlow() }
                try Self.write(made, to: out)
            }
        }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: staging, to: target)
    }

    public func close() {
        idle?.cancel(); idle = nil
        model = nil
    }

    private func open(_ file: URL) throws -> MLModel {
        idle?.cancel()
        if let model { return model }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        let opened = try MLModel(contentsOf: file, configuration: configuration)
        model = opened
        return opened
    }

    private func rest() {
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { await self?.close() }
        }
    }

    private static func write(_ channels: [[Float]], to file: AVAudioFile) throws {
        guard let count = channels.first?.count, count > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)), let data = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        for channel in 0..<2 {
            var low: Float = -1, high: Float = 1
            vDSP_vclip(channels[channel], 1, &low, &high, data[channel], 1, vDSP_Length(count))
        }
        try file.write(from: buffer)
    }

    /// The network on one run of `frames` frames: `[channel][real, imaginary][bin][frame]`, laid out flat, in and out. Each
    /// band goes in at unit power with its level beside it as a logarithm, because the plain values overflow half precision.
    private static func run(_ model: MLModel, _ spectrum: [Float]) throws -> [Float] {
        let spec = try MLMultiArray(shape: [2, 2, NSNumber(value: bins), NSNumber(value: frames)], dataType: .float32)
        let level = try MLMultiArray(shape: [2, NSNumber(value: bandWidths.count), NSNumber(value: frames)], dataType: .float32)
        spec.withUnsafeMutableBufferPointer(ofType: Float.self) { to, _ in
            level.withUnsafeMutableBufferPointer(ofType: Float.self) { levels, _ in
                for channel in 0..<2 {
                    var bin = 0
                    for (band, width) in bandWidths.enumerated() {
                        for frame in 0..<frames {
                            var power: Float = 1.1920929e-07
                            for part in 0..<2 { for at in bin..<bin + width { let v = spectrum[index(channel, part, at, frame)]; power += v * v } }
                            let size = power.squareRoot()
                            levels[(channel * bandWidths.count + band) * frames + frame] = log(size)
                            for part in 0..<2 { for at in bin..<bin + width { let i = index(channel, part, at, frame); to[i] = spectrum[i] / size } }
                        }
                        bin += width
                    }
                }
            }
        }
        let answer = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["spec": spec, "level": level]))
        guard let clean = answer.featureValue(for: "clean")?.multiArrayValue, clean.count == spectrum.count else { throw AIUpscaleError.unknownModel(modelID) }
        return MLShapedArray<Float>(converting: clean).scalars
    }

    static func index(_ channel: Int, _ part: Int, _ bin: Int, _ frame: Int) -> Int { ((channel * 2 + part) * bins + bin) * frames + frame }

    // MARK: The song as a stream of spectra

    /// Sound in, sound out, both in pieces: transforms it, hands the network overlapping runs, mixes its answer with the MP3
    /// and transforms back. Holds two runs' worth at most.
    struct SpectralStream {
        let cutoff: Double
        /// Samples not yet transformed; starts with half a window of silence so the first frame is centred on the first sample.
        private var waiting = [[Float]](repeating: [Float](repeating: 0, count: MusicEnhanceModel.window / 2), count: 2)
        /// Spectra `[channel][frame]`, real then imaginary, from `margin` frames before the next one to give out.
        private var spectra = [[[Float]]](repeating: [], count: 2)
        private var tail = [[Float]](repeating: [Float](repeating: 0, count: MusicEnhanceModel.window), count: 2)
        /// Half a window of the output is before the song begins.
        private var skip = MusicEnhanceModel.window / 2
        private var received = 0, given = 0
        private let transform = Transform()
        private let blend: [Float]
        /// What the squared windows of two overlapping frames add up to.
        private let overlap = (0..<MusicEnhanceModel.hop).map { i -> Float in
            let c = cos(2 * Float.pi * Float(i) / Float(MusicEnhanceModel.window))
            return 0.5 + 0.5 * c * c
        }

        init(cutoff: Double) {
            self.cutoff = cutoff
            let edge = Int(cutoff / 44_100 * Double(MusicEnhanceModel.window)) - 3
            // 0: the MP3's phase. 1: all the network's. Over six bins, about 300 Hz.
            blend = (0..<MusicEnhanceModel.bins).map { min(1, max(0, Float($0 - edge) / 6)) }
            let silent = [Float](repeating: 0, count: MusicEnhanceModel.bins * 2)
            for channel in 0..<2 { spectra[channel] = Array(repeating: silent, count: MusicEnhanceModel.margin) }
        }

        mutating func push(_ samples: [[Float]], last: Bool, network: ([Float]) throws -> [Float]) rethrows -> [[Float]] {
            typealias M = MusicEnhanceModel
            received += samples[0].count
            for channel in 0..<2 {
                waiting[channel] += samples[channel]
                // The end: silence enough to bring out the last samples and give the last frames their context.
                if last { waiting[channel] += [Float](repeating: 0, count: M.window + M.hop * M.margin) }
                var at = 0
                while at + M.window <= waiting[channel].count {
                    spectra[channel].append(transform.forward(waiting[channel][at..<at + M.window]))
                    at += M.hop
                }
                waiting[channel].removeFirst(at)
            }
            var out: [[Float]] = [[], []]
            let step = M.frames - 2 * M.margin
            while spectra[0].count >= M.frames || last && spectra[0].count > M.margin * 2 {
                let real = min(M.frames, spectra[0].count), giving = min(step, real - 2 * M.margin)
                var flat = [Float](repeating: 0, count: 4 * M.bins * M.frames)
                for channel in 0..<2 { for frame in 0..<real { for part in 0..<2 { for bin in 0..<M.bins {
                    flat[M.index(channel, part, bin, frame)] = spectra[channel][frame][part * M.bins + bin]
                } } } }
                let clean = try network(flat)
                for channel in 0..<2 {
                    for frame in M.margin..<M.margin + giving {
                        var mixed = spectra[channel][frame]
                        for bin in 0..<M.bins {
                            let re = mixed[bin], im = mixed[M.bins + bin]
                            let newRe = clean[M.index(channel, 0, bin, frame)], newIm = clean[M.index(channel, 1, bin, frame)]
                            let own = (re * re + im * im).squareRoot(), size = (newRe * newRe + newIm * newIm).squareRoot()
                            let scale = own > 1e-9 ? size / own : 0, b = blend[bin]
                            mixed[bin] = re * scale * (1 - b) + newRe * b
                            mixed[M.bins + bin] = im * scale * (1 - b) + newIm * b
                        }
                        let wave = transform.inverse(mixed)
                        for i in 0..<M.window { tail[channel][i] += wave[i] }
                        out[channel] += (0..<M.hop).map { tail[channel][$0] / overlap[$0] }
                        tail[channel].removeFirst(M.hop)
                        tail[channel] += [Float](repeating: 0, count: M.hop)
                    }
                    spectra[channel].removeFirst(giving)
                }
            }
            let drop = min(skip, out[0].count)
            skip -= drop
            let count = min(out[0].count - drop, received - given)
            given += count
            return out.map { Array($0[drop..<drop + count]) }
        }
    }

    /// The transform the network was trained on: 882 samples under a Hann window, both ways.
    final class Transform {
        private let toSpectrum: OpaquePointer, toWave: OpaquePointer
        private let hann: [Float]

        init() {
            let n = MusicEnhanceModel.window
            hann = (0..<n).map { 0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(n)) }
            // 882 = 2 · 3² · 7²: not a length vDSP's fast transforms take, so it runs as Bluestein's at a power of two.
            toSpectrum = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.length), .FORWARD)!
            toWave = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.length), .INVERSE)!
            chirpRe = (0..<n).map { Float(cos(Double.pi * Double($0 * $0 % (2 * n)) / Double(n))) }
            chirpIm = (0..<n).map { Float(sin(Double.pi * Double($0 * $0 % (2 * n)) / Double(n))) }
            var re = [Float](repeating: 0, count: Self.length), im = re
            for i in 0..<n {
                re[i] = chirpRe[i]; im[i] = chirpIm[i]
                if i > 0 { re[Self.length - i] = chirpRe[i]; im[Self.length - i] = chirpIm[i] }
            }
            filterRe = re; filterIm = im
            var outRe = re, outIm = im
            vDSP_DFT_Execute(toSpectrum, re, im, &outRe, &outIm)
            filterRe = outRe; filterIm = outIm
        }

        deinit { vDSP_DFT_DestroySetup(toSpectrum); vDSP_DFT_DestroySetup(toWave) }

        private static let length = 2048
        private let chirpRe: [Float], chirpIm: [Float]
        private var filterRe: [Float], filterIm: [Float]

        /// Real then imaginary, `bins` of each.
        func forward(_ samples: ArraySlice<Float>) -> [Float] {
            var x = Array(samples)
            vDSP.multiply(x, hann, result: &x)
            let (re, im) = dft(x, [Float](repeating: 0, count: x.count))
            return Array(re[0..<MusicEnhanceModel.bins]) + im[0..<MusicEnhanceModel.bins]
        }

        func inverse(_ spectrum: [Float]) -> [Float] {
            let n = MusicEnhanceModel.window, bins = MusicEnhanceModel.bins
            // The inverse of a real signal's spectrum is the forward transform of its conjugate, over n.
            var re = [Float](repeating: 0, count: n), im = re
            for bin in 0..<bins {
                re[bin] = spectrum[bin]; im[bin] = -spectrum[bins + bin]
                if bin > 0, bin < n / 2 { re[n - bin] = spectrum[bin]; im[n - bin] = spectrum[bins + bin] }
            }
            im[0] = 0; im[n / 2] = 0
            return vDSP.multiply(vDSP.multiply(1 / Float(n), dft(re, im).0), hann)
        }

        private func dft(_ re: [Float], _ im: [Float]) -> ([Float], [Float]) {
            let n = re.count
            var aRe = [Float](repeating: 0, count: Self.length), aIm = aRe, bRe = aRe, bIm = aRe
            for i in 0..<n {
                aRe[i] = re[i] * chirpRe[i] + im[i] * chirpIm[i]
                aIm[i] = im[i] * chirpRe[i] - re[i] * chirpIm[i]
            }
            vDSP_DFT_Execute(toSpectrum, aRe, aIm, &bRe, &bIm)
            for i in 0..<Self.length {
                aRe[i] = bRe[i] * filterRe[i] - bIm[i] * filterIm[i]
                aIm[i] = bRe[i] * filterIm[i] + bIm[i] * filterRe[i]
            }
            vDSP_DFT_Execute(toWave, aRe, aIm, &bRe, &bIm)
            var outRe = [Float](repeating: 0, count: n), outIm = outRe
            for i in 0..<n {
                outRe[i] = (bRe[i] * chirpRe[i] + bIm[i] * chirpIm[i]) / Float(Self.length)
                outIm[i] = (bIm[i] * chirpRe[i] - bRe[i] * chirpIm[i]) / Float(Self.length)
            }
            return (outRe, outIm)
        }
    }

    /// The song decoded a piece at a time as 44.1 kHz stereo, a mono one on both sides.
    private final class SongReader {
        private let file: AVAudioFile
        init(_ url: URL) throws {
            file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            guard file.processingFormat.sampleRate == 44_100, (1...2).contains(file.processingFormat.channelCount) else { throw AIUpscaleError.unknownModel(MusicEnhanceModel.modelID) }
        }

        /// Up to `count` samples a channel; empty at the end.
        func read(_ count: Int) throws -> [[Float]] {
            guard file.framePosition < file.length,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)) else { return [[], []] }
            try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
            guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return [[], []] }
            let left = Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
            return [left, buffer.format.channelCount > 1 ? Array(UnsafeBufferPointer(start: data[1], count: Int(buffer.frameLength))) : left]
        }
    }
}
