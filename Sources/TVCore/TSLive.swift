import Foundation

/// A continuous MPEG-TS stream over plain HTTP (an IPTV relay's `/rtp/...`, `.php` or `.ts` channel): one response that
/// never ends and has no Content-Length. AVPlayer plays MPEG-TS only inside HLS and asks such a link for a byte range
/// first, so it gives up at once (CoreMedia -12939, "byte range and no content length"). The stream is read as it
/// arrives, cut at picture keyframes into runs of packets, and each run is repackaged and served as live HLS exactly
/// as `FLVLive` does with an FLV stream (`FLVLiveSession`), sound AVPlayer can't decode (MP2) converted on the way.
public enum TSLive {
    /// Starts reading the stream and returns the address of its HLS master playlist once its first run is repackaged.
    /// `trusting` accepts the server's certificate whatever it is, for a link AVPlayer refused over it. With
    /// `renew`, a stream whose connection ends after it played goes on from the address it gives in the same
    /// playlist, as `FLVLive.open` does; without it the playlist stops growing and the player waits for good.
    /// `renewsAtEnd` false renews only after the network dropped, not when the server ended the response.
    public static func open(_ url: URL, headers: [String: String], trusting: Bool = false,
                            renew: FLVLive.Renew? = nil, renewsAtEnd: Bool = true) async throws -> URL {
        try await open(url, headers: headers, trusting: trusting, renew: renew, renewsAtEnd: renewsAtEnd, store: .shared)
    }

    static func open(_ url: URL, headers: [String: String], trusting: Bool = false, renew: FLVLive.Renew? = nil,
                     renewsAtEnd: Bool = true, store: RemuxStore) async throws -> URL {
        try Task.checkCancellation()
        let session = FLVLiveSession(url: url, headers: headers, device: RemuxSession.device(), cutter: TSCutter(),
                                     trusting: trusting, renew: renew, renewsAtEnd: renewsAtEnd)
        store.add(session)
        return try await withTaskCancellationHandler {
            do {
                try await session.start()
                try Task.checkCancellation()
                let base = try await RemuxServer.shared.base()
                try Task.checkCancellation()
                return base.appending(path: "\(session.id)/master.m3u8")
            } catch {
                store.remove(session.id)?.close()
                throw error
            }
        } onCancel: {
            store.remove(session.id)?.close()
        }
    }

    /// What `open` throws when the bytes aren't MPEG-TS packets.
    public struct NotTS: LocalizedError {
        public var errorDescription: String? { "not MPEG-TS" }
    }
}

/// Turns a live stream's bytes, as they arrive, into runs that `HLSRemux.repackage` makes fragmented MP4 of: each a
/// complete little file of its own that begins at a picture keyframe.
protocol LiveCutter {
    /// The name the stream's log lines use (`flv`, `ts`).
    var name: String { get }
    mutating func feed(_ data: Data) throws -> [FLVSegmenter.Run]
    /// Ready for the same stream from a new connection (`FLVLive.Renew`): returns the run the old one left under way.
    mutating func resume() -> FLVSegmenter.Run?
}

/// FLV tags (`FLVTagReader`) cut by `FLVSegmenter`.
struct FLVCutter: LiveCutter {
    var name: String { "flv" }
    private var reader = FLVTagReader()
    private var segmenter = FLVSegmenter()
    mutating func feed(_ data: Data) throws -> [FLVSegmenter.Run] {
        do { return try reader.append(data).compactMap { segmenter.add($0) } }
        catch FLVTagReader.Failure.notFLV { throw FLVLive.NotFLV() }
    }
    mutating func resume() -> FLVSegmenter.Run? {
        let tail = segmenter.finish()
        reader = FLVTagReader()
        segmenter = .resuming(after: segmenter.lastEnd)
        return tail
    }
}

/// Cuts MPEG-TS packets into runs that each begin with the stream's PAT and PMT and a picture keyframe (a packet with
/// the random access indicator, or a PES whose first bytes carry an IDR or parameter sets), and last at least `minimum`
/// seconds by the PTS of the picture (or of the sound, in a stream without one). Times that jump begin a discontinuity.
struct TSCutter: LiveCutter {
    var name: String { "ts" }
    var minimum: Double = 2
    /// A run is cut without a keyframe after this long (a stream with very rare keyframes).
    var maximum: Double = 10
    /// Bytes read without finding packets before the stream is taken for something else.
    static let searchLimit = 64 << 10

