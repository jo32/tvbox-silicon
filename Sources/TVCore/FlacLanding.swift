import AVFoundation
import Foundation
import os

/// Where a FLAC stream played without exact timing really is after a seek (#6416, #6329).
///
/// A FLAC stream is opened without `AVURLAssetPreferPreciseDurationAndTimingKey` (asked of a stream, it kept songs silent
/// and wedged the media server, #4753), and AVFoundation then seeks by guesswork: it turns the time asked into a byte
/// with a bitrate it estimated, decodes from the first frame after that byte, and gives that frame the time asked,
/// whatever time it holds. The clock then runs seconds ahead of the sound (or behind it) until the next seek, and
/// word-by-word lyrics lead. FLAC frames carry their own sample numbers and decode on their own, so the sound heard just
/// after the seek (`MusicLandingProbe`) is looked for among frames read here around where the guess can have landed;
/// found, its real time is known to the sample.
public enum FlacLanding {
    /// Reads `range` of the stream: its bytes, and the stream's whole length from a 206's Content-Range.
    public typealias Fetch = @Sendable (Range<Int>) async throws -> (data: Data, total: Int?)

    public struct StreamInfo: Sendable, Equatable {
        public var sampleRate: Int
        public var channels: Int
        public var bitsPerSample: Int
        public var maxBlockSize: Int
        public var maxFrameSize: Int
        public var totalSamples: Int
        /// The STREAMINFO block's 34 bytes.
        public var block: [UInt8]
        /// Where the first frame starts, after every metadata block (a cover picture can make that megabytes).
        public var audioStart: Int
    }

    public struct Frame: Sendable, Equatable {
        /// Byte offset in the stream.
        public var offset: Int
        public var firstSample: Int
        public var blockSize: Int
    }

