import AVFoundation
import Foundation
import Testing
@testable import TVCore

/// A FLAC song made here (AVAudioFile writes FLAC): a quiet opening, then louder noise, so its bitrate changes as a
/// song's does. Its channel 0 as decoded, for the truth.
private struct Song {
    let data: Data
    let channel0: [Int32]
    let seconds: Int

    static let shared = Song(seconds: 40)

    init(seconds: Int) {
        self.seconds = seconds
        let rate = 44_100, frames = rate * seconds
        let url = FileManager.default.temporaryDirectory.appending(path: "flac-landing-test-\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: 2, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        var seed: UInt32 = 7
        for channel in 0..<2 {
            let samples = buffer.int16ChannelData![channel]
            for i in 0..<frames {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let amplitude = i < rate * 8 ? 40 : (i / rate) % 6 < 3 ? 9000 : 2500
                samples[i] = Int16(Int(seed >> 16) % (2 * amplitude + 1) - amplitude)
            }
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: rate,
                                                                   AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16],
                                       commonFormat: .pcmFormatInt16, interleaved: false)
            try file.write(from: buffer)
        } catch { fatalError("FLAC writing: \(error)") }
        data = try! Data(contentsOf: url)
        let read = try! AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let decoded = AVAudioPCMBuffer(pcmFormat: read.processingFormat, frameCapacity: AVAudioFrameCount(read.length))!
        try! read.read(into: decoded)
        channel0 = (0..<Int(decoded.frameLength)).map { Int32((decoded.floatChannelData![0][$0] * 32768).rounded()) }
    }

    /// Serves ranges as a server answering 206 does; counts what was asked for.
    func fetch(counting asked: Counter? = nil) -> FlacLanding.Fetch {
        let data = data
        return { range in
            asked?.add(range.count)
            let upper = min(range.upperBound, data.count)
            return (range.lowerBound < upper ? data.subdata(in: range.lowerBound..<upper) : Data(), data.count)
        }
    }

    func heard(from sample: Int, count: Int = 4096) -> [Float] { channel0[sample..<sample + count].map { Float($0) / 32768 } }
}

/// A hi-res FLAC song (24-bit / 48 kHz noise, about 290 KB a second, as a hi-res stream runs), for seeks far into one.
private struct HiResSong {
    static let rate = 48_000, seconds = 100
    let data: Data
    let channel0: [Int32]

    static let shared = HiResSong()

    private init() {
        let frames = Self.rate * Self.seconds, scale = Float(1 << 23)
        let url = FileManager.default.temporaryDirectory.appending(path: "flac-landing-hires-\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Self.rate), channels: 2, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        var seed: UInt32 = 11
        for channel in 0..<2 {
            let samples = buffer.floatChannelData![channel]
            for i in 0..<frames {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                samples[i] = Float(Int(seed >> 8) - (1 << 23)) / scale * 0.5
            }
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: Self.rate,
                                                                   AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24],
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        } catch { fatalError("FLAC writing: \(error)") }
        data = try! Data(contentsOf: url)
        let read = try! AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let decoded = AVAudioPCMBuffer(pcmFormat: read.processingFormat, frameCapacity: AVAudioFrameCount(read.length))!
        try! read.read(into: decoded)
        channel0 = (0..<Int(decoded.frameLength)).map { Int32((decoded.floatChannelData![0][$0] * scale).rounded()) }
    }

    func fetch() -> FlacLanding.Fetch {
        let data = data
        return { range in
            let upper = min(range.upperBound, data.count)
            return (range.lowerBound < upper ? data.subdata(in: range.lowerBound..<upper) : Data(), data.count)
        }
    }

    func heard(from sample: Int, count: Int = 4096) -> [Float] { channel0[sample..<sample + count].map { Float($0) / Float(1 << 23) } }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    func add(_ count: Int) { lock.lock(); total += count; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return total }
}

@Suite struct FlacLandingTests {
    @Test func readsStreamInfoAndWhereTheAudioStarts() async throws {
        let song = Song.shared
        let info = try #require(try await FlacLanding.streamInfo(head: song.data.prefix(1 << 16), fetch: song.fetch()))
        #expect(info.sampleRate == 44_100)
        #expect(info.channels == 2)
        #expect(info.bitsPerSample == 16)
        #expect(info.totalSamples == 44_100 * song.seconds)
        // The first frame's header is right where the metadata ends.
        let bytes = [UInt8](song.data)
        let first = try #require(FlacLanding.frame(in: bytes, at: info.audioStart, base: 0, info: info))
        #expect(first.frame.firstSample == 0)
    }

    @Test func placesASeekFarIntoAHiResSong() async throws {
        // #7087: a 24-bit stream, seeked 90 s in, its clock 15% short of the sound (seeks land up to a quarter of the clock
        // away). The sound is about 4 MB from where the stream's bitrate puts the clock: past the fixed 6 MB search's
        // reach, within the search's own.
        let song = HiResSong.shared, sample = 90 * HiResSong.rate
        let clock = 90 * 0.85
        let found = try #require(try await FlacLanding.heardTime(of: song.heard(from: sample), clock: clock, duration: nil, fetch: song.fetch()))
        #expect(found.seconds == 90)
        #expect(found.bytesRead <= 16 << 20)
        let fixed = try await FlacLanding.heardTime(of: song.heard(from: sample), clock: clock, duration: nil, budget: 6 << 20, fetch: song.fetch())
        #expect(fixed == nil)
    }

    @Test func notFLAC() async throws {
        let fetch: FlacLanding.Fetch = { range in (Data(repeating: 0x49, count: range.count), 1 << 20) }
        let found = try await FlacLanding.heardTime(of: Song.shared.heard(from: 0), clock: 5, duration: nil, fetch: fetch)
        #expect(found == nil)
    }

}
