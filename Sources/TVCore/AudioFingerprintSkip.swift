import Foundation

/// Recognising a series' repeated opening and ending from its sound, on this device: each episode's first and last
/// minutes are fingerprinted and compared with the previous episode's, and the stretch that repeats is offered or
/// skipped like a time the viewer set. The online services only know titles they have times for, which leaves most
/// Chinese sources out; this needs no title match and tells no service what plays. Off unless chosen in Settings ›
/// Playback, and while off nothing is read, stored or changed.
public enum FingerprintSkip {
    public static let enabledKey = "player.fingerprintSkip"
    public static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// How much of each end is read and compared, in seconds.
    public static let window = 240.0
    /// The shortest repeat taken for an opening or ending, and the longest: a longer one is the same content
    /// (a recap, or the same episode), not credits.
    public static let minimumRepeat = 8.0
    public static let maximumRepeat = 180.0
    /// Episodes read for one title while a kind is still undetected, before giving up on it: a series with no
    /// repeated ending must not be read again on every episode for ever.
    public static let maximumAttempts = 12
    /// A video shorter than this has no room for two windows and a middle.
    public static let minimumDuration = 600.0
}

/// One stretch of sound as quantized spectral frames: a frame every quarter second over a half-second window,
/// 24 log-spaced bands, each stored as its contrast with its neighbours so a frame names the shape of its
/// spectrum, not its loudness. Silence and flat noise are zero frames and never match. A 240-second window is
/// about 23 KB; no sound itself is kept.
public struct AudioFingerprint: Codable, Equatable, Sendable {
    public static let bands = 24
    public static let frameDuration = 0.25
    /// Where the stretch starts in the video, in seconds.
    public var start: Double
    /// One signed byte per band per frame, frames in order.
    public var frames: Data

    public init(start: Double, frames: Data) { self.start = start; self.frames = frames }

    public var frameCount: Int { frames.count / Self.bands }

    /// The fingerprint of 16 kHz mono `samples` (what `SpeechAudio` reads), beginning at `start` seconds.
    public init(samples: [Float], start: Double, rate: Int = 16_000) {
        self.start = start
        let window = rate / 2, hop = rate / 4
        guard samples.count >= window else { frames = Data(); return }
        let edges = (0...Self.bands).map { 100.0 * pow(70.0, Double($0) / Double(Self.bands)) }
        var bytes = Data()
        bytes.reserveCapacity((samples.count - window) / hop * Self.bands)
        var frameStart = 0
        while frameStart + window <= samples.count {
            bytes.append(contentsOf: Self.frame(samples, at: frameStart, window: window, rate: rate, edges: edges).map(UInt8.init(bitPattern:)))
            frameStart += hop
        }
        frames = bytes
    }

    private static func frame(_ samples: [Float], at offset: Int, window: Int, rate: Int, edges: [Double]) -> [Int8] {
        var power = 0.0
        for index in 0..<window { let sample = Double(samples[offset + index]); power += sample * sample }
        guard (power / Double(window)).squareRoot() >= 0.003 else { return [Int8](repeating: 0, count: bands) }
        // An 8192-point FFT of the Hann-windowed frame (the window is 8000 samples at 16 kHz).
        let size = 8192
        var real = [Double](repeating: 0, count: size), imaginary = [Double](repeating: 0, count: size)
        for index in 0..<min(window, size) {
            let hann = 0.5 - 0.5 * cos(2 * Double.pi * Double(index) / Double(window - 1))
            real[index] = Double(samples[offset + index]) * hann
        }
        fft(&real, &imaginary)
        var logEnergy = [Double](repeating: 0, count: bands)
        for bin in 1..<(size / 2) {
            let frequency = Double(bin) * Double(rate) / Double(size)
            guard frequency >= edges[0], frequency < edges[bands] else { continue }
            var band = 0
            while frequency >= edges[band + 1] { band += 1 }
            logEnergy[band] += real[bin] * real[bin] + imaginary[bin] * imaginary[bin]
        }
        logEnergy = logEnergy.map { log10($0 + 1e-12) }
        guard (logEnergy.max() ?? 0) - (logEnergy.min() ?? 0) >= 0.5 else { return [Int8](repeating: 0, count: bands) }
        var contrast = [Double](repeating: 0, count: bands)
        for band in 1..<(bands - 1) { contrast[band] = logEnergy[band] - (logEnergy[band - 1] + logEnergy[band + 1]) / 2 }
        let mean = contrast.reduce(0, +) / Double(bands)
        return contrast.map { Int8(max(-127, min(127, (($0 - mean) * 48).rounded()))) }
    }