    /// The stream's STREAMINFO and where its audio starts, from its first bytes (`head`); block headers past them are read
    /// with `fetch`. Nil when it isn't FLAC.
    public static func streamInfo(head: Data, fetch: Fetch?) async throws -> StreamInfo? {
        let bytes = [UInt8](head.prefix(42))
        guard bytes.count == 42, bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43, bytes[4] & 0x7F == 0,
              Int(bytes[5]) << 16 | Int(bytes[6]) << 8 | Int(bytes[7]) >= 34 else { return nil }
        let b = Array(bytes[8..<42]).map(Int.init)
        var info = StreamInfo(sampleRate: b[10] << 12 | b[11] << 4 | b[12] >> 4, channels: (b[12] >> 1 & 7) + 1,
                              bitsPerSample: ((b[12] & 1) << 4 | b[13] >> 4) + 1, maxBlockSize: b[2] << 8 | b[3],
                              maxFrameSize: b[7] << 16 | b[8] << 8 | b[9],
                              totalSamples: (b[13] & 0xF) << 32 | b[14] << 24 | b[15] << 16 | b[16] << 8 | b[17],
                              block: Array(bytes[8..<42]), audioStart: 0)
        guard info.sampleRate > 0, info.maxBlockSize >= 16 else { return nil }
        let all = [UInt8](head)
        var offset = 4, last = false, hops = 0
        while !last {
            var header = offset + 4 <= all.count ? Array(all[offset..<offset + 4]) : []
            if header.isEmpty {
                hops += 1
                guard let fetch, hops <= 16 else { return nil }
                header = [UInt8](try await fetch(offset..<offset + 4).data.prefix(4))
                guard header.count == 4 else { return nil }
            }
            last = header[0] & 0x80 != 0
            offset += 4 + (Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3]))
        }
        info.audioStart = offset
        return info
    }

    /// The frame whose header starts at `i` of `bytes` (which start at stream offset `base`), checked by its CRC-8.
    static func frame(in bytes: [UInt8], at i: Int, base: Int, info: StreamInfo) -> (frame: Frame, headerLength: Int)? {
        guard i + 6 <= bytes.count, bytes[i] == 0xFF, bytes[i + 1] & 0xFE == 0xF8 else { return nil }
        let variable = bytes[i + 1] & 1 == 1
        let sizeCode = Int(bytes[i + 2] >> 4), rateCode = Int(bytes[i + 2] & 0xF)
        let channelCode = Int(bytes[i + 3] >> 4), depthCode = Int(bytes[i + 3] >> 1 & 7)
        guard sizeCode != 0, rateCode != 15, channelCode <= 10, depthCode != 3, bytes[i + 3] & 1 == 0 else { return nil }
        // The frame (or sample) number, coded as UTF-8 is, up to 7 bytes.
        var j = i + 4
        let lead = bytes[j]
        var extra = 0
        if lead >= 0x80 {
            while extra < 7, lead << extra & 0x80 != 0 { extra += 1 }
            guard (2...7).contains(extra) else { return nil }
            extra -= 1
        }
        guard j + 1 + extra + 3 <= bytes.count else { return nil }
        var number = extra == 0 ? Int(lead) : Int(lead) & (0x3F >> extra)
        for k in 0..<extra {
            let byte = bytes[j + 1 + k]
            guard byte & 0xC0 == 0x80 else { return nil }
            number = number << 6 | Int(byte & 0x3F)
        }
        j += 1 + extra
        var blockSize: Int
        switch sizeCode {
        case 1: blockSize = 192
        case 2...5: blockSize = 576 << (sizeCode - 2)
        case 6: blockSize = Int(bytes[j]) + 1; j += 1
        case 7: blockSize = (Int(bytes[j]) << 8 | Int(bytes[j + 1])) + 1; j += 2
        default: blockSize = 256 << (sizeCode - 8)
        }
        if rateCode == 12 { j += 1 } else if rateCode == 13 || rateCode == 14 { j += 2 }
        guard j < bytes.count, crc8(bytes[i..<j]) == bytes[j] else { return nil }
        // A fixed-size stream numbers its frames, a variable one its samples.
        let first = variable ? number : number * info.maxBlockSize
        return (Frame(offset: base + i, firstSample: first, blockSize: blockSize), j + 1 - i)
    }

    static func crc8(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        var crc: UInt8 = 0
        for byte in bytes {
            crc ^= byte
            for _ in 0..<8 { crc = crc & 0x80 != 0 ? crc << 1 ^ 0x07 : crc << 1 }
        }
        return crc
    }

    /// The longest run of frames in `bytes` that follow each other by their numbers. A header's sync code and CRC-8 can
    /// also turn up inside a frame's audio by chance; such a stray one belongs to no run.
    static func frames(in bytes: [UInt8], base: Int, info: StreamInfo) -> [Frame] {
        var found: [Frame] = []
        var i = 0
        while i + 6 <= bytes.count {
            if bytes[i] == 0xFF, let (frame, _) = frame(in: bytes, at: i, base: base, info: info) { found.append(frame) }
            i += 1
        }
        guard !found.isEmpty else { return [] }
        var length = [Int](repeating: 1, count: found.count), previous = [Int](repeating: -1, count: found.count)
        for k in found.indices {
            for p in stride(from: k - 1, through: 0, by: -1) where found[p].firstSample + found[p].blockSize == found[k].firstSample
                && length[p] + 1 > length[k] {
                length[k] = length[p] + 1
                previous[k] = p
            }
        }
        guard var k = length.indices.max(by: { length[$0] < length[$1] }), length[k] >= 2 else { return [] }
        var run: [Frame] = []
        while k >= 0 { run.append(found[k]); k = previous[k] }
        return run.reversed()
    }

    /// Channel 0 of whole frames, decoded as the player decodes them: the frames after a STREAMINFO of their own, read
    /// by AVAudioFile. Samples as integers of the stream's depth.
    static func decode(_ bytes: ArraySlice<UInt8>, samples: Int, info: StreamInfo) -> [Int32]? {
        guard info.bitsPerSample <= 24 else { return nil }
        var block = info.block
        // Its length and checksum would be the whole song's.
        block[13] &= 0xF0
        for k in 14..<34 { block[k] = 0 }
        var file = Data([0x66, 0x4C, 0x61, 0x43, 0x80, 0, 0, 34])
        file.append(contentsOf: block)
        file.append(contentsOf: bytes)
        let url = FileManager.default.temporaryDirectory.appending(path: "flac-landing-\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: url) }
        guard (try? file.write(to: url)) != nil,
              let audio = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(samples)),
              (try? audio.read(into: buffer)) != nil, let channel = buffer.floatChannelData?[0] else { return nil }
        let scale = Float(1 << (info.bitsPerSample - 1))
        return (0..<Int(buffer.frameLength)).map { Int32((channel[$0] * scale).rounded()) }
    }

    /// Where `needle` starts in `hay`, every sample alike where they overlap (at least 64).
    static func find(_ needle: [Int32], in hay: [Int32]) -> Int? {
        let least = min(64, needle.count)
        guard least >= 16, hay.count >= least else { return nil }
        for j in 0...(hay.count - least) where hay[j] == needle[0] {
            let overlap = min(needle.count, hay.count - j)
            var k = 1
            while k < overlap, hay[j + k] == needle[k] { k += 1 }
            if k == overlap, overlap >= least { return j }
        }
        return nil
    }

    /// The real time of the first of `samples` (channel 0 as the player decoded it, -1...1), which the player's clock
    /// called `clock`: nil when the stream isn't FLAC, the sound is too even to place (silence), or it isn't found in
    /// `budget` bytes around where the player can have landed (by default `readBudget`, which grows with the clock).
    public static func heardTime(of samples: [Float], clock: Double, duration: Double?, budget: Int? = nil,
                                 fetch: @escaping Fetch) async throws -> (seconds: Double, bytesRead: Int)? {
        let headLength = 1 << 16
        let first = try await fetch(0..<headLength)
        var read = first.data.count
        guard let info = try await streamInfo(head: first.data, fetch: fetch), info.bitsPerSample <= 24 else { return nil }
        let rate = Double(info.sampleRate), scale = Float(1 << (info.bitsPerSample - 1))
        let needle = samples.map { Int32(($0 * scale).rounded()) }
        guard needle.count >= 64, Set(needle.prefix(512)).count >= 4 else { return nil }
        // The bitrate a seek is guessed with when the stream opens: that of the frames in its first bytes.
        var head = [UInt8](first.data), headBase = 0
        if info.audioStart + 8192 > head.count {
            head = [UInt8](try await fetch(info.audioStart..<info.audioStart + headLength).data)
            headBase = info.audioStart
            read += head.count
        }
        let opening = frames(in: head, base: headBase, info: info)
        guard let a = opening.first, let b = opening.last, b.firstSample > a.firstSample else { return nil }
        let opened = Double(b.offset - a.offset) / (Double(b.firstSample - a.firstSample) / rate)
        var centers = [info.audioStart + Int(clock * opened)]
        var low = centers[0], high = centers[0]
        // And the whole stream's. A seek after playing a while guesses with what it has read by then, which can be more
        // than either: the loud part of a song takes more bytes a second than its quiet start.
        let seconds = info.totalSamples > 0 ? Double(info.totalSamples) / rate : duration
        var averageRate: Double?
        if let total = first.total, let seconds, seconds > 0 {
            let average = Double(total - info.audioStart) / seconds
            averageRate = average
            centers.append(info.audioStart + Int(clock * average))
            low = min(low, info.audioStart + Int(clock * average * 0.7))
            high = max(high, info.audioStart + Int(clock * average * 1.4))
        }
        let window = max(384 << 10, info.maxFrameSize * 8), step = window - max(32 << 10, info.maxFrameSize * 2)
        let budget = budget ?? readBudget(clock: clock, bytesPerSecond: averageRate, window: window)
        low = max(info.audioStart, low - window)
        high = min(first.total ?? .max, high + window)
        guard high > low else { return nil }
        // Where the opening's bitrate puts it first: a song continued from where it was left (a seek before it plays) lands
        // just there. Then outwards from where the whole stream's puts it, near which a seek while playing lands.
        func distance(_ start: Int, to center: Int) -> Int { abs(start + window / 2 - center) }
        let all = Array(stride(from: low, to: high, by: step))
        let nearest = all.min { distance($0, to: centers[0]) < distance($1, to: centers[0]) }
        let starts = (nearest.map { [$0] } ?? []) + all.filter { $0 != nearest }.sorted { distance($0, to: centers.last!) < distance($1, to: centers.last!) }
        for start in starts {
            guard read + window <= budget else { break }
            try Task.checkCancellation()
            let bytes = [UInt8](try await fetch(start..<start + window).data)
            read += bytes.count
            let run = frames(in: bytes, base: start, info: info)
            guard let firstFrame = run.first, let lastFrame = run.last else { continue }
            let whole = run.dropLast().reduce(0) { $0 + $1.blockSize }
            guard let decoded = decode(bytes[(firstFrame.offset - start)..<(lastFrame.offset - start)], samples: whole, info: info),
                  let index = find(needle, in: decoded) else { continue }
            return (Double(firstFrame.firstSample + index) / rate, read)
        }
        return nil
    }

    /// How many bytes a search may read: enough to look ±25% of the clock either side of where the whole stream's
    /// bitrate puts it, at least 6 MB and at most 16 MB. A fixed 6 MB covered a seek well into a hi-res song only
    /// seconds either side: a 24-bit stream runs 300 KB a second, so 6 MB is ±10 s, while seeks land up to a quarter of
    /// the clock away (29 s → 22.27 s in #6979's log). The seeks left unplaced in #7087's and #7114's logs were all 99 s
    /// or more into a song, and the lyrics then ran seconds off the sound until the next seek (#7087).
    static func readBudget(clock: Double, bytesPerSecond: Double?, window: Int) -> Int {
        let least = 6 << 20, most = 16 << 20
        guard let bytesPerSecond, bytesPerSecond > 0, clock.isFinite, clock > 0 else { return least }
        let wanted = clock * 0.5 * bytesPerSecond + Double(2 * window)
        return min(most, max(least, Int(wanted.rounded(.up))))
    }

    /// Reads ranges of `url` with `headers`. A server answering anything but 206 is not read on: that would be the
    /// whole song.
    public static func httpFetch(_ url: URL, headers: [String: String], session: URLSession = .shared) -> Fetch {
        { range in
            var request = URLRequest(url: url, timeoutInterval: 10)
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
            let (stream, response) = try await session.httpBytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 206 else {
                stream.task.cancel()
                throw URLError(.badServerResponse)
            }
            var data = Data()
            data.reserveCapacity(range.count)
            for try await byte in stream {
                data.append(byte)
                if data.count >= range.count { break }
            }
            stream.task.cancel()
            let total = http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int($0) }
            return (data, total)
        }
    }
}

