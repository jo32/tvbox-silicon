import AVFoundation
import Foundation

/// A song's loudness, measured (ITU-R BS.1770) over the whole song or what was heard of it.
public struct MusicLoudnessMeasure: Codable, Equatable, Sendable {
    /// Integrated loudness, LUFS.
    public var lufs: Double
    /// The highest sample, linear (1 = full scale).
    public var peak: Double
    /// Seconds measured.
    public var seconds: Double
    public init(lufs: Double, peak: Double, seconds: Double) { self.lufs = lufs; self.peak = peak; self.seconds = seconds }
}

/// Volume levelling: every song brought to one loudness, as ReplayGain and Sound Check do.
public enum MusicLevelling {
    /// The loudness songs are brought to, LUFS (the level of most streaming services' normalisation).
    public static let target = -14.0
    public static let range = -12.0...6.0
    /// Gain for a song whose loudness isn't known yet, until it has been heard a while.
    public static let unknownGain = -4.0
    /// How much must be heard before the running measure moves the gain.
    public static let warmUp = 8.0
    /// How slowly a first play's gain follows the running measure, seconds (time constant).
    public static let followTau = 3.0
    /// A song heard this far (share of its length) has its measure kept.
    public static let keepShare = 0.9

    /// The gain bringing `measure` to the target, kept in range and so its peak stays under the ceiling.
    public static func gain(for measure: MusicLoudnessMeasure) -> Double {
        var gain = min(range.upperBound, max(range.lowerBound, target - measure.lufs))
        if gain > 0, measure.peak > 0, measure.peak.isFinite {
            let room = -20 * log10(measure.peak) + 20 * log10(MusicEqualizerDesign.ceiling)
            gain = min(gain, max(0, room))
        }
        return gain
    }

    /// The gain from a ReplayGain 2 track gain (whose reference is -18 LUFS), kept in range and under the peak.
    public static func gain(replayGain: Double, peak: Double?) -> Double {
        let lufs = -18 - replayGain
        return gain(for: MusicLoudnessMeasure(lufs: lufs, peak: peak ?? 0, seconds: 0))
    }

    /// "-6.54 dB" → -6.54.
    public static func decibels(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let number = trimmed.lowercased().hasSuffix("db") ? String(trimmed.dropLast(2)) : trimmed
        guard let value = Double(number.trimmingCharacters(in: .whitespaces)), value.isFinite, abs(value) < 60 else { return nil }
        return value
    }

    /// The ReplayGain track gain and peak in a file's metadata (FLAC/Vorbis comments, ID3 TXXX frames, MP4 freeform
    /// atoms all come through as items keyed by their names).
    public static func replayGain(in items: [(key: String, value: String)]) -> (gain: Double, peak: Double?)? {
        var gain: Double?, peak: Double?
        for item in items {
            let key = item.key.uppercased()
            if key.hasSuffix("REPLAYGAIN_TRACK_GAIN") { gain = decibels(item.value) }
            else if key.hasSuffix("REPLAYGAIN_TRACK_PEAK") {
                // Linear, 1 = full scale and occasionally a little over. A bad tag ("inf", an
                // absurd magnitude) is no peak at all: unchecked it clamped positive gain to 0
                // and silently disabled levelling for the song.
                peak = Double(item.value.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite && $0 > 0 && $0 <= 10 ? $0 : nil }
            }
        }
        return gain.map { ($0, peak) }
    }

    /// Reads the ReplayGain tags of `asset`, if any.
    public static func replayGain(of asset: AVAsset) async -> (gain: Double, peak: Double?)? {
        guard let formats = try? await asset.load(.availableMetadataFormats) else { return nil }
        var items: [(key: String, value: String)] = []
        for format in formats {
            guard let metadata = try? await asset.loadMetadata(for: format) else { continue }
            for item in metadata {
                let key = (item.key as? String) ?? item.identifier?.rawValue ?? ""
                guard key.uppercased().contains("REPLAYGAIN"), let value = try? await item.load(.stringValue) else { continue }
                items.append((key, value))
            }
        }
        return replayGain(in: items)
    }

    /// Measures a whole local file (a downloaded song) by decoding it, off the main thread. A few hundred ms for a song.
    public static func measure(file url: URL) async -> MusicLoudnessMeasure? {
        await Task.detached(priority: .utility) { () -> MusicLoudnessMeasure? in
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
                  let reader = try? AVAssetReader(asset: asset) else { return nil }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ])
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            guard reader.startReading(), let meter = MusicLoudnessMeter() else { return nil }
            var prepared = false
            while !Task.isCancelled, let sample = output.copyNextSampleBuffer() {
                if !prepared, let description = CMSampleBufferGetFormatDescription(sample),
                   let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                    meter.prepare(rate: format.mSampleRate, channels: Int(format.mChannelsPerFrame))
                    prepared = true
                }
                guard prepared else { continue }
                MusicAudioBuffers.withList(sample) { list, frames in meter.add(list, frames: frames) }
            }
            return reader.status == .completed ? meter.measure : nil
        }.value
    }
}