    /// In-place iterative radix-2 FFT; `real` and `imaginary` hold a power-of-two count.
    private static func fft(_ real: inout [Double], _ imaginary: inout [Double]) {
        let count = real.count
        var reversed = 0
        for index in 1..<count {
            var bit = count >> 1
            while reversed & bit != 0 { reversed ^= bit; bit >>= 1 }
            reversed ^= bit
            if index < reversed {
                real.swapAt(index, reversed); imaginary.swapAt(index, reversed)
            }
        }
        var length = 2
        while length <= count {
            let angle = -2 * Double.pi / Double(length)
            let stepReal = cos(angle), stepImaginary = sin(angle)
            for base in stride(from: 0, to: count, by: length) {
                var factorReal = 1.0, factorImaginary = 0.0
                for offset in 0..<(length / 2) {
                    let even = base + offset, odd = even + length / 2
                    let oddReal = real[odd] * factorReal - imaginary[odd] * factorImaginary
                    let oddImaginary = real[odd] * factorImaginary + imaginary[odd] * factorReal
                    real[odd] = real[even] - oddReal; imaginary[odd] = imaginary[even] - oddImaginary
                    real[even] += oddReal; imaginary[even] += oddImaginary
                    (factorReal, factorImaginary) = (factorReal * stepReal - factorImaginary * stepImaginary,
                                                     factorReal * stepImaginary + factorImaginary * stepReal)
                }
            }
            length <<= 1
        }
    }

    /// A stretch of the current episode that repeats in the previous one.
    public struct Repeated: Equatable, Sendable {
        public var start: Double
        public var end: Double
        /// Frames of the stretch that matched, of the stretch's frames.
        public var matched: Int
        public var frames: Int
    }

    /// The longest stretch of `current` that repeats in `previous`, at whatever offset the two episodes place it:
    /// at least `FingerprintSkip.minimumRepeat` seconds, at least four fifths of its frames matching (a frame
    /// matches at a cosine of 0.85 or better), gaps of a second or less allowed inside it. Nil when there is none.
    public static func repeated(current: AudioFingerprint, previous: AudioFingerprint) -> Repeated? {
        let bands = Self.bands
        let currentFrames = current.frames.map(Int8.init(bitPattern:)), previousFrames = previous.frames.map(Int8.init(bitPattern:))
        func norms(_ frames: [Int8], _ count: Int) -> [Double] {
            (0..<count).map { frame in
                (0..<bands).reduce(0.0) { sum, band in let value = Double(frames[frame * bands + band]); return sum + value * value }
                    .squareRoot()
            }
        }
        let currentCount = current.frameCount, previousCount = previous.frameCount
        guard currentCount > 0, previousCount > 0 else { return nil }
        let currentNorms = norms(currentFrames, currentCount), previousNorms = norms(previousFrames, previousCount)
        let minimum = Int(FingerprintSkip.minimumRepeat / frameDuration)
        let maximum = Int(FingerprintSkip.maximumRepeat / frameDuration)
        var best: Repeated?
        // Every alignment of the two windows: the opening may sit after a cold open of a different length.
        for shift in (-(previousCount - 1))..<currentCount {
            let low = max(0, -shift), high = min(currentCount, previousCount - shift)
            guard high - low >= minimum else { continue }
            var runStart: Int?, lastMatch = 0, matched = 0, gap = 0
            func finish() {
                guard let runStart else { return }
                let length = lastMatch - runStart + 1
                guard length >= minimum, length <= maximum, Double(matched) / Double(length) >= 0.8,
                      matched > (best?.matched ?? 0) else { return }
                best = Repeated(start: current.start + Double(runStart) * frameDuration,
                                end: current.start + Double(lastMatch + 1) * frameDuration,
                                matched: matched, frames: length)
            }
            for index in low..<high {
                let other = index + shift
                var matches = false
                if currentNorms[index] > 0, previousNorms[other] > 0 {
                    var dot = 0.0
                    for band in 0..<bands {
                        dot += Double(currentFrames[index * bands + band]) * Double(previousFrames[other * bands + band])
                    }
                    matches = dot / (currentNorms[index] * previousNorms[other]) >= 0.85
                }
                if matches {
                    if runStart == nil { runStart = index; matched = 0 }
                    matched += 1; gap = 0; lastMatch = index
                } else if runStart != nil {
                    gap += 1
                    if gap > 4 { finish(); runStart = nil; matched = 0; gap = 0 }
                }
            }
            finish()
        }
        return best
    }
}

/// The intro and outro times recognised for one title, in the same shape as `EpisodeSkipSettings` times. Kept apart
/// from the viewer's own times: detection never overwrites those, and these are never synced or uploaded. The value
/// is plain Codable data, so a later sharing service could carry it as it is; none exists in the app today.
public struct FingerprintSkipTimes: Codable, Equatable, Sendable {
    public var introStart: Double = 0
    public var introEnd: Double = 0
    public var outroLength: Double = 0
    public var outroTail: Double = 0
    /// Episodes read while a kind was still undetected (`FingerprintSkip.maximumAttempts`).
    public var attempts: Int = 0

