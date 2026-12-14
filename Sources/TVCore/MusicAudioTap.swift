import AVFoundation
import Foundation
import MediaToolbox
import os
import TVMedia

/// Reads a song's audio as it plays (the Studio player's level meter). Called on the audio thread.
public protocol MusicAudioListener: AnyObject, Sendable {
    func prepare(_ format: AudioStreamBasicDescription)
    func add(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, start: Double)
}

/// The sound processor of one song (the C kernel in TVMedia/MusicSound.c): the settings it applies, its levelling gain,
/// its fades. The kernel itself never allocates or locks; this class's lock is taken only off the audio path (by the
/// main thread, and by the tap's prepare callback).
public final class MusicSoundProcessor: @unchecked Sendable {
    private let engine: OpaquePointer
    private struct State {
        var settings: MusicSoundSettings
        var level = 0.0
        var levelTau = 0.0
        /// The rate the parameters were designed for, and the one the audio comes at.
        var rate = 48_000.0
        /// Once it has processed, the kernel stays on for the rest of the song, neutral if everything is switched off:
        /// going back to the untouched sound would take away the look-ahead's delay mid-song.
        var latched = false
    }
    private let state: OSAllocatedUnfairLock<State>

    /// `startsNeutral`: for a song already playing, the processing glides in instead of starting at full.
    public init?(settings: MusicSoundSettings, level: Double = 0, startsNeutral: Bool = false) {
        guard let engine = yx_sound_create() else { return nil }
        self.engine = engine
        state = OSAllocatedUnfairLock(initialState: State(settings: settings, level: level))
        if startsNeutral { yx_sound_start_neutral(engine) }
        push()
    }

    deinit { yx_sound_destroy(engine) }

    public var settings: MusicSoundSettings { state.withLock { $0.settings } }

    public func update(_ settings: MusicSoundSettings) {
        state.withLock { $0.settings = settings }
        push()
    }

    /// The levelling gain for this song, gliding with time constant `tau` seconds (0: at once).
    public func setLevel(_ db: Double, tau: Double = 0) {
        state.withLock { $0.level = db; $0.levelTau = tau }
        push()
    }

    public var level: Double { state.withLock { $0.level } }

    private func push() {
        let current = state.withLock { state -> State in
            if state.settings.processes { state.latched = true }
            return state
        }
        var params = MusicEqualizerDesign.parameters(current.settings, rate: current.rate, level: current.level, levelTau: current.levelTau,
                                                     active: current.latched)
        yx_sound_set_params(engine, &params)
    }

    /// The tap's prepare: designs for the audio's own rate before the first sample.
    func prepare(rate: Double, channels: Int) {
        let changed = state.withLock { state -> Bool in
            guard rate > 0, state.rate != rate else { return false }
            state.rate = rate
            return true
        }
        if changed { push() }
        yx_sound_prepare(engine, rate, Int32(channels))
    }

    func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, start: Double) {
        yx_sound_process(engine, list, Int32(frames), start)
    }

    /// The fade-out set last: its start (song time) and length.
    private let fade = OSAllocatedUnfairLock(initialState: (start: Double.nan, length: 0.0))

    /// This song fades to silence over `duration` seconds from its own time `start`; nil cancels it.
    public func fadeOut(from start: Double?, over duration: Double) {
        fade.withLock { $0 = (start ?? .nan, duration) }
        yx_sound_set_fade_out(engine, start ?? .nan, duration)
    }

    /// Fades to silence within `duration` seconds of song time `time`, carrying on from where a fade under way is: the
    /// same curve, stretched to end sooner, so the level never jumps back up.
    public func fadeAway(at time: Double, within duration: Double) {
        let current = fade.withLock { $0 }
        var progress = 0.0
        if current.start.isFinite, current.length > 0 { progress = min(1, max(0, (time - current.start) / current.length)) }
        guard progress < 1, duration > 0 else { return }
        let length = duration / (1 - progress)
        fadeOut(from: time - progress * length, over: length)
    }
    /// This song fades in over `duration` seconds from its first sound; 0 cancels it.
    public func fadeIn(over duration: Double) { yx_sound_set_fade_in(engine, duration) }

    private static func optional(_ value: Double) -> Double? { value.isFinite ? value : nil }
    /// The song's time just after the audio last processed (it runs ahead of what is heard).
    public var processedTime: Double? { Self.optional(yx_sound_last_time(engine)) }
    /// Since when the song has been silent (below -55 dBFS), nil while it sounds.
    public var quietSince: Double? { Self.optional(yx_sound_quiet_since(engine)) }
    public var firstSound: Double? { Self.optional(yx_sound_first_sound(engine)) }
    /// The limiter's deepest gain reduction since the last read, dB.
    public func takeReduction() -> Double { yx_sound_take_reduction(engine) }
    public var latency: Int { Int(yx_sound_latency(engine)) }
}