/// Reads a sample buffer's audio as an AudioBufferList.
enum MusicAudioBuffers {
    static func withList(_ sample: CMSampleBuffer, _ body: (UnsafeMutablePointer<AudioBufferList>, Int) -> Void) {
        let frames = CMSampleBufferGetNumSamples(sample)
        guard frames > 0 else { return }
        var size = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: &size, bufferListOut: nil,
                                                                bufferListSize: 0, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                                flags: 0, blockBufferOut: nil)
        guard size > 0 else { return }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sample, bufferListSizeNeededOut: nil, bufferListOut: list,
                                                                      bufferListSize: size, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                                      flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                                                                      blockBufferOut: &block) == noErr else { return }
        body(list, frames)
        _ = block
    }
}

/// Songs' measured loudness, by song, in the lookups database (Caches): a few numbers per song, the newest 5,000.
public final class MusicLoudnessStore: Sendable {
    public static let shared = MusicLoudnessStore(database: LookupDatabase.shared)
    static let limit = 5_000
    private let database: Database?

    init(database: Database?) { self.database = database }

    public func measure(for key: String) -> MusicLoudnessMeasure? {
        try? database?.read { db in
            try db.query("SELECT lufs, peak, seconds FROM music_loudness WHERE key = ?", [.text(key)]) { row in
                MusicLoudnessMeasure(lufs: row.double(0), peak: row.double(1), seconds: row.double(2))
            }.first
        }
    }

    public func save(_ measure: MusicLoudnessMeasure, for key: String, now: Date = Date()) {
        guard measure.lufs.isFinite, measure.peak.isFinite else { return }
        database?.writeLater { db in
            try db.execute("INSERT OR REPLACE INTO music_loudness(key, lufs, peak, seconds, saved) VALUES (?, ?, ?, ?, ?)",
                           [.text(key), .real(measure.lufs), .real(measure.peak), .real(measure.seconds), .real(now.timeIntervalSinceReferenceDate)])
            try LookupDatabase.cap("music_loudness", by: "saved", to: Self.limit, db)
        }
    }

    /// The median gain of the songs measured lately: where a song not heard before starts.
    public func typicalGain() -> Double? {
        let gains = (try? database?.read { db in
            try db.query("SELECT lufs, peak FROM music_loudness ORDER BY saved DESC LIMIT 200") { row in
                MusicLevelling.gain(for: MusicLoudnessMeasure(lufs: row.double(0), peak: row.double(1), seconds: 0))
            }
        }) ?? []
        guard gains.count >= 3 else { return nil }
        let sorted = gains.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    /// Waits for the queued writes (tests).
    func flush() { _ = try? database?.read { _ in } }
}

/// Whether two songs cross-fade, and how.
public enum MusicCrossfade {
    /// Equal-power gains at `progress` (0...1) through the fade: the outgoing song's and the incoming one's.
    public static func gains(_ progress: Double) -> (out: Double, in: Double) {
        let p = min(1, max(0, progress))
        return (cos(.pi / 2 * p), sin(.pi / 2 * p))
    }

    /// Whether `next` continues `current` the way an album's tracks do: the same album, in its order. Such songs often
    /// run into each other (live albums, concept albums), and a fade would cut that.
    public static func continuesAlbum(_ current: MusicTrack, _ next: MusicTrack, queue: MusicQueue, shuffled: Bool) -> Bool {
        guard !shuffled else { return false }
        if queue.collection?.kind == .album { return true }
        if let a = current.albumIDs, let b = next.albumIDs, a.contains(where: { b[$0.key] == $0.value }) { return true }
        guard let first = normalized(current.album), !first.isEmpty, first == normalized(next.album) else { return false }
        let artists = Set(current.artists.map { $0.lowercased() })
        return next.artists.contains { artists.contains($0.lowercased()) }
    }

    private static func normalized(_ text: String?) -> String? {
        text?.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Whether the song playing should fade into `next`: songs from catalogs (not a source's chapters), not Repeat One,
    /// not the same album in order, and a song long enough for the fade.
    public static func applies(current: MusicTrack, next: MusicTrack, queue: MusicQueue, shuffled: Bool, repeatOne: Bool,
                               duration: Double?, seconds: Double) -> Bool {
        guard !repeatOne, current.source == nil, next.source == nil, current.id != next.id,
              let duration, duration > seconds * 3 + 10 else { return false }
        return !continuesAlbum(current, next, queue: queue, shuffled: shuffled)
    }

    /// The song's time the fade starts: `seconds` before the end, or once it has gone quiet in its last stretch.
    public static func start(duration: Double, seconds: Double, quietSince: Double?, now: Double) -> Double? {
        let planned = duration - seconds
        if now >= planned { return now }
        // Silence in the last part (a long fade-out, or nothing at all before the end): the music is over.
        if let quietSince, quietSince >= duration - seconds - quietWindow, now - quietSince >= quietWait { return now }
        return nil
    }

    /// How long before the planned fade silence counts, and how long it must last.
    public static let quietWindow = 20.0
    public static let quietWait = 1.5
    /// The next song's player is made this long before the fade, so it starts at once.
    public static let preroll = 6.0
}
