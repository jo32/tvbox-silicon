import AVFoundation
import CryptoKit
import Foundation
import OnnxRuntimeC

/// Music AI Enhance: a network (audioreconstructor 2.0.2, MIT, about 107 MB, downloaded on first use by
/// `AIUpscaleModels`, never bundled) that estimates detail MP3 compression threw away. It is not recovered
/// quality: at 256 kbps and above its own benchmark says keep the MP3, so only lossy songs are enhanced, and
/// the result is a derived file beside the song cache — the kept song itself is never replaced.
///
/// The network hears stereo 44.1 kHz in segments of 131072 samples (about 3 s). A song is enhanced whole, off
/// the playback path, once it is kept in the song cache; playing it again plays the enhanced copy. Nothing
/// runs in the audio render thread.
public actor AudioEnhanceModel {
    public static let shared = AudioEnhanceModel()
    public nonisolated static let modelID = "audioreconstructor-v2.0.2"
    /// Settings › Local Cache › Song Cache: enhance kept lossy songs. Off until asked: the model is large.
    public nonisolated static let key = "musicAIEnhance"
    public nonisolated static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }

    static let sampleRate = 44100.0
    static let segment = 131072
    /// Half a segment: neighbours overlap and crossfade, so no seam is heard every three seconds.
    static let hop = segment / 2

    private var model: OpaquePointer?
    private var idle: Task<Void, Never>?
    private var running: Set<String> = []

    nonisolated static var folder: URL {
        URL.cachesDirectory.appending(path: "YingxiaMusicEnhanced-v1", directoryHint: .isDirectory)
    }

    /// Where `file`'s enhanced copy is (named by the song file's own name, which is already a digest).
    public nonisolated static func enhanced(_ file: URL) -> URL {
        folder.appending(path: file.deletingPathExtension().lastPathComponent + ".wav")
    }

    public nonisolated static func ready(_ file: URL) -> URL? {
        let url = enhanced(file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Enhances `file` in the background if the switch is on and the copy isn't here yet. Fails quietly: the
    /// song plays as it was. One at a time per song; the model downloads first if it isn't here.
    public nonisolated static func prepare(_ file: URL) {
        guard isOn, ready(file) == nil else { return }
        Task(priority: .utility) { try? await shared.enhance(file) }
    }

    public func enhance(_ file: URL) async throws -> URL {
        let target = Self.enhanced(file)
        if FileManager.default.fileExists(atPath: target.path) { return target }
        guard running.insert(file.path).inserted else { return target }
        defer { running.remove(file.path) }
        let modelFile = try await AIUpscaleModels.shared.prepare(Self.modelID)
        let samples = try Self.read(file)
        let enhanced = try run(samples, model: modelFile)
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let staging = Self.folder.appending(path: UUID().uuidString + ".wav")
        try Self.write(enhanced, to: staging)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: staging, to: target)
        Diagnostics.shared.record(.info, "music", "enhanced \(file.lastPathComponent): \(samples.count / 2) samples")
        return target
    }

    /// Deletes every enhanced copy (the switch going off, Clear Song Cache).
    public nonisolated static func removeAll() {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: The network

    /// Interleaved stereo in, interleaved stereo out, at the song's own level: the network is fed peak-normalised
    /// (as its maker does) and the answer is scaled back by that peak (the 2.0.2 fix; 2.0.1 left quiet songs loud).
    func run(_ interleaved: [Float], model file: URL) throws -> [Float] {
        let frames = interleaved.count / 2
        guard frames > 0 else { return interleaved }
        let peak = interleaved.reduce(Float(0)) { max($0, abs($1)) }
        guard peak > 0 else { return interleaved }
        let model = try open(file)
        var out = [Float](repeating: 0, count: interleaved.count)
        var weight = [Float](repeating: 0, count: frames)
        var start = 0
        while true {
            try Task.checkCancellation()
            var input = [Float](repeating: 0, count: 2 * Self.segment)
            for frame in 0..<min(Self.segment, frames - start) {
                input[frame] = interleaved[(start + frame) * 2] / peak
                input[Self.segment + frame] = interleaved[(start + frame) * 2 + 1] / peak
            }
            var answer = [Float](repeating: 0, count: 2 * Self.segment)
            var message = [CChar](repeating: 0, count: 512)
            let failed = YXAudioModelRun(model, "audio", &input, "audio_out", &answer, 2, Int64(Self.segment), &message, message.count)
            guard failed == 0 else { throw Self.failure(message) }
            // Hann crossfade over the overlap; the first and last segment keep full weight at the song's ends.
            for frame in 0..<min(Self.segment, frames - start) {
                let edge = start == 0 && frame < Self.hop || start + Self.segment >= frames && frame >= Self.segment - Self.hop
                let w: Float = edge ? 1 : 0.5 - 0.5 * cos(2 * .pi * Float(frame) / Float(Self.segment))
                out[(start + frame) * 2] += answer[frame] * w
                out[(start + frame) * 2 + 1] += answer[Self.segment + frame] * w
                weight[start + frame] += w
            }
            if start + Self.segment >= frames { break }
            start += Self.hop
        }
        rest()
        for frame in 0..<frames where weight[frame] > 0 {
            out[frame * 2] = min(1, max(-1, out[frame * 2] / weight[frame] * peak))
            out[frame * 2 + 1] = min(1, max(-1, out[frame * 2 + 1] / weight[frame] * peak))
        }
        return out
    }

    private func open(_ file: URL) throws -> OpaquePointer {
        if let model { return model }
        var message = [CChar](repeating: 0, count: 512)
        guard let opened = YXImageModelOpen(file.path, Int32(min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 2))), &message, message.count) else {
            throw Self.failure(message)
        }
        model = opened
        return opened
    }

    public func close() {
        idle?.cancel(); idle = nil
        YXImageModelClose(model); model = nil
    }

    private func rest() {
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { await self?.close() }
        }
    }

    private static func failure(_ message: [CChar]) -> AgentFailure {
        let text = String(decoding: message.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        Diagnostics.shared.record(.warning, "music", "AI enhance failed: \(text)")
        return AgentFailure(.unavailable, L10n.text("This song couldn't be enhanced on this device."))
    }

    // MARK: Reading and writing the song

    /// The whole song as interleaved stereo float at 44.1 kHz, whatever it was kept as.
    static func read(_ file: URL) throws -> [Float] {
        let source = try AVAudioFile(forReading: file)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: true),
              let converter = AVAudioConverter(from: source.processingFormat, to: format) else {
            throw AgentFailure(.unsupported, L10n.text("This song couldn't be enhanced on this device."))
        }
        let capacity = AVAudioFrameCount(Double(source.length) * sampleRate / source.processingFormat.sampleRate) + 4096
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw AgentFailure(.unsupported, L10n.text("This song couldn't be enhanced on this device."))
        }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: buffer, error: &error) { _, outStatus in
            if fed { outStatus.pointee = .endOfStream; return nil }
            fed = true
            outStatus.pointee = .haveData
            guard let chunk = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length)) else { return nil }
            try? source.read(into: chunk)
            return chunk
        }
        guard status != .error, let channels = buffer.floatChannelData else {
            throw AgentFailure(.unsupported, L10n.text("This song couldn't be enhanced on this device."))
        }
        return Array(UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength) * 2))
    }

    static func write(_ interleaved: [Float], to file: URL) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(interleaved.count / 2)),
              let channels = buffer.floatChannelData else {
            throw AgentFailure(.unsupported, L10n.text("This song couldn't be enhanced on this device."))
        }
        buffer.frameLength = AVAudioFrameCount(interleaved.count / 2)
        interleaved.withUnsafeBufferPointer { channels[0].update(from: $0.baseAddress!, count: interleaved.count) }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let out = try AVAudioFile(forWriting: file, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true)
        try out.write(from: buffer)
    }
}
