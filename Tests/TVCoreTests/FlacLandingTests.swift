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

    @Test func readsBlockHeadersPastTheFirstBytes() async throws {
        let song = Song.shared
        // Only STREAMINFO in hand: every other block header is fetched.
        let all = try #require(try await FlacLanding.streamInfo(head: song.data, fetch: nil))
        let hopped = try #require(try await FlacLanding.streamInfo(head: song.data.prefix(42), fetch: song.fetch()))
        #expect(hopped.audioStart == all.audioStart)
    }

    @Test func findsARunOfFramesInTheMiddleOfTheStream() async throws {
        let song = Song.shared
        let info = try #require(try await FlacLanding.streamInfo(head: song.data, fetch: nil))
        let start = song.data.count / 2
        let window = [UInt8](song.data[start..<start + 200_000])
        let run = FlacLanding.frames(in: window, base: start, info: info)
        #expect(run.count > 5)
        for (a, b) in zip(run, run.dropFirst()) { #expect(b.firstSample == a.firstSample + a.blockSize) }
        // Decoded on their own, they are the song's own samples.
        let first = try #require(run.first), last = try #require(run.last)
        let decoded = try #require(FlacLanding.decode(window[(first.offset - start)..<(last.offset - start)],
                                                     samples: run.dropLast().reduce(0) { $0 + $1.blockSize }, info: info))
        #expect(Array(decoded.prefix(1000)) == Array(song.channel0[first.firstSample..<first.firstSample + 1000]))
    }

    @Test(arguments: [3.0, 12.5, 21.0, 33.3])
    func placesTheSoundHeardWhateverTheClockSays(_ seconds: Double) async throws {
        let song = Song.shared
        let sample = Int(seconds * 44_100)
        // The clock says something else, as after a seek that landed elsewhere: ahead, and behind.
        for clock in [seconds * 1.35, seconds * 0.8] {
            let found = try #require(try await FlacLanding.heardTime(of: song.heard(from: sample), clock: clock, duration: nil,
                                                                    budget: 8 << 20, fetch: song.fetch()))
            #expect(found.seconds == Double(sample) / 44_100)
        }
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

    @Test func searchBudgetGrowsWithTheClock() {
        let window = 384 << 10
        // Early in a song, or with the stream's length unknown: 6 MB, as before.
        #expect(FlacLanding.readBudget(clock: 20, bytesPerSecond: 125_000, window: window) == 6 << 20)
        #expect(FlacLanding.readBudget(clock: 200, bytesPerSecond: nil, window: window) == 6 << 20)
        // A 16-bit stream 180 s in: a quarter of the clock either side.
        #expect(FlacLanding.readBudget(clock: 180, bytesPerSecond: 125_000, window: window) == 11_250_000 + 2 * window)
        // Never more than 16 MB.
        #expect(FlacLanding.readBudget(clock: 250, bytesPerSecond: 300_000, window: window) == 16 << 20)
    }

    @Test func silenceIsNotPlaced() async throws {
        let song = Song.shared
        let found = try await FlacLanding.heardTime(of: [Float](repeating: 0, count: 4096), clock: 10, duration: nil, fetch: song.fetch())
        #expect(found == nil)
    }

    @Test func readsNoMoreThanItsBudget() async throws {
        let song = Song.shared, asked = Counter()
        // Sound that isn't in the song: nothing is found, and the search stops at its budget.
        var other = song.heard(from: 44_100 * 20)
        other.reverse()
        let found = try await FlacLanding.heardTime(of: other, clock: 20, duration: nil, budget: 1 << 20, fetch: song.fetch(counting: asked))
        #expect(found == nil)
        #expect(asked.value <= 1 << 20)
    }

    @Test func notFLAC() async throws {
        let fetch: FlacLanding.Fetch = { range in (Data(repeating: 0x49, count: range.count), 1 << 20) }
        let found = try await FlacLanding.heardTime(of: Song.shared.heard(from: 0), clock: 5, duration: nil, fetch: fetch)
        #expect(found == nil)
    }

    @Test func probeKeepsTheFirstSoundAfterTheSeek() throws {
        let probe = MusicLandingProbe()
        probe.prepare(rate: 44_100)
        let frames = 1024
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        let left = UnsafeMutablePointer<Float>.allocate(capacity: frames), right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        defer { left.deallocate(); right.deallocate() }
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: left)
        list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: right)
        func hand(start: Double, value: (Int) -> Float) {
            for i in 0..<frames { left[i] = value(i); right[i] = 0 }
            probe.add(list.unsafeMutablePointer, frames: frames, start: start)
        }
        probe.arm(at: 30)
        hand(start: 12) { _ in 0.5 }            // from before the seek
        hand(start: 30) { _ in 0 }              // the seek's buffer of silence
        hand(start: 30.07) { Float($0) / 4096 }
        #expect(probe.take() == nil)            // not enough yet
        hand(start: 30.07 + Double(frames) / 44_100) { Float($0 + 1024) / 4096 }
        let kept = try #require(probe.take(minimum: 2048))
        #expect(kept.clock == 30.07)
        #expect(kept.samples.count == 2048)
        #expect(kept.samples[1500] == Float(1500) / 4096)
        // Taken once.
        #expect(probe.take(minimum: 1) == nil)
    }
}