    public init() {}
    public var hasIntro: Bool { introEnd > 0 }
    public var hasOutro: Bool { outroLength > 0 }

    /// `manual` with the kinds the viewer has not set, and the source has not marked, filled from these times.
    /// The viewer's times and the source's markers outrank recognised ones; online times only ever offer a button,
    /// so recognised times outrank those for skipping.
    public func applying(to manual: EpisodeSkipSettings, sourceKinds: Set<PlaybackSkip.Kind>) -> EpisodeSkipSettings {
        var settings = manual
        if settings.introEnd == 0, hasIntro, !sourceKinds.contains(.intro) {
            settings.introStart = introStart; settings.introEnd = introEnd
        }
        if settings.outroLength == 0, hasOutro, !sourceKinds.contains(.outro) {
            settings.outroLength = outroLength; settings.outroTail = outroTail
        }
        return settings
    }

    /// These times as Skip-button markers for a video `duration` long, for when automatic skipping is off.
    public func markers(duration: Double) -> [PlaybackSkip] {
        var markers: [PlaybackSkip] = []
        if hasIntro { markers.append(PlaybackSkip(start: introStart, end: introEnd, kind: .intro)) }
        if hasOutro, duration > outroLength {
            markers.append(PlaybackSkip(start: duration - outroLength, end: duration - outroTail, kind: .outro))
        }
        return markers
    }
}

/// What is kept for one title: the last two episodes' fingerprints and the times recognised from them. Local files
/// only — never iCloud, never uploaded — bounded to 32 titles and 4 MB, oldest dropped first.
public final class FingerprintSkipStore: @unchecked Sendable {
    public struct Episode: Codable, Equatable, Sendable {
        public var episode: String
        public var intro: AudioFingerprint?
        public var outro: AudioFingerprint?
        public init(episode: String, intro: AudioFingerprint? = nil, outro: AudioFingerprint? = nil) {
            self.episode = episode; self.intro = intro; self.outro = outro
        }
    }

    public struct Record: Codable, Equatable, Sendable {
        public var scope: String
        public var episodes: [Episode] = []
        public var times = FingerprintSkipTimes()
        public init(scope: String) { self.scope = scope }
    }

    public static let shared = FingerprintSkipStore()
    private let directory: URL
    private let lock = NSLock()

    public init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FingerprintSkip", isDirectory: true)
    }

    private func file(for scope: String) -> URL {
        // FNV-1a of the scope; the record inside carries the scope itself and is checked on the way back.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in scope.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return directory.appendingPathComponent(String(hash, radix: 16) + ".json")
    }

    public func load(scope: String) -> Record? {
        lock.withLock {
            guard let data = try? Data(contentsOf: file(for: scope)),
                  let record = try? JSONDecoder().decode(Record.self, from: data), record.scope == scope else { return nil }
            return record
        }
    }

    public func save(_ record: Record) {
        lock.withLock {
            var record = record
            record.episodes = Array(record.episodes.suffix(2))
            guard let data = try? JSONEncoder().encode(record) else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file(for: record.scope), options: .atomic)
            prune()
        }
    }

    private func prune() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard var files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        files.sort {
            let left = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let right = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return left > right
        }
        var total = 0
        for (index, file) in files.enumerated() {
            total += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if index >= 32 || total > 4 * 1024 * 1024 { try? FileManager.default.removeItem(at: file) }
        }
    }
}