/// An ITU-R BS.1770 loudness meter (TVMedia/MusicSound.c), for volume levelling.
public final class MusicLoudnessMeter: @unchecked Sendable {
    private let meter: OpaquePointer
    public init?() {
        guard let meter = yx_loudness_create() else { return nil }
        self.meter = meter
    }
    deinit { yx_loudness_destroy(meter) }
    public func prepare(rate: Double, channels: Int) { yx_loudness_prepare(meter, rate, Int32(channels)) }
    public func add(_ list: UnsafePointer<AudioBufferList>, frames: Int) { yx_loudness_add(meter, list, Int32(frames)) }
    /// LUFS; nil before any block passes the gates.
    public var integrated: Double? { let value = yx_loudness_integrated(meter); return value.isFinite ? value : nil }
    public var peak: Double { yx_loudness_peak(meter) }
    public var seconds: Double { yx_loudness_seconds(meter) }
    public var measure: MusicLoudnessMeasure? {
        integrated.map { MusicLoudnessMeasure(lufs: $0, peak: peak, seconds: seconds) }
    }
}

/// The one processing tap a song's item gets, shared by everything that reads or changes its audio: the sound
/// processor, the loudness meter and the level meter. Without it nothing touches the audio; it is only put on an
/// item that needs it.
public final class MusicAudioTap: @unchecked Sendable {
    public let processor: MusicSoundProcessor
    public let meter: MusicLoudnessMeter?
    private struct Shared {
        var listener: MusicAudioListener?
        var format: AudioStreamBasicDescription?
        var measures: Bool
    }
    private let shared: OSAllocatedUnfairLock<Shared>
    /// Set by prepare on the audio thread before any audio comes: whether the audio is 32-bit float, which every
    /// part here reads.
    private var readable = false
    /// Whether AVFoundation ran the tap (prepare was called): it doesn't for HLS.
    public private(set) var prepared = false
    /// The sound after a seek, for `FlacLanding`.
    public let landing = MusicLandingProbe()

    public init(processor: MusicSoundProcessor, measuresLoudness: Bool) {
        self.processor = processor
        meter = MusicLoudnessMeter()
        shared = OSAllocatedUnfairLock(initialState: Shared(measures: measuresLoudness))
    }

    /// The level meter; called on the main thread.
    public func setListener(_ listener: MusicAudioListener?) {
        let format = shared.withLock { shared -> AudioStreamBasicDescription? in
            shared.listener = listener
            return shared.format
        }
        if let listener, let format { listener.prepare(format) }
    }

    public var listener: MusicAudioListener? { shared.withLock { $0.listener } }

    public func setMeasuresLoudness(_ on: Bool) { shared.withLock { $0.measures = on } }

    fileprivate func prepare(_ format: AudioStreamBasicDescription) {
        readable = format.mFormatID == kAudioFormatLinearPCM && format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
        let rate = format.mSampleRate > 0 ? format.mSampleRate : 44_100
        let channels = Int(max(1, format.mChannelsPerFrame))
        let listener = shared.withLock { shared -> MusicAudioListener? in
            shared.format = format
            return shared.listener
        }
        listener?.prepare(format)
        meter?.prepare(rate: rate, channels: channels)
        processor.prepare(rate: rate, channels: channels)
        landing.prepare(rate: rate)
        prepared = true
    }

    /// The audio thread's part: never waits for the lock; a buffer that finds it taken skips the level meter.
    fileprivate func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, start: Double) {
        guard readable, frames > 0 else { return }
        landing.add(list, frames: frames, start: start)
        let taken = shared.withLockIfAvailable { ($0.listener, $0.measures) }
        if let listener = taken?.0 { listener.add(list, frames: frames, start: start) }
        if taken?.1 ?? true, let meter { meter.add(UnsafePointer(list), frames: frames) }
        processor.process(list, frames: frames, start: start.isFinite ? start : .nan)
    }

    public func makeTap() -> MTAudioProcessingTap? {
        let client = Unmanaged.passRetained(self)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: client.toOpaque(),
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: { tap in Unmanaged<MusicAudioTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, _, format in
                Unmanaged<MusicAudioTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee)
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                var range = CMTimeRange()
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, &range, framesOut) == noErr else { return }
                Unmanaged<MusicAudioTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .process(buffers, frames: Int(framesOut.pointee), start: range.start.seconds)
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap) == noErr,
              let tap else {
            client.release()
            return nil
        }
        return tap
    }

    /// An audio mix running this tap on `track`.
    public func audioMix(for track: AVAssetTrack) -> AVAudioMix? {
        guard let tap = makeTap() else { return nil }
        let input = AVMutableAudioMixInputParameters(track: track)
        input.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [input]
        return mix
    }

    /// Puts the tap on `item`'s first audio track. False when it has none to tap: HLS, whose tracks AVFoundation
    /// doesn't list (nor run a tap on), or a stream that fails to load.
    @MainActor public func install(on item: AVPlayerItem) async -> Bool {
        guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first, let mix = audioMix(for: track) else { return false }
        item.audioMix = mix
        return true
    }
}
