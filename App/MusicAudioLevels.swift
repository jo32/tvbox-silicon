import AVFoundation
import Accelerate
import os
import TVCore

/// How loud the song is as it plays, read from the player's own audio: a processing tap on the playing item's audio track
/// keeps one level every 50 ms of the song, keyed by the song's time, so a jump back finds what was heard there. It reads
/// before the volume, so a muted player still has a waveform. Only while a view asks (`begin`/`end`): the Studio player's
/// wave. Taps see file streams; an HLS stream gives nothing, and the wave then moves on its own.
@MainActor final class MusicAudioLevels {
    static let shared = MusicAudioLevels()
    /// Seconds of song per level.
    nonisolated static let bin = 0.05

    private var watchers = 0
    private weak var tapped: AVPlayerItem?
    private var store = MusicLevelStore()

    func begin(_ player: AVPlayer) {
        watchers += 1
        attach(player.currentItem)
    }

    func end() { watchers = max(0, watchers - 1) }

    /// The player was given `item` (MusicPlaybackSession.setItem).
    func playing(_ item: AVPlayerItem) {
        if watchers > 0 { attach(item) }
    }

    /// Levels 0–1 for `count` stretches of `span` seconds from `start`, nil for a stretch nothing was heard in.
    func levels(from start: Double, span: Double, count: Int) -> [Double?] {
        store.levels(from: start, span: span, count: count)
    }

    /// The last `count` stretches of `span` seconds before `time`, or nil when none of them was heard.
    func recent(endingAt time: Double, count: Int, span: Double) -> [Double]? {
        guard time.isFinite else { return nil }
        let levels = levels(from: time - Double(count) * span, span: span, count: count)
        guard levels.contains(where: { $0 != nil }) else { return nil }
        return levels.map { $0 ?? 0 }
    }

    /// The level store reads `item` through its one tap, which Sound's processing shares (MusicSoundController).
    private func attach(_ item: AVPlayerItem?) {
        guard let item, item !== tapped else { return }
        tapped = item
        let store = MusicLevelStore()
        self.store = store
        MusicSoundController.shared.listen(to: item, with: store)
    }
}

/// One song's levels: written on the audio thread, read on the main one.
final class MusicLevelStore: MusicAudioListener, @unchecked Sendable {
    /// Each 50 ms's level (0-1), and the loudest RMS so far, which a new level is measured against. A level is kept as it
    /// was measured: measured again against a later, louder peak, the bars already played shrank while you watched.
    private struct Heard: Sendable { var levels: [Int: Float] = [:]; var loudest: Float = 0 }
    private let table = OSAllocatedUnfairLock(initialState: Heard())
    // Set in prepare, on the audio thread, before any audio comes.
    private var rate = 44_100.0
    private var readable = true

    func prepare(_ format: AudioStreamBasicDescription) {
        rate = format.mSampleRate > 0 ? format.mSampleRate : 44_100
        readable = format.mFormatID == kAudioFormatLinearPCM && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mBitsPerChannel == 32
    }

    /// The loudness (RMS, all channels) of each 50 ms of `list`, which starts `start` seconds into the song.
    func add(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, start: Double) {
        guard readable, frames > 0, start.isFinite, start >= 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let step = max(1, Int(rate * MusicAudioLevels.bin))
        var offset = 0
        while offset < frames {
            let count = min(step, frames - offset)
            var sum: Float = 0, used: Float = 0
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let channels = Int(max(1, buffer.mNumberChannels))
                guard Int(buffer.mDataByteSize) / 4 >= (offset + count) * channels else { continue }
                var rms: Float = 0
                vDSP_rmsqv(data + offset * channels, 1, &rms, vDSP_Length(count * channels))
                sum += rms
                used += 1
            }
            if used > 0 {
                let bin = Int((start + Double(offset) / rate) / MusicAudioLevels.bin)
                let value = sum / used
                table.withLock { heard in
                    // The first measure of a moment stands: the player hands the same audio over again when it starts,
                    // resumes or refills, and measured again against a louder peak, a bar already played shrank.
                    guard heard.levels[bin] == nil else { return }
                    heard.loudest = max(heard.loudest, value)
                    heard.levels[bin] = Float(Self.level(value, top: max(heard.loudest, Self.floor)))
                }
            }
            offset += count
        }
    }

    func levels(from start: Double, span: Double, count: Int) -> [Double?] {
        let bin = MusicAudioLevels.bin
        return table.withLock { heard in
            (0..<max(0, count)).map { index -> Double? in
                let from = start + Double(index) * span
                let first = Int((from / bin).rounded(.down)), last = Int(((from + span) / bin).rounded(.up)) - 1
                guard last >= first else { return nil }
                var loudest: Float?
                for key in first...last { if let value = heard.levels[key] { loudest = max(loudest ?? 0, value) } }
                return loudest.map(Double.init)
            }
        }
    }

    /// RMS to 0-1 on a decibel scale against the song's loudest so far: that is full, 24 dB quieter is nothing. Loud masters
    /// sit near the top of any fixed scale; against their own peak, their verses and choruses differ.
    /// The least peak a level is measured against (-20 dBFS), so a song's quiet opening isn't drawn full height.
    static let floor: Float = 0.1

    static func level(_ rms: Float, top: Float) -> Double {
        let below = 20 * log10(Double(max(rms, 1e-6)) / Double(max(top, 1e-6)))
        return pow(min(1, max(0, (below + 24) / 24)), 1.5)
    }
}