    private var pending = Data()
    private var searched = 0
    private var synced = false
    private var pat: Data?, pmt: Data?
    private var pmtPID: Int?
    private var clockPID: Int?
    private var videoHEVC = false
    private var hasVideo = false
    private var boundedPIDs: Set<Int> = []
    private struct PES {
        var header = Data()
        var remaining: Int?
        var packets = Data()
    }
    private var pendingPES: [Int: PES] = [:]
    /// Tracks whose PES packets have no length: they go into runs as they come, whatever the next tables say.
    private var unboundedPIDs: Set<Int> = []
    private var run = Data()
    private var runStart: Int64?
    private var lastPTS: Int64?
    private var videoContinuity = TSContinuity()
    private var videoLosses = 0
    private var reportedVideoContinuity = false
    /// The tables came again since the last packet of the picture: how a segment begins.
    private var tablesSent = false
    private var reportedJoin = false
    private var started = false
    private var pendingDiscontinuity = false

    mutating func feed(_ data: Data) throws -> [FLVSegmenter.Run] {
        pending.append(data)
        var runs: [FLVSegmenter.Run] = []
        var offset = pending.startIndex
        while pending.endIndex - offset >= 188 {
            if pending[offset] != 0x47 || (pending.endIndex - offset >= 376 && pending[offset + 188] != 0x47) {
                // Lost (or not yet found) the packet boundary: look for two sync bytes 188 apart.
                synced = false
                offset += 1
                searched += 1
                if searched > Self.searchLimit, !started { throw TSLive.NotTS() }
                continue
            }
            synced = true
            if let closed = packet(pending[offset..<offset + 188]) { runs.append(closed) }
            offset += 188
        }
        pending = Data(pending[offset...])
        return runs
    }

    mutating func resume() -> FLVSegmenter.Run? {
        let tail = started ? lastPTS.flatMap { cut(end: $0) } : nil
        var fresh = TSCutter()
        fresh.minimum = minimum; fresh.maximum = maximum; fresh.pendingDiscontinuity = true
        self = fresh
        return tail
    }

    /// Adds one packet; returns the run it closes, if it does.
    private mutating func packet(_ bytes: Data) -> FLVSegmenter.Run? {
        let base = bytes.startIndex
        let pid = Int(bytes[base + 1] & 0x1F) << 8 | Int(bytes[base + 2])
        if pid == 0x1FFF { return nil }
        let unitStart = bytes[base + 1] & 0x40 != 0
        let control = (bytes[base + 3] >> 4) & 0x03
        var payload = base + 4
        var randomAccess = false
        if control & 0x02 != 0 {
            let length = Int(bytes[base + 4])
            if length > 0, base + 5 < bytes.endIndex { randomAccess = bytes[base + 5] & 0x40 != 0 }
            payload = base + 5 + length
        }
        var videoGap = false
        var afterTables = false
        if hasVideo, pid == clockPID {
            let reset = control & 0x02 != 0 && bytes[base + 4] > 0 && bytes[base + 5] & 0x80 != 0
            if control & 0x01 != 0, payload < bytes.endIndex {
                videoGap = videoContinuity.missing(counter: Int(bytes[base + 3] & 0x0F), discontinuity: reset)
                afterTables = tablesSent; tablesSent = false
            } else if reset { videoContinuity.reset() }
        }
        guard control & 0x01 != 0, payload < bytes.endIndex else {
            if started {
                if pendingPES[pid] != nil { pendingPES[pid]?.packets.append(bytes) }
                else { run.append(bytes) }
            }
            return nil
        }
        let body = bytes[payload...]
        if pid == 0, unitStart {
            pat = Data(bytes)
            pmtPID = Self.programMap(body)
            tablesSent = true
            return nil
        }
        if let pmtPID, pid == pmtPID, unitStart {
            pmt = Data(bytes)
            if let streams = Self.streams(body) {
                if let video = streams.first(where: { Self.videoTypes.contains($0.type) }) {
                    if clockPID != video.pid { videoContinuity = TSContinuity() }
                    clockPID = video.pid; hasVideo = true; videoHEVC = video.type == 0x24
                    // Private PES also carries DVB AC-3 (stream type 0x06).
                    boundedPIDs = Set(streams.filter { Self.audioTypes.contains($0.type) || $0.type == 0x06 }.map(\.pid))
                        .subtracting(unboundedPIDs)
                    pendingPES = pendingPES.filter { boundedPIDs.contains($0.key) }
                } else if let audio = streams.first(where: { Self.audioTypes.contains($0.type) }) {
                    clockPID = audio.pid; hasVideo = false
                    boundedPIDs.removeAll()
                    pendingPES.removeAll()
                }
            }
            return nil
        }
        if boundedPIDs.contains(pid) {
            if started { appendPES(bytes, payload: body, pid: pid, starts: unitStart) }
            return nil
        }
        guard let clockPID, pid == clockPID, unitStart, let pts = Self.pts(body) else {
            if videoGap { videoLosses += 1 }
            if started { run.append(bytes) }
            return nil
        }
        let key = !hasVideo || randomAccess || Self.keyframe(body, hevc: videoHEVC)
        // A relay that joins separately made segments into one stream sends counters that begin again at every join,
        // with nothing missing: the tables come again, then a keyframe that follows the last picture in time. Taken
        // for a loss, every run of such a stream would be discarded and it would never play.
        if videoGap, key, afterTables, let last = lastPTS, abs(Self.difference(pts, last)) <= 90_000 {
            videoGap = false
            if !reportedJoin {
                Diagnostics.shared.record(.info, "remux", "ts live continuity counters begin again at a keyframe after the tables: joined segments, not a loss")
                reportedJoin = true
            }
        }
        var closed: FLVSegmenter.Run?
        if let last = lastPTS, started {
            let step = Self.difference(pts, last)
            if step < -90_000 || step > 15 * 90_000 {
                // The times began again or jumped (the relay reconnected to its source): a discontinuity.
                if videoGap { videoLosses += 1 }
                closed = cut(end: last)
                pendingDiscontinuity = true
                pendingPES.removeAll()
                started = false
            }
        }
        if !started {
            guard key, let pat, let pmt else { return closed }
            started = true
            run = pat + pmt
            runStart = pts
        } else if let begun = runStart, closed == nil {
            let elapsed = Double(Self.difference(pts, begun)) / 90_000
            if (key && elapsed >= minimum) || elapsed >= maximum {
                // At a boundary the missing bytes may belong to either side; don't publish either as intact.
                if videoGap { videoLosses += 1 }
                closed = cut(end: pts)
                if closed == nil, pendingDiscontinuity, !key {
                    // A maximum-length cut need not be a keyframe. After damage, discard until one arrives so
                    // sound cannot run ahead while the decoder waits for a picture.
                    started = false; run = Data(); runStart = nil; lastPTS = pts
                    return nil
                }
                run = (pat ?? Data()) + (pmt ?? Data())
                runStart = pts
            }
        }
        if videoGap { videoLosses += 1 }
        lastPTS = pts
        run.append(bytes)
        return closed
    }