/// Reads one episode's opening and ending windows through `SpeechAudio` — the same side-channel decoding Generate
/// Subtitles uses, so every engine is covered — fingerprints them, and compares each with the previous episode's.
/// Blocking work: call it off the main thread. Every failure is silent; playback never waits on it. The windows are
/// read from the source again, which is extra traffic on top of playing, and that is why the switch is off unless
/// chosen and reading stops once both kinds are recognised.
public enum FingerprintSkipCollector {
    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var cancelled: Bool { lock.withLock { value } }
        func cancel() { lock.withLock { value = true } }
    }

    /// `sources` best first, as `GeneratedSubtitles.sources` orders them. `manual` is the viewer's own times: a kind
    /// they set is not read for. `onTimes` is called as each kind is recognised, from this task.
    public static func collect(scope: String, episode: String, sources: [(url: URL, headers: [String: String])],
                               duration: Double, manual: EpisodeSkipSettings,
                               store: FingerprintSkipStore = .shared,
                               onTimes: @escaping @Sendable (FingerprintSkipTimes) -> Void) async {
        guard FingerprintSkip.enabled, duration.isFinite, duration > FingerprintSkip.minimumDuration else { return }
        let flag = CancelFlag()
        await withTaskCancellationHandler {
            collect(scope: scope, episode: episode, sources: sources, duration: duration, manual: manual,
                    store: store, flag: flag, onTimes: onTimes)
        } onCancel: { flag.cancel() }
    }

    private static func collect(scope: String, episode: String, sources: [(url: URL, headers: [String: String])],
                                duration: Double, manual: EpisodeSkipSettings, store: FingerprintSkipStore,
                                flag: CancelFlag, onTimes: @Sendable (FingerprintSkipTimes) -> Void) {
        var record = store.load(scope: scope) ?? FingerprintSkipStore.Record(scope: scope)
        let previous = record.episodes.last { $0.episode != episode }
        let known = record.episodes.contains { $0.episode == episode }
        // A kind is read for while it is neither set by the viewer nor recognised yet; the first episode is read
        // to learn from even though there is nothing to compare it with yet.
        let wantsIntro = manual.introEnd == 0 && !record.times.hasIntro
        let wantsOutro = manual.outroLength == 0 && !record.times.hasOutro
        guard wantsIntro || wantsOutro, record.times.attempts < FingerprintSkip.maximumAttempts || previous == nil,
              !flag.cancelled else { return }
        if !known { record.times.attempts += 1 }
        var current = record.episodes.first { $0.episode == episode } ?? FingerprintSkipStore.Episode(episode: episode)
        guard (wantsIntro && current.intro == nil) || (wantsOutro && current.outro == nil) else { return }

        for source in sources {
            guard !flag.cancelled, FingerprintSkip.enabled else { return }
            let audio: SpeechAudioSource
            do { audio = try SpeechAudio.open(source.url, headers: source.headers, cancelled: { flag.cancelled }) }
            catch { continue }
            defer { audio.close() }
            var read = false
            if wantsIntro, current.intro == nil,
               let samples = window(audio, from: 0, flag: flag) {
                read = true
                current.intro = AudioFingerprint(samples: samples, start: 0)
                if let earlier = previous?.intro, let currentIntro = current.intro,
                   let repeated = AudioFingerprint.repeated(current: currentIntro, previous: earlier),
                   repeated.end <= FingerprintSkip.window {
                    record.times.introStart = repeated.start
                    record.times.introEnd = repeated.end
                }
                keep(record, current, store: store)
                onTimes(record.times)
            }
            if wantsOutro, current.outro == nil, !flag.cancelled, FingerprintSkip.enabled,
               let samples = window(audio, from: duration - FingerprintSkip.window, flag: flag) {
                read = true
                current.outro = AudioFingerprint(samples: samples, start: duration - FingerprintSkip.window)
                if let earlier = previous?.outro, let currentOutro = current.outro,
                   let repeated = AudioFingerprint.repeated(current: currentOutro, previous: earlier) {
                    let length = duration - repeated.start, tail = duration - repeated.end
                    if length <= FingerprintSkip.window, tail >= 0, tail < length {
                        record.times.outroLength = length
                        record.times.outroTail = tail
                    }
                }
                keep(record, current, store: store)
                onTimes(record.times)
            }
            if read { return }
        }
    }

    private static func keep(_ record: FingerprintSkipStore.Record, _ current: FingerprintSkipStore.Episode,
                             store: FingerprintSkipStore) {
        var record = record
        record.episodes.removeAll { $0.episode == current.episode }
        record.episodes.append(current)
        store.save(record)
    }

    /// The samples of one window, nil when less than half of it could be read.
    private static func window(_ audio: SpeechAudioSource, from start: Double, flag: CancelFlag) -> [Float]? {
        do {
            try audio.seek(to: start)
            var samples = [Float](repeating: 0, count: Int(FingerprintSkip.window) * SpeechAudio.rate)
            var filled = 0
            while filled < samples.count, !flag.cancelled {
                guard let chunk = try audio.read(seconds: 10), !chunk.samples.isEmpty else { break }
                let offset = Int(((chunk.start - start) * Double(SpeechAudio.rate)).rounded())
                for (index, sample) in chunk.samples.enumerated() where (0..<samples.count).contains(offset + index) {
                    samples[offset + index] = sample
                }
                filled = max(filled, min(samples.count, offset + chunk.samples.count))
            }
            guard filled >= samples.count / 2 else { return nil }
            return Array(samples[..<filled])
        } catch {
            Diagnostics.shared.record(.debug, "fingerprintSkip", "window at \(Int(start))s not read: \(Diagnostics.describe(error))")
            return nil
        }
    }
}
