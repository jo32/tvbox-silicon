import Foundation

/// Recognising a series' repeated opening and ending from its sound, on this device: the first and last minutes of two
/// episodes are fingerprinted and compared, and the stretch they share is kept as the title's theme. Every later episode
/// is searched for that theme, since it plays at another time after a cold open of another length. What is found is
/// offered or skipped like a time the viewer set. The online services only know titles they have times for, which leaves
/// most Chinese sources out; this needs no title match and tells no service what plays. Off unless chosen in Settings ›
/// Playback, and while off nothing is read, stored or changed.
public enum FingerprintSkip {
    public static let enabledKey = "player.fingerprintSkip"
    public static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// A title left out on this device stays out when its fingerprints are cleared.
    public static func disabledKey(for scope: String) -> String {
        enabledKey + ".disabled." + PluginChecksum.sha256(Data(scope.utf8))
    }

    /// How much of each end is read and compared, in seconds.
    public static let window = 240.0
    /// The shortest repeat taken for an opening or ending, and the longest: a shorter one is a logo or a jingle, a longer
    /// one is the same content (a recap, or the same episode), not credits.
    public static let minimumRepeat = 15.0
    public static let maximumRepeat = 180.0
    /// How much of a known theme has to be heard before it is taken for found: reading stops there.
    public static let certain = 20.0
    /// Episodes read for one kind without finding anything before giving up on it: a series with no repeated ending
    /// must not be read again on every episode for ever.
    public static let maximumMisses = 8
    /// A video shorter than this has no room for two windows and a middle.
    public static let minimumDuration = 600.0
    /// How far the length of what is read may be from the length of what plays. Further apart they are different cuts
    /// (one with ads in it), and a time in one is not that time in the other.
    static let clockTolerance = 3.0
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

    /// This and what follows it without a gap, as one stretch.
    func appending(_ next: AudioFingerprint) -> AudioFingerprint { AudioFingerprint(start: start, frames: frames + next.frames) }

    /// The frames from `from` to `to` (seconds of the video's clock).
    func slice(from: Double, to: Double) -> AudioFingerprint {
        let low = max(0, min(frameCount, Int(((from - start) / Self.frameDuration).rounded())))
        let high = max(low, min(frameCount, Int(((to - start) / Self.frameDuration).rounded())))
        return AudioFingerprint(start: start + Double(low) * Self.frameDuration, frames: Data(frames.dropFirst(low * Self.bands).prefix((high - low) * Self.bands)))
    }

    /// Unit-length frames, and which of them hold any sound.
    private func unit() -> (values: [Float], heard: [Bool]) {
        var values = frames.map { Float(Int8(bitPattern: $0)) }, heard = [Bool](repeating: false, count: frameCount)
        for frame in 0..<frameCount {
            let range = (frame * Self.bands)..<((frame + 1) * Self.bands)
            let norm = values[range].reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
            guard norm > 0 else { continue }
            heard[frame] = true
            for index in range { values[index] /= norm }
        }
        return (values, heard)
    }

    /// Where `theme` plays in this stretch: its start and end in the video's clock, the part not read yet included. Nil
    /// until `FingerprintSkip.certain` seconds of it (all of a shorter one) are heard, `share` of them matching.
    public func find(_ theme: AudioFingerprint) -> ClosedRange<Double>? {
        let bands = Self.bands, count = frameCount, length = theme.frameCount
        let needed = min(Int(FingerprintSkip.certain / Self.frameDuration), length * 9 / 10)
        guard needed > 0, count >= needed else { return nil }
        let (own, ownHeard) = unit(), (other, otherHeard) = theme.unit()
        var best: (shift: Int, matched: Int)?
        own.withUnsafeBufferPointer { own in other.withUnsafeBufferPointer { other in
            for shift in (needed - length)...(count - needed) {
                let low = max(0, -shift), high = min(length, count - shift)
                guard high - low >= needed else { continue }
                var matched = 0, heard = 0
                for frame in low..<high where otherHeard[frame] {
                    heard += 1
                    guard ownHeard[frame + shift] else { continue }
                    var dot: Float = 0
                    let left = (frame + shift) * bands, right = frame * bands
                    for band in 0..<bands { dot += own[left + band] * other[right + band] }
                    if dot >= Self.likeness { matched += 1 }
                }
                // Mostly silence in the part compared says nothing.
                guard heard * 2 >= needed, Double(matched) >= Double(heard) * Self.share, matched > best?.matched ?? 0 else { continue }
                best = (shift, matched)
            }
        } }
        return best.map {
            let from = start + Double($0.shift) * Self.frameDuration
            return max(0, from)...(from + Double(length) * Self.frameDuration)
        }
    }