/// The first sound a player's tap hands over after a seek, for `FlacLanding`: channel 0 from the first buffer that
/// starts at the time asked, and the ones right after it. Written on the audio thread, which never waits for the lock.
public final class MusicLandingProbe: @unchecked Sendable {
    public static let capacity = 4096
    private struct State {
        var target = Double.nan
        var clock = Double.nan
        var next = Double.nan
        var count = 0
        var rate = 44_100.0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: MusicLandingProbe.capacity)

    public init() {}
    deinit { samples.deallocate() }

    func prepare(rate: Double) { state.withLock { $0.rate = rate > 0 ? rate : 44_100 } }

    /// Keeps what the tap hands over next from `target` on (the time a seek asked), dropping anything kept before.
    public func arm(at target: Double) {
        state.withLock { state in
            state.target = target; state.clock = .nan; state.next = .nan; state.count = 0
        }
    }

    public func disarm() { state.withLock { $0.target = .nan } }

    /// The sound kept: the clock time of its first sample, and channel 0; nil until `minimum` samples are in.
    public func take(minimum: Int = 2048) -> (clock: Double, samples: [Float])? {
        state.withLockUnchecked { state in
            guard state.target.isFinite, state.count >= min(minimum, Self.capacity) else { return nil }
            state.target = .nan
            return (state.clock, Array(UnsafeBufferPointer(start: samples, count: state.count)))
        }
    }

    /// Audio thread: float samples, `start` the buffer's clock time.
    func add(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, start: Double) {
        guard frames > 0, start.isFinite else { return }
        _ = state.withLockIfAvailableUnchecked { state in
            guard state.target.isFinite, state.count < Self.capacity else { return }
            if state.count > 0, abs(start - state.next) > 0.005 { state.count = 0 }
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard let buffer = buffers.first, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
            let stride = Int(max(1, buffer.mNumberChannels))
            let available = Int(buffer.mDataByteSize) / 4 / stride
            let count = min(frames, available, Self.capacity - state.count)
            if state.count == 0 {
                // Buffers from before the seek may still come; the ones after it start at the time asked. A seek during
                // playback hands over one buffer of silence first, which says nothing of where it landed.
                guard start >= state.target - 0.05, start <= state.target + 3 else { return }
                var silent = true
                for k in 0..<count where data[k * stride] != 0 { silent = false; break }
                if silent { return }
                state.clock = start
            }
            for k in 0..<count { samples[state.count + k] = data[k * stride] }
            state.count += count
            state.next = start + Double(frames) / state.rate
        }
    }
}