    /// A picture keyframe can arrive between two TS packets of the same audio PES. Only completed PES packets
    /// go into a run, so the next run gets the whole packet instead of leaving an unreadable tail in both.
    private mutating func appendPES(_ packet: Data, payload: Data, pid: Int, starts: Bool) {
        let previous = pendingPES.removeValue(forKey: pid)
        guard var pes = starts ? PES() : previous else { return }
        pes.packets.append(packet)
        if let remaining = pes.remaining {
            pes.remaining = remaining - payload.count
        } else {
            // An adaptation field can leave only part of the six-byte PES header in the first TS packet.
            let received = pes.header.count
            pes.header.append(payload.prefix(6 - received))
            if pes.header.count == 6 {
                guard pes.header.starts(with: [0, 0, 1]) else { return }
                let length = Int(pes.header[4]) << 8 | Int(pes.header[5])
                guard length > 0 else {
                    // Unbounded: no end to wait for, so this track goes into runs as it comes, as every track did
                    // before lengths were followed.
                    unboundedPIDs.insert(pid); boundedPIDs.remove(pid)
                    run.append(pes.packets)
                    return
                }
                pes.remaining = length + 6 - received - payload.count
            }
        }
        if let remaining = pes.remaining, remaining <= 0 { run.append(pes.packets) }
        else { pendingPES[pid] = pes }
    }

    private mutating func cut(end: Int64) -> FLVSegmenter.Run? {
        guard let begun = runStart, run.count > 376 else { return nil }
        if videoLosses > 0 {
            // A damaged picture PES may freeze the decoder while sound continues. Drop both tracks for this run,
            // then restart the player timeline at the next intact run's keyframe.
            Diagnostics.shared.record(.warning, "remux", "ts live discarding segment with received video continuity gaps=\(videoLosses)")
            videoLosses = 0
            reportedVideoContinuity = true
            pendingDiscontinuity = true
            pendingPES.removeAll()
            run = Data()
            return nil
        } else if hasVideo && !reportedVideoContinuity {
            Diagnostics.shared.record(.info, "remux", "ts live checking received video continuity before cutting")
            reportedVideoContinuity = true
        }
        let duration = max(0.04, Double(Self.difference(end, begun)) / 90_000)
        let closed = FLVSegmenter.Run(file: run, start: UInt32(truncatingIfNeeded: begun / 90), duration: duration,
                                      discontinuity: pendingDiscontinuity, tsStart: begun)
        pendingDiscontinuity = false
        run = Data()
        return closed
    }