    /// The cosine at which two frames are the same sound.
    static let likeness: Float = 0.85
    /// How much of a stretch has to match. An opening whose picture changes has other effects over the same music (Game
    /// of Thrones: 70 to 85 percent); 20 seconds of two unrelated episodes never passed 15 percent.
    static let share = 0.6
    /// The share at which growing a repeat stops paying: well above chance and below `share`, so a part under loud effects
    /// doesn't cut an opening short.
    static let breakEven = 0.4
    /// The longest part of a repeat that may differ, in frames: three seconds.
    static let longestGap = 12

    /// A stretch of the current episode that repeats in the previous one.
    public struct Repeated: Equatable, Sendable {
        public var start: Double
        public var end: Double
        /// Frames of the stretch that matched, of the stretch's frames.
        public var matched: Int
        public var frames: Int
    }

    /// The longest stretch of `current` that repeats in `previous`, at whatever offset the two episodes place it:
    /// at least `FingerprintSkip.minimumRepeat` seconds, at least `share` of its frames matching (a frame matches at
    /// `likeness` or better), gaps of `longestGap` or less allowed inside it. Nil when there is none.
    public static func repeated(current: AudioFingerprint, previous: AudioFingerprint) -> Repeated? {
        let bands = Self.bands
        let currentCount = current.frameCount, previousCount = previous.frameCount
        guard currentCount > 0, previousCount > 0 else { return nil }
        let (currentValues, currentHeard) = current.unit(), (previousValues, previousHeard) = previous.unit()
        let minimum = Int(FingerprintSkip.minimumRepeat / frameDuration)
        let maximum = Int(FingerprintSkip.maximumRepeat / frameDuration)
        let difference = breakEven / (1 - breakEven)
        var best: Repeated?
        // Every alignment of the two windows: the opening may sit after a cold open of a different length.
        for shift in (-(previousCount - 1))..<currentCount {
            let low = max(0, -shift), high = min(currentCount, previousCount - shift)
            guard high - low >= minimum else { continue }
            // The stretch with the highest score, a match counting for it and a difference against it so that `breakEven`
            // comes to nothing: a chance match beyond either end costs more than it brings, so the ends stay where the repeat's are.
            var runStart = 0, score = 0.0, matched = 0, gap = 0, peak = 0.0, peakEnd = 0, peakMatched = 0
            func finish() {
                let length = peakEnd - runStart
                guard peak > 0, length >= minimum, length <= maximum, Double(peakMatched) >= Double(length) * share, peakMatched > (best?.matched ?? 0) else { return }
                best = Repeated(start: current.start + Double(runStart) * frameDuration,
                                end: current.start + Double(peakEnd) * frameDuration,
                                matched: peakMatched, frames: length)
            }
            for index in low..<high {
                let other = index + shift
                var matches = false
                if currentHeard[index], previousHeard[other] {
                    var dot: Float = 0
                    let left = index * bands, right = other * bands
                    for band in 0..<bands { dot += currentValues[left + band] * previousValues[right + band] }
                    matches = dot >= Self.likeness
                }
                if matches {
                    if score == 0 { runStart = index; matched = 0; peak = 0 }
                    score += 1; matched += 1; gap = 0
                    if score > peak { peak = score; peakEnd = index + 1; peakMatched = matched }
                } else if score > 0 {
                    score -= difference; gap += 1
                    if score <= 0 || gap > longestGap { finish(); score = 0; gap = 0; peak = 0 }
                }
            }
            finish()
        }
        return best
    }
}

/// The intro and outro times recognised in one episode, in the same shape as `EpisodeSkipSettings` times. Kept apart
/// from the viewer's own times: detection never overwrites those, and these are never synced or uploaded.
public struct FingerprintSkipTimes: Equatable, Sendable {
    public var introStart: Double = 0
    public var introEnd: Double = 0
    public var outroLength: Double = 0
    public var outroTail: Double = 0

    public init() {}
    public var hasIntro: Bool { introEnd > 0 }
    public var hasOutro: Bool { outroLength > 0 }