    // MARK: Parsing

    static let videoTypes: Set<UInt8> = [0x01, 0x02, 0x10, 0x1B, 0x24]
    static let audioTypes: Set<UInt8> = [0x03, 0x04, 0x0F, 0x11, 0x81, 0x87]

    /// A PTS minus another, across the 33-bit wrap.
    static func difference(_ a: Int64, _ b: Int64) -> Int64 {
        var value = (a - b) & ((1 << 33) - 1)
        if value >= 1 << 32 { value -= 1 << 33 }
        return value
    }

    /// The section a payload starting with a pointer field holds.
    private static func section(_ payload: Data) -> Data? {
        guard let pointer = payload.first else { return nil }
        let start = payload.startIndex + 1 + Int(pointer)
        guard start + 3 <= payload.endIndex else { return nil }
        let length = Int(payload[start + 1] & 0x0F) << 8 | Int(payload[start + 2])
        return Data(payload[start..<min(payload.endIndex, start + 3 + length)])
    }

    /// The PMT's PID, from the PAT: the first program that isn't the network one.
    static func programMap(_ payload: Data) -> Int? {
        guard let section = section(payload), section.count >= 12, section[0] == 0x00 else { return nil }
        var index = 8
        while index + 4 <= section.count - 4 {
            let program = Int(section[index]) << 8 | Int(section[index + 1])
            let pid = Int(section[index + 2] & 0x1F) << 8 | Int(section[index + 3])
            if program != 0 { return pid }
            index += 4
        }
        return nil
    }

    /// The elementary streams a PMT lists: their stream types and PIDs.
    static func streams(_ payload: Data) -> [(type: UInt8, pid: Int)]? {
        guard let section = section(payload), section.count >= 16, section[0] == 0x02 else { return nil }
        let info = Int(section[10] & 0x0F) << 8 | Int(section[11])
        var index = 12 + info
        var result: [(type: UInt8, pid: Int)] = []
        while index + 5 <= section.count - 4 {
            let type = section[index]
            let pid = Int(section[index + 1] & 0x1F) << 8 | Int(section[index + 2])
            let length = Int(section[index + 3] & 0x0F) << 8 | Int(section[index + 4])
            result.append((type, pid))
            index += 5 + length
        }
        return result
    }

    /// The PTS of a PES that starts in this payload.
    static func pts(_ payload: Data) -> Int64? {
        let p = payload.startIndex
        guard payload.count >= 14, payload[p] == 0, payload[p + 1] == 0, payload[p + 2] == 1,
              payload[p + 7] & 0x80 != 0, payload[p + 8] >= 5 else { return nil }
        // PTS occupies five bytes of the declared optional PES header, not the packet's elementary payload.
        let b = (9...13).map { Int64(payload[p + $0]) }
        return (b[0] >> 1 & 0x07) << 30 | b[1] << 22 | (b[2] >> 1) << 15 | b[3] << 7 | b[4] >> 1
    }

    /// Whether the first bytes of a picture's PES hold an IDR (or IRAP) picture or the parameter sets before one.
    static func keyframe(_ payload: Data, hevc: Bool) -> Bool {
        let p = payload.startIndex
        guard payload.count > 9 else { return false }
        var index = p + 9 + Int(payload[p + 8])
        while index + 3 < payload.endIndex {
            if payload[index] == 0, payload[index + 1] == 0, payload[index + 2] == 1 {
                let header = payload[index + 3]
                if hevc {
                    let type = (header >> 1) & 0x3F
                    if (16...21).contains(type) || (32...34).contains(type) { return true }
                } else {
                    let type = header & 0x1F
                    if type == 5 || type == 7 { return true }
                }
                index += 3
            } else {
                index += 1
            }
        }
        return false
    }
}

/// Continuity of payload-bearing packets for one PID. A repeated counter may be a retransmitted packet;
/// an explicit discontinuity starts a fresh sequence.
struct TSContinuity {
    private var last: Int?
    mutating func reset() { last = nil }
    mutating func missing(counter: Int, discontinuity: Bool) -> Bool {
        defer { last = counter }
        guard !discontinuity, let last else { return false }
        return counter != last && counter != ((last + 1) & 15)
    }
}