    /// Takes a part found in a video `duration` long. An ending that stops within a few seconds of the end runs to it:
    /// there is no scene after it to skip to.
    public mutating func set(_ part: PlaybackSkip, duration: Double) {
        switch part.kind {
        case .intro: introStart = part.start; introEnd = part.end
        case .outro:
            outroLength = duration - part.start
            outroTail = duration - part.end < 5 ? 0 : duration - part.end
        // From the comments (`DanmakuJumps`), never from the sound.
        case .jump: break
        }
    }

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

/// What is kept for one title: its themes, and the last episodes' windows until there are any. Local files only — never
/// iCloud, never uploaded — bounded to 32 titles and 4 MB, oldest dropped first.
public final class FingerprintSkipStore: @unchecked Sendable {
    public struct Episode: Codable, Equatable, Sendable {
        public var episode: String
        public var sound: AudioFingerprint
        public init(episode: String, sound: AudioFingerprint) { self.episode = episode; self.sound = sound }
    }

    /// Where a theme was found in an episode, so playing it again reads nothing.
    public struct Found: Codable, Equatable, Sendable {
        public var episode: String
        public var start: Double
        public var end: Double
    }

    /// One kind's side of a title.
    public struct Side: Codable, Equatable, Sendable {
        public var theme: AudioFingerprint?
        /// Windows of episodes the theme was not in (or that came before one was known), to learn the next theme from.
        public var unmatched: [Episode] = []
        /// Episodes in a row without a find.
        public var misses = 0
        public var found: [Found] = []
        public init() {}
    }

    public struct Record: Codable, Equatable, Sendable {
        public var scope: String
        public var intro = Side()
        public var outro = Side()
        public init(scope: String) { self.scope = scope }

        public subscript(kind: PlaybackSkip.Kind) -> Side {
            get { kind == .intro ? intro : outro }
            set { if kind == .intro { intro = newValue } else { outro = newValue } }
        }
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
        lock.withLock { read(scope: scope) }
    }

    private func read(scope: String) -> Record? {
        guard let data = try? Data(contentsOf: file(for: scope)),
              let record = try? JSONDecoder().decode(Record.self, from: data), record.scope == scope else { return nil }
        return record
    }

    public func save(_ record: Record) { lock.withLock { write(record) } }

    /// Check cancellation under the same lock as Clear, so a search finishing late can't put the title back.
    func save(_ side: Side, kind: PlaybackSkip.Kind, replacing previous: Record, cancelled: () -> Bool) -> Bool {
        lock.withLock {
            guard !cancelled() else { return false }
            // The other end may have finished, or Clear Local Cache may have removed the theme we used.
            var record = read(scope: previous.scope) ?? Record(scope: previous.scope)
            guard record[kind] == previous[kind] else { return false }
            record[kind] = side
            write(record)
            return true
        }
    }

    private func write(_ record: Record) {
        var record = record
        for kind in [PlaybackSkip.Kind.intro, .outro] {
            record[kind].unmatched = Array(record[kind].unmatched.suffix(2))
            record[kind].found = Array(record[kind].found.suffix(24))
        }
        guard let data = try? JSONEncoder().encode(record) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(for: record.scope), options: .atomic)
        prune()
    }

    public func clear(scope: String) {
        lock.withLock {
            guard read(scope: scope) != nil else { return }
            try? FileManager.default.removeItem(at: file(for: scope))
        }
    }

    /// Forget every title's fingerprints: Clear Local Cache removes them with the other caches,
    /// and they are learned again from the next episodes watched.
    public func clear() {
        lock.withLock { try? FileManager.default.removeItem(at: directory) }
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

/// Reads one end of an episode through `SpeechAudio` — the same side-channel decoding Generate Subtitles uses, so every
/// engine is covered — and looks for the title's theme in it. Blocking work: call it off the main thread. Every failure is
/// silent; playback never waits on it. The sound is read from the source again, picture included where they share a file,
/// which is extra traffic on top of playing: that is why the switch is off unless chosen, nothing is read on cellular or
/// Low Data Mode, and reading stops as soon as a known theme is recognised.
public enum FingerprintSkipCollector {
    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var cancelled: Bool { lock.withLock { value } }
        func cancel() { lock.withLock { value = true } }
    }

    /// Where `kind` is in `episode`, or nil. `sources` best first, as `GeneratedSubtitles.sources` orders them;
    /// `duration` is the player's own, which the source read has to agree with.
    public static func find(_ kind: PlaybackSkip.Kind, scope: String, episode: String, sources: [(url: URL, headers: [String: String])],
                            duration: Double, store: FingerprintSkipStore = .shared) async -> PlaybackSkip? {
        guard FingerprintSkip.enabled, duration.isFinite, duration > FingerprintSkip.minimumDuration else { return nil }
        if let known = store.load(scope: scope)?[kind].found.last(where: { $0.episode == episode }) {
            return PlaybackSkip(start: known.start, end: known.end, kind: kind)
        }
        if sources.contains(where: { !$0.url.isFileURL }), await PluginWarmUp.metered() { return nil }
        let flag = CancelFlag()
        return await withTaskCancellationHandler {
            // Its reads block for as long as the network does, so it gets a thread of its own, not one of Swift's few.
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: search(kind, scope: scope, episode: episode, sources: sources, duration: duration, store: store, flag: flag))
                }
            }
        } onCancel: { flag.cancel() }
    }

    private static func search(_ kind: PlaybackSkip.Kind, scope: String, episode: String, sources: [(url: URL, headers: [String: String])],
                               duration: Double, store: FingerprintSkipStore, flag: CancelFlag) -> PlaybackSkip? {
        let record = store.load(scope: scope) ?? FingerprintSkipStore.Record(scope: scope)
        var side = record[kind]
        guard side.misses < FingerprintSkip.maximumMisses, !side.unmatched.contains(where: { $0.episode == episode }) else { return nil }
        for source in sources where !flag.cancelled {
            guard let audio = try? SpeechAudio.open(source.url, headers: source.headers, matching: duration, cancelled: { flag.cancelled }) else { continue }
            defer { audio.close() }
            if let length = audio.duration, abs(length - duration) > FingerprintSkip.clockTolerance {
                Diagnostics.shared.record(.debug, "fingerprintSkip", "\(Int(length))s read for \(Int(duration))s playing, left alone")
                continue
            }
            let low = kind == .intro ? 0 : duration - FingerprintSkip.window
            var heard: ClosedRange<Double>?
            guard let sound = read(audio, from: low, theme: side.theme, heard: &heard, flag: flag), !flag.cancelled else { continue }
            if heard == nil {
                // No theme yet, or this episode has another one: compare it with the ones that had none either.
                for earlier in side.unmatched.reversed() {
                    guard let repeated = AudioFingerprint.repeated(current: sound, previous: earlier.sound) else { continue }
                    side.theme = sound.slice(from: repeated.start, to: repeated.end)
                    heard = repeated.start...repeated.end
                    break
                }
            }
            if let heard {
                side.misses = 0; side.unmatched = []
                side.found.removeAll { $0.episode == episode }
                side.found.append(.init(episode: episode, start: heard.lowerBound, end: min(duration, heard.upperBound)))
            } else {
                side.misses += 1
                side.unmatched.append(.init(episode: episode, sound: sound))
            }
            guard store.save(side, kind: kind, replacing: record, cancelled: { flag.cancelled }) else { return nil }
            Diagnostics.shared.record(.debug, "fingerprintSkip", "\(kind.rawValue) " + (heard.map { "\(Int($0.lowerBound))-\(Int($0.upperBound))" } ?? "not found"))
            return heard.map { PlaybackSkip(start: $0.lowerBound, end: min(duration, $0.upperBound), kind: kind) }
        }
        return nil
    }

    /// The window from `start` as a fingerprint, read a few seconds at a time and only until `theme` is heard in it; nil
    /// when less than half of it could be read. Only the fingerprint grows: the samples of a few seconds are held at once.
    private static func read(_ audio: SpeechAudioSource, from start: Double, theme: AudioFingerprint?, heard: inout ClosedRange<Double>?,
                             flag: CancelFlag) -> AudioFingerprint? {
        let rate = SpeechAudio.rate, total = Int(FingerprintSkip.window) * rate, hop = Int(AudioFingerprint.frameDuration * Double(rate))
        var sound = AudioFingerprint(start: start, frames: Data())
        // Samples not in a finished frame yet, from `first` on.
        var samples: [Float] = [], first = 0
        do {
            try audio.seek(to: start)
            while first + samples.count < total, !flag.cancelled {
                // The segment each piece came from is let go before the next one.
                guard let chunk = try autoreleasepool(invoking: { try audio.read(seconds: 10) }), !chunk.samples.isEmpty else { break }
                let gap = Int(((chunk.start - start) * Double(rate)).rounded()) - (first + samples.count)
                if gap > 0 { samples += [Float](repeating: 0, count: min(gap, total - first - samples.count)) }
                samples += gap < 0 ? Array(chunk.samples.dropFirst(-gap)) : chunk.samples
                let next = AudioFingerprint(samples: samples, start: start + Double(first) / Double(rate))
                sound = sound.appending(next)
                samples.removeFirst(next.frameCount * hop); first += next.frameCount * hop
                if let theme, let found = sound.find(theme) { heard = found; return sound }
            }
        } catch {
            Diagnostics.shared.record(.debug, "fingerprintSkip", "window at \(Int(start))s not read: \(Diagnostics.describe(error))")
        }
        return sound.frameCount * hop >= total / 2 ? sound : nil
    }
}
