import Foundation
import os
import TVMedia
import AVFoundation
import VideoToolbox

/// The bytes of a file being repackaged for AVPlayer.
public protocol RemuxSource: Sendable {
    var length: Int64 { get }
    /// Up to `count` bytes at `offset` (fewer is fine, none only at the end).
    func read(at offset: Int64, count: Int) async throws -> Data
    /// Bytes received so far and from where, for the player's speed readout; nil for a local file.
    var transfer: (received: Int64, host: String?)? { get }
    /// Whether every byte is on this device already (a downloaded or the viewer's own file): reading ahead of the
    /// player costs no network time. False for anything read from a link, a drive or a plugin's server.
    var isOnDevice: Bool { get }
    /// The file's length in seconds, once the repackager has read its header (#702): a cloud file sizes its read-ahead from it.
    func learned(duration seconds: Double) async
    /// Seconds of video held in memory past the last read.
    var bufferedAhead: Double { get }
    func close() async
}

extension RemuxSource {
    public func learned(duration seconds: Double) async {}
    public var isOnDevice: Bool { false }
    public var bufferedAhead: Double { 0 }
}

/// One file played through the repackager. FFmpeg runs on a thread of its own, which reads through `source`,
/// writes segments as AVPlayer asks for them, and goes on to the next one while it is idle. Playing through
/// reads the file once, front to back: each segment continues where the last stopped. A segment nobody waits
/// for any more (AVPlayer moved on after a seek) is abandoned for the one that is wanted.
final class RemuxSession: @unchecked Sendable {
    /// Added to every output time, so audio priming and reordered video never start before zero.
    static let offset: Int64 = 10_000_000
    /// How far past the segment AVPlayer asked for last the file is repackaged before it asks. A drive's slow
    /// stretches use up AVPlayer's own buffer, and segments made one at a time as it asked then came too late:
    /// it gave up on them ("No response for media file", HTTP 500) and stalled (issue #437). The segments made
    /// ahead stay within half the memory budget that already holds the ones played.
    static let ahead: Int64 = 60_000_000
    let id = UUID().uuidString.lowercased()
    let source: RemuxSource
    /// What the plan is made for; nil for this device (`device()`). Tests name one: a Mac's display decides HDR.
    private let device: RemuxPlan.Device?
    /// Fails to open rather than convert the picture: the file plays as it is then (`Remux.open`).
    private let copyingPicture: Bool
    private(set) var plan: RemuxPlan!
    private(set) var master = ""
    /// The segments as a trick-play playlist, when `qaIFramePlaylist` asks for one and the plan can give it
    /// (`RemuxPlan.iFramePlaylist`). Served beside the master, which names it (Docs/fast-forward-plan.md).
    private(set) var iFrames: String?
    /// The master playlist's picture attributes (`RemuxPlan.variantSummary`), for a failure report.
    var variant: String? { condition.withLock { RemuxPlan.variantSummary(master) } }

    /// `-qaIFramePlaylist 1`: offer AVPlayer an I-frame playlist, so 3× and 4× stop being capped at 2× on a
    /// repackaged file. Off by default: a stream AVPlayer takes the playlist for but can't scan would play as the
    /// slideshow the 2× ceiling stopped (#2550, #2679), so it is measured on a real file first.
    static var trickPlay: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "qaIFramePlaylist")
        #else
        false
        #endif
    }

    /// The master playlist, and the trick-play one beside it.
    private func makePlaylists() {
        master = plan.masterPlaylist(codecs: codecs, supplemental: initializations[0].flatMap(plan.supplementalCodec),
                                     fastForward: Self.trickPlay)
        iFrames = Self.trickPlay ? plan.iFramePlaylist() : nil
    }
    private(set) var playlists: [Int: String] = [:]
    private(set) var initializations: [Int: Data] = [:]
    private(set) var format = ""
    /// The cues of the subtitle files added after the file's own tracks, by track.
    private var external: [Int: [RemuxPlan.Cue]] = [:]
    /// The addresses of the subtitle files that are tracks of the stream.
    var subtitleSources: Set<URL> { condition.withLock { addedSources } }
    private var addedSources: Set<URL> = []
    /// The translated twins of subtitle tracks (`SubtitleTranslation`), by track.
    private var translations: [Int: Translation] = [:]
    /// Their segments, made once: translating costs more than repackaging.
    private var translated: [Key: RemuxSegment] = [:]
    /// The cues of the file's own subtitles that twins translate, by segment, kept when the segment is made.
    private var sourceCues: [Key: [RemuxPlan.Cue]] = [:]
    private var translationFailed = false
    private struct Translation { var source: Int, language: Locale.Language, translator: any SubtitleTranslating }
    private var codecs: [Int: String] = [:]
    /// Where the item's clock starts on the file's: the picture's first frame. AVPlayer counts a repackaged stream's
    /// time from its video, not from the file's start, which is earlier when the sound (or a subtitle) starts before
    /// the picture: libass and bitmap subtitles timed from the file's start showed that much late (#1422).
    private var startTime: Int64 = 0
    /// The ASS/SSA tracks the player draws itself through libass (#576 M3), by track: their raw events, header and
    /// the file's fonts, kept as segments are made. Set before the stream is served.
    private var styled: [Int: StyledSubtitleEvents] = [:]
    var styledSubtitles: [StyledSubtitleEvents] { condition.withLock { styled.sorted { $0.key < $1.key }.map(\.value) } }
    /// The bitmap subtitle tracks (PGS, VobSub) the player draws itself, by track, with their decoders, which only
    /// the FFmpeg thread uses.
    private var bitmaps: [Int: BitmapSubtitleTrack] = [:]
    private var bitmapDecoders: [Int: OpaquePointer] = [:]
    var bitmapSubtitles: [BitmapSubtitleTrack] { condition.withLock { bitmaps.sorted { $0.key < $1.key }.map(\.value) } }
    /// All of a file's fonts together are kept up to this size.
    static let fontBudget = 64 << 20
    /// Every cue of the file's own subtitles read so far, by track (#576). FFmpeg hands a cue to the segment it starts
    /// in; one that runs on into the next is carried there too, so a seek into its middle still shows it.
    private var embedded: [Int: [RemuxPlan.Cue]] = [:]
    /// Search indexes over `embedded` and `external`, kept with their cues under `condition`.
    private var textIndexes: [Int: RemuxTextSubtitleIndex] = [:]

    var textSubtitles: [RemuxTextSubtitleTrack] {
        condition.withLock {
            guard !closed, let plan else { return [] }
            let names = plan.subtitleNames()
            return plan.tracks.indices.filter { plan.tracks[$0].kind == .subtitle }.enumerated().compactMap { position, track in
                let stream = plan.tracks[track].stream
                guard stream.isText, !RemuxPlan.bitmapCodecs.contains(stream.codec), translations[track] == nil,
                      let name = names[track] else { return nil }
                return RemuxTextSubtitleTrack(name: name, position: position, read: { [weak self] time in
                    self?.texts(track: track, at: time) ?? []
                }, window: { [weak self] from, to in
                    self?.cues(track: track, from: from, to: to) ?? []
                })
            }
        }
    }

    private func texts(track: Int, at time: Int64) -> [String] {
        condition.withLock {
            let (sourceTime, overflow) = time.addingReportingOverflow(startTime)
            guard !closed, time >= 0, !overflow else { return [] }
            subtitlesAsked = Date()
            guard let cues = external[track] ?? embedded[track], let index = textIndexes[track] else { return [] }
            return index.texts(at: sourceTime, in: cues)
        }
    }

    private func cues(track: Int, from: Int64, to: Int64) -> [SubtitleDocument.Cue] {
        condition.withLock {
            guard !closed, let cues = external[track] ?? embedded[track] else { return [] }
            let (start, end) = (from &+ startTime, to &+ startTime)
            return cues.compactMap { cue in
                guard cue.end > start, cue.start < end else { return nil }
                let text = SubtitleDocument.plain(cue.text)
                return text.isEmpty ? nil : SubtitleDocument.Cue(start: cue.start - startTime, end: cue.end - startTime, text: text)
            }
        }
    }

    /// Called with `condition` held when a segment or a seek has read more source cues.
    @discardableResult private func remember(_ cues: [RemuxPlan.Cue], track: Int) -> [RemuxPlan.Cue] {
        let previous = embedded[track] ?? []
        guard !cues.isEmpty else { return previous }
        let known = RemuxPlan.merged(previous, cues)
        embedded[track] = known
        if known.count != previous.count { textIndexes[track] = RemuxTextSubtitleIndex(known) }
        return known
    }

    /// Segments whose subtitle packets have been read.
    private var scanned: Set<Int> = []
    /// When AVPlayer last asked for a segment of the file's own subtitles: they are on.
    private var subtitlesAsked: Date?
    /// How far before a segment reached by a seek its subtitles are looked for: a line still on screen at the
    /// segment's start began at most this long before it.
    static let lookBack: Int64 = 6_000_000

    private let condition = NSCondition()
    private var segments: [Key: RemuxSegment] = [:]
    /// When AVPlayer last asked for each audio track: the one it plays is produced along with the picture.
    private var asked: [Int: Date] = [:]
    /// The segments whose picture was made once. Asked again for their sound or subtitles alone, they don't make it again.
    private var pictured: Set<Int> = []
    private var latest = 0
    private var producing: Int?
    private var abandon = false
    private var closed = false
    /// Set by `handOff()`: the source went to another player, which closes it.
    private var handedOff = false
    private var produced: Int?
    /// The most bytes of segments kept: 1/24 of the device's memory, between 96 and 384 MB.
    private let ceiling: Int
    /// What is kept now: the ceiling, and no more than a quarter of the memory the system still lets the app use. A
    /// phone short of memory keeps fewer segments already played rather than being stopped while a file plays
    /// (quits at critical memory pressure while playing, with 1.2 to 1.8 GB in malloc).
    private var budget: Int { Self.budget(ceiling: ceiling, available: Self.availableMemory()) }
    /// Copies the bytes FFmpeg writes. Nil when the system has no memory left; tests make it fail.
    var allocator: @Sendable (Int) -> UnsafeMutableRawPointer? {
        get { condition.withLock { _allocator } }
        set { condition.withLock { _allocator = newValue } }
    }
    private var _allocator: @Sendable (Int) -> UnsafeMutableRawPointer? = { malloc($0) }
    /// Segments given up part-way for another one AVPlayer asked for.
    private(set) var abandoned = 0
    /// Whether a segment couldn't be made because its Dolby Vision 5 picture couldn't be reshaped to SDR.
    var dolbyVisionFailed: Bool { condition.withLock { reshapeFailed } }
    private var reshapeFailed = false
    /// Reads of the source that failed in a row; only the FFmpeg thread reads.
    private var readFailures = FailureStreak(threshold: 3, base: 1, ceiling: 8)

    private struct Key: Hashable { var track: Int, segment: Int }

    init(source: RemuxSource, device: RemuxPlan.Device? = nil, copyingPicture: Bool = false) {
        self.source = source
        self.device = device
        self.copyingPicture = copyingPicture
        ceiling = Int(min(max(ProcessInfo.processInfo.physicalMemory / 24, 96 << 20), 384 << 20))
    }

    /// The segment budget for `available` bytes of memory left to the app (nil where the system doesn't say: a Mac,
    /// the simulator).
    static func budget(ceiling: Int, available: Int?) -> Int {
        guard let available, available > 0 else { return ceiling }
        return min(ceiling, max(48 << 20, available / 4))
    }

    private static func availableMemory() -> Int? {
        #if DEBUG
        // `-qaAvailableMemoryMB <n>`: as if the system let the app use only that much more, for measuring on a simulator.
        let pretended = UserDefaults.standard.integer(forKey: "qaAvailableMemoryMB")
        if pretended > 0 { return pretended << 20 }
        #endif
        #if os(macOS)
        return nil
        #else
        let left = os_proc_available_memory()
        return left > 0 ? Int(left) : nil
        #endif
    }

    /// Reads the file's streams and index, decides the plan and makes the initialization segments.
    func open() async throws {
        RemuxSession.installLog()
        let ready = OneShot<Void>()
        let thread = Thread { [self] in run(ready) }
        thread.name = "tvbox.remux"
        thread.stackSize = 4 << 20
        thread.qualityOfService = .userInitiated
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                ready.set(continuation)
                thread.start()
            }
        } onCancel: { close() }
    }

    func close() {
        condition.lock()
        closed = true
        condition.broadcast()
        condition.unlock()
    }

    /// Stops repackaging and gives up the source without closing it, for the mpv engine to read instead.
    func handOff() -> RemuxSource {
        condition.lock()
        handedOff = true
        closed = true
        condition.broadcast()
        condition.unlock()
        return source
    }

    /// Adds subtitle files as subtitles of the stream, before it is served. Their cues count from the start
    /// of the picture, which is where the item's clock starts (`startTime`).
    func add(_ files: [SubtitleFile.Track]) {
        guard !files.isEmpty else { return }
        condition.lock()
        defer { condition.unlock() }
        let start = startTime
        for (track, file) in zip(plan.addSubtitles(files), files) {
            let cues = file.cues.map { RemuxPlan.Cue(start: $0.start + start, end: $0.end + start, text: $0.text) }
            external[track] = cues
            textIndexes[track] = RemuxTextSubtitleIndex(cues)
            if let source = file.source { addedSources.insert(source) }
            playlists[track] = plan.mediaPlaylist(track: track)
        }
        makePlaylists()
        Diagnostics.shared.record(.info, "remux", "subtitle files=\(files.count) cues=\(files.map(\.cues.count))")
    }

    /// Adds a translated twin of each foreign-language text subtitle the translator handles, before the stream is
    /// served. A subtitle file without a language tag is known by its words.
    func addTranslations(_ translator: any SubtitleTranslating) async {
        let (tracks, files) = condition.withLock { (plan.tracks, external) }
        let target = translator.target
        var detected: [Int: Locale.Language] = [:]
        for (track, cues) in files where RemuxPlan.languageTag(tracks[track].stream.language) == nil {
            detected[track] = SubtitleTranslation.detect(cues)
        }
        var sources: [(track: Int, language: Locale.Language)] = []
        for source in SubtitleTranslation.sources(tracks, detected: detected, target: target) where await translator.supports(source.language) {
            sources.append(source)
        }
        guard !sources.isEmpty else { return }
        condition.withLock {
            for (track, source) in zip(plan.addTranslations(sources, target: target), sources) {
                translations[track] = Translation(source: source.track, language: source.language, translator: translator)
                playlists[track] = plan.mediaPlaylist(track: track)
            }
            makePlaylists()
        }
        Diagnostics.shared.record(.info, "subtitles", "translations offered to=\(target.minimalIdentifier) from=\(sources.map { "\($0.track):\($0.language.minimalIdentifier)" })")
    }

    /// The segment's bytes as they are written. The caller reads it and then calls `leave`.
    func segment(track: Int, index: Int) -> RemuxSegment? {
        guard let plan, plan.tracks.indices.contains(track), (0..<plan.segments).contains(index), plan.tracks[track].kind != .other else { return nil }
        condition.lock()
        defer { condition.unlock() }
        // A subtitle file's segment is made from its cues at once; FFmpeg has no part in it.
        if let cues = external[track] {
            let segment = RemuxSegment()
            segment.join()
            segment.append(Data(RemuxPlan.webVTT(plan.cues(cues, segment: index), offset: Self.offset).utf8))
            segment.finish()
            return segment
        }
        let key = Key(track: track, segment: index)
        if let translation = translations[track] { return translatedSegment(key, translation) }
        let segment: RemuxSegment
        if let existing = segments[key], existing.state != .failed { segment = existing }
        else { segment = RemuxSegment(); segments[key] = segment }
        segment.join()
        if plan.tracks[track].kind == .audio { asked[track] = Date() }
        if plan.tracks[track].kind == .subtitle { subtitlesAsked = Date() }
        // Where AVPlayer plays: its picture and sound. It reads subtitle renditions far ahead (#1383), which would
        // send the segments made ahead, and those kept, there instead.
        else { latest = index }
        // A segment no one waits for gives way to this one, unless this one is made already: AVPlayer catching up
        // with the segments made ahead doesn't throw away the one being made.
        if let producing, producing != index, segment.state != .done, !segments.contains(where: { $0.key.segment == producing && $0.value.readers > 0 }) { abandon = true }
        condition.broadcast()
        return segment
    }

    /// A twin's segment: its source's cues for the segment, translated. Made once; one whose translation failed is
    /// served as it was and translated again when asked for again. Called with the lock held.
    private func translatedSegment(_ key: Key, _ translation: Translation) -> RemuxSegment {
        if let existing = translated[key], existing.state != .failed { existing.join(); return existing }
        let segment = RemuxSegment()
        segment.join()
        translated[key] = segment
        Task { [self] in
            guard let cues = await cues(track: translation.source, segment: key.segment) else {
                condition.withLock { translated[key] = nil }
                segment.fail()
                return
            }
            let began = Date()
            let result = await SubtitleTranslation.translate(cues, from: translation.language, with: translation.translator)
            segment.append(Data(RemuxPlan.webVTT(result.cues, offset: Self.offset).utf8))
            // The first failure is logged; later ones are most likely the same.
            let report = condition.withLock { () -> Bool in
                guard !result.translated else { return false }
                translated[key] = nil
                defer { translationFailed = true }
                return !translationFailed
            }
            segment.finish()
            if let error = result.error {
                if report { Diagnostics.shared.record(.warning, "subtitles", "translation failed segment=\(key.segment) \(error)") }
            } else if !cues.isEmpty {
                Diagnostics.shared.record(.debug, "subtitles", "translated segment=\(key.segment) cues=\(cues.count) ms=\(Int(Date().timeIntervalSince(began) * 1000))")
            }
        }
        return segment
    }

    /// A subtitle track's cues for one segment; nil when the segment can't be made.
    private func cues(track: Int, segment index: Int) async -> [RemuxPlan.Cue]? {
        let key = Key(track: track, segment: index)
        if let cues = condition.withLock({ external[track].map { plan.cues($0, segment: index) } ?? sourceCues[key] }) { return cues }
        // The file's own: made with the picture, else now.
        guard let segment = segment(track: track, index: index) else { return nil }
        defer { leave(segment) }
        var offset = 0
        do {
            while let bytes = try await segment.next(after: offset, cancelled: { false }) { offset += bytes.count }
        } catch { return nil }
        return condition.withLock { sourceCues[key] } ?? []
    }

    func leave(_ segment: RemuxSegment) {
        condition.lock()
        segment.leave()
        condition.broadcast()
        condition.unlock()
    }

    // MARK: - The FFmpeg thread

    private var input: OpaquePointer?
    private var cursor: OpaquePointer?
    private var writing: [Int: RemuxSegment] = [:]
    private var cues: [Int: [RemuxPlan.Cue]] = [:]
    /// The allocator the FFmpeg thread copies with while it makes a segment, and whether it failed: FFmpeg then stops
    /// reading and the segment fails, as one given up does.
    private var allocate: @Sendable (Int) -> UnsafeMutableRawPointer? = { malloc($0) }
    private var starved = false
    private var interrupted: Bool {
        if starved { return true }
        condition.lock(); defer { condition.unlock() }
        return closed || abandon
    }

    private func run(_ ready: OneShot<Void>) {
        do {
            try start()
            ready.resume(.success(()))
        } catch {
            ready.resume(.failure(error))
            finishRun()
            return
        }
        while let job = nextJob() { produce(job) }
        finishRun()
    }

    private func finishRun() {
        if let cursor { tvm_cursor_free(cursor) }
        for decoder in bitmapDecoders.values { tvm_bitmap_close(decoder) }
        bitmapDecoders = [:]
        if let input { tvm_close(input) }
        cursor = nil; input = nil
        condition.lock()
        for segment in segments.values where segment.state != .done { segment.fail() }
        segments.removeAll()
        let keepsSource = handedOff
        condition.unlock()
        guard !keepsSource else { return }
        let source = source
        Task { await source.close() }
    }

    private var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private func start() throws {
        let began = Date()
        var error = [CChar](repeating: 0, count: 256)
        guard let input = tvm_open(context, remuxRead, remuxInterrupted, source.length, &error, Int32(error.count)) else {
            throw TVError.unsupported(Self.message(error))
        }
        self.input = input
        format = String(cString: tvm_format(input))
        var streams: [RemuxPlan.Stream] = []
        var video: Int32 = -1, videoStart: Int64 = -1
        // ASS headers by stream, and the attachments that are fonts: copied while the input holds them.
        var headers: [Int: Data] = [:], fonts: [StyledSubtitleFont] = [], fontBytes = 0
        // A Blu-ray's clips name no languages; its playlist names them by PID (#884).
        let languages = (source as? DiscTitle)?.languages ?? [:]
        for index in 0..<tvm_stream_count(input) {
            var raw = TVMStream()
            guard tvm_stream(input, index, &raw) == 0 else { continue }
            var stream = Self.stream(raw, index: Int(index))
            if stream.language.isEmpty, let language = languages[stream.pid] { stream.language = language }
            if stream.kind == .video, video < 0, stream.width > 0 { video = index; videoStart = raw.startTime }
            streams.append(stream)
            if stream.kind == .subtitle, ["ass", "ssa"].contains(stream.codec), let bytes = raw.extradata, raw.extradataSize > 0 {
                headers[Int(index)] = Data(bytes: bytes, count: Int(raw.extradataSize))
            } else if stream.kind == .other, let bytes = raw.extradata, raw.extradataSize > 0, fontBytes + Int(raw.extradataSize) <= Self.fontBudget {
                let name = Self.tag(input, index, "filename"), mime = Self.tag(input, index, "mimetype")
                if StyledSubtitleFont.isFont(codec: stream.codec, name: name, mime: mime) {
                    fonts.append(StyledSubtitleFont(name: name, data: Data(bytes: bytes, count: Int(raw.extradataSize))))
                    fontBytes += Int(raw.extradataSize)
                }
            }
        }
        var keyframes: [Int64] = []
        if video >= 0 {
            let count = tvm_keyframes(input, video, nil, 0)
            if count > 0 {
                keyframes = [Int64](repeating: 0, count: Int(count))
                _ = tvm_keyframes(input, video, &keyframes, count)
            }
        }
        let device = device ?? Self.device()
        guard let plan = RemuxPlan.make(streams: streams, keyframes: keyframes, start: tvm_start_time(input), duration: tvm_duration(input),
                                        size: source.length, device: device) else {
            throw TVError.unsupported(L10n.text("This media cannot be played. Try another channel or source."))
        }
        if copyingPicture, let video = plan.tracks.first, video.kind == .video, video.mode != .copy || video.toneMap {
            throw TVError.unsupported("picture \(video.stream.codec) would be converted")
        }
        self.plan = plan
        let known = source, seconds = Double(tvm_duration(input)) / 1_000_000
        if seconds > 1 { Task { await known.learned(duration: seconds) } }
        let names = plan.subtitleNames()
        let assTracks = plan.tracks.indices.filter { plan.tracks[$0].kind == .subtitle && ["ass", "ssa"].contains(plan.tracks[$0].stream.codec) }
        condition.withLock {
            for track in assTracks {
                let position = plan.tracks.indices.filter { plan.tracks[$0].kind == .subtitle }.firstIndex(of: track) ?? 0
                styled[track] = StyledSubtitleEvents(name: names[track] ?? "", position: position, header: headers[plan.tracks[track].stream.index] ?? Data(), fonts: fonts)
            }
        }
        if !assTracks.isEmpty {
            Diagnostics.shared.record(.info, "subtitles", "styled tracks=\(assTracks.count) fonts=\(fonts.count) bytes=\(fontBytes)")
        }
        let bitmapTracks = plan.tracks.indices.filter { plan.tracks[$0].kind == .subtitle && RemuxPlan.bitmapCodecs.contains(plan.tracks[$0].stream.codec) }
        let videoSize = plan.tracks.first.map { CGSize(width: $0.stream.width, height: $0.stream.height) } ?? .zero
        for track in bitmapTracks {
            guard let decoder = tvm_bitmap_open(input, Int32(plan.tracks[track].stream.index)) else { continue }
            bitmapDecoders[track] = decoder
            let position = plan.tracks.indices.filter { plan.tracks[$0].kind == .subtitle }.firstIndex(of: track) ?? 0
            let bitmap = BitmapSubtitleTrack(name: names[track] ?? "", position: position, videoSize: videoSize,
                                             isPGS: plan.tracks[track].stream.codec == "hdmv_pgs_subtitle")
            condition.withLock { bitmaps[track] = bitmap }
        }
        if !bitmapTracks.isEmpty {
            Diagnostics.shared.record(.info, "subtitles", "bitmap tracks=\(bitmapTracks.map { plan.tracks[$0].stream.codec }) decoders=\(bitmapDecoders.count)")
        }
        var tracks = plan.tracks.map { track in
            TVMTrack(stream: Int32(track.stream.index), mode: track.mode.rawValue, bitRate: Int32(track.bitRate),
                     channels: Int32(track.channels), dolbyVision: track.dolbyVision.rawValue, toneMap: track.toneMap ? 1 : 0,
                     width: Int32(track.width), height: Int32(track.height), deinterlace: 0)
        }
        guard let cursor = tvm_cursor_create(input, &tracks, Int32(tracks.count), Self.offset) else { throw TVError.unsupported("remux cursor") }
        self.cursor = cursor
        startTime = videoStart >= 0 ? videoStart : tvm_start_time(input)
        for (index, track) in plan.tracks.enumerated() where track.kind == .video || track.kind == .audio {
            let segment = RemuxSegment()
            writing = [index: segment]
            allocate = allocator; starved = false
            let status = tvm_cursor_init(cursor, Int32(index), context, remuxWrite, &error, Int32(error.count))
            writing = [:]
            guard !starved else { starved = false; throw TVError.unsupported("out of memory") }
            guard status >= 0 else { throw TVError.unsupported("\(track.stream.codec): \(Self.message(error))") }
            let data = segment.bytes
            initializations[index] = data
            codecs[index] = plan.codec(track: index, initialization: data)
        }
        makePlaylists()
        for index in plan.tracks.indices where plan.tracks[index].kind != .other { playlists[index] = plan.mediaPlaylist(track: index) }
        let summary = plan.tracks.map { "\($0.stream.codec)\($0.stream.language.isEmpty ? "" : ":\($0.stream.language)")\($0.mode == .copy ? "" : ">\($0.mode)")\($0.toneMap ? "(sdr)" : "")" }.joined(separator: ",")
        Diagnostics.shared.record(.info, "remux", "open format=\(format) tracks=\(summary) segments=\(plan.segments) keyframes=\(keyframes.count) size=\(source.length) transfer=\(plan.tracks[0].stream.colorTransfer) dovi=\(plan.tracks[0].stream.doviProfile).\(plan.tracks[0].stream.doviCompatibility)\([0: "", 1: " mel", 2: " fel"][plan.tracks[0].stream.doviEnhancement] ?? "")\(plan.tracks[0].stream.doviSeparateLayer ? " separate" : "") dv=\(plan.tracks[0].dolbyVision) hdr=\(device.hdr) ms=\(Int(Date().timeIntervalSince(began) * 1000))")
    }

    private struct Job { var segment: Int, active: [UInt8] }

    /// The oldest segment someone waits for, else the one after the last made while AVPlayer is close behind.
    private func nextJob() -> Job? {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if closed { return nil }
            abandon = false
            let waited = segments.filter { $0.value.state == .waiting && $0.value.readers > 0 }.min { $0.value.created < $1.value.created }?.key.segment
            var index = waited
            if index == nil, let produced, produced + 1 < plan.segments, makesAhead(produced + 1), storedBytes < budget { index = produced + 1 }
            if let index {
                if let job = job(index) { producing = index; return job }
                continue
            }
            condition.wait()
        }
    }

    private var storedBytes: Int { segments.values.reduce(0) { $0 + $1.count } }

    /// Whether segment `next` is made before AVPlayer asks for it. The ones made past the segment it asked for
    /// last stay within half the budget, so keeping the budget evicts segments already played, not these.
    private func makesAhead(_ next: Int) -> Bool {
        guard Self.makesAhead(next, latest: latest, bounds: plan.bounds) else { return false }
        return segments.filter { $0.key.segment > latest }.reduce(0) { $0 + $1.value.count } < budget / 2
    }

    /// Whether segment `next` begins less than `ahead` after the end of segment `latest`; the one right after
    /// it always does.
    static func makesAhead(_ next: Int, latest: Int, bounds: [Int64]) -> Bool {
        next <= latest + 1 || bounds[next] < bounds[min(latest + 1, bounds.count - 1)] + ahead
    }

    /// Whether a segment is made with its picture and sound: the first time, and when the picture itself is asked for
    /// again. A subtitle or a sound asked for long after its picture was played doesn't bring back the picture.
    static func makesWhole(_ index: Int, pictured: Set<Int>, asked: Bool) -> Bool { asked || !pictured.contains(index) }

    /// Seconds of picture made past `end`, where what AVPlayer loaded stops on the item's clock: segments ready to play
    /// that it hasn't asked for yet. The seek bar left them out, and jumped once a seek had them read (#10249).
    func madeAhead(after end: Double) -> Double {
        condition.withLock {
            guard !closed, let plan, end.isFinite, abs(end) < 1e9, let picture = plan.tracks.firstIndex(where: { $0.kind == .video }) else { return 0 }
            return Double(Self.made(after: Int64(end * 1_000_000) &+ startTime, bounds: plan.bounds) { segments[Key(track: picture, segment: $0)]?.state == .done }) / 1_000_000
        }
    }

    /// How far the unbroken run of finished segments from `end` on reaches past it. AVPlayer's loaded range stops about
    /// where a segment does, not exactly there.
    static func made(after end: Int64, bounds: [Int64], done: (Int) -> Bool) -> Int64 {
        guard bounds.count > 1, var index = bounds.dropLast().lastIndex(where: { $0 <= end + 500_000 }) else { return 0 }
        var reached = end
        while index < bounds.count - 1, done(index) { reached = max(reached, bounds[index + 1]); index += 1 }
        return reached - end
    }

    /// The tracks a segment is made for: those asked for, the picture, the audio AVPlayer plays, the subtitles
    /// (which cost nothing). Tracks it already has are left out.
    private func job(_ index: Int) -> Job? {
        var active = [UInt8](repeating: 0, count: plan.tracks.count)
        let recent = asked.filter { Date().timeIntervalSince($0.value) < 30 }.map(\.key)
        // None lately (AVPlayer has its sound far ahead): the one it plays, else the file's default. Made for the default
        // while another was chosen, each segment was read twice.
        let audio = recent.isEmpty ? [asked.max { $0.value < $1.value }?.key ?? plan.defaultAudio].compactMap { $0 } : recent
        let picture = plan.tracks.firstIndex { $0.kind == .video }
        let whole = Self.makesWhole(index, pictured: pictured, asked: picture.map { segments[Key(track: $0, segment: index)]?.readers ?? 0 > 0 } ?? true)
        writing = [:]
        for (track, kind) in plan.tracks.map(\.kind).enumerated() where external[track] == nil && translations[track] == nil {
            let key = Key(track: track, segment: index)
            let existing = segments[key]
            let wanted = existing?.readers ?? 0 > 0 || kind == .subtitle || whole && (kind == .video || audio.contains(track))
            guard wanted, existing == nil || existing?.state == .waiting || existing?.state == .failed else { continue }
            let segment = existing?.state == .waiting ? existing! : RemuxSegment()
            segment.state = .producing
            segments[key] = segment
            writing[track] = segment
            active[track] = 1
        }
        guard !writing.isEmpty else {
            if produced == nil || index > produced! { produced = index }
            return nil
        }
        return Job(segment: index, active: active)
    }

    private func produce(_ job: Job) {
        let index = job.segment
        let start = plan.bounds[index], end = index + 1 == plan.segments ? -1 : plan.bounds[index + 1]
        let subtitles = job.active.indices.filter { job.active[$0] == 1 && plan.tracks[$0].kind == .subtitle }
        // A segment reached by a seek, with subtitles on: the lines that began just before it are read first.
        let looksBack = condition.withLock {
            index > 0 && !subtitles.isEmpty && !scanned.contains(index - 1) && subtitlesAsked.map { Date().timeIntervalSince($0) < 300 } == true
        }
        if looksBack { lookBack(before: index, tracks: subtitles) }
        cues = [:]
        var error = [CChar](repeating: 0, count: 256)
        let began = Date()
        allocate = allocator; starved = false
        var status = job.active.withUnsafeBufferPointer { active in
            tvm_cursor_segment(cursor, start, end, active.baseAddress, context, remuxWrite, remuxCue, &error, Int32(error.count))
        }
        // Bytes it couldn't keep: the segment is made again when asked for, and the segments kept that no one reads
        // are let go, so there is memory to make it with.
        let outOfMemory = starved
        starved = false
        if outOfMemory { status = min(status, -1) }
        condition.lock()
        let gaveWay = abandon || closed || outOfMemory
        if status < 0, abandon, !closed { abandoned += 1 }
        if status == TVM_ERROR_DOLBY_VISION { reshapeFailed = true }
        producing = nil
        for (track, segment) in writing {
            let key = Key(track: track, segment: index)
            if status >= 0 {
                if plan.tracks[track].kind == .subtitle {
                    // The segment's own lines and those of earlier segments still on screen in it, each with its whole timing.
                    let known = remember(cues[track] ?? [], track: track)
                    let carried = plan.cues(known, segment: index)
                    segment.append(Data(RemuxPlan.webVTT(carried, offset: Self.offset).utf8))
                    if translations.values.contains(where: { $0.source == track }) { sourceCues[key] = carried }
                }
                if plan.tracks[track].kind == .video { pictured.insert(index) }
                segment.finish()
            } else if gaveWay {
                // Made again from the start when someone asks for it.
                segment.fail()
                segments[key] = nil
            } else {
                segment.fail()
            }
        }
        writing = [:]
        var released = 0
        if outOfMemory {
            for (key, segment) in segments where segment.state == .done && segment.readers == 0 && plan.tracks[key.track].kind != .subtitle {
                released += segment.count
                segments[key] = nil
            }
        }
        if status >= 0, !subtitles.isEmpty { scanned.insert(index) }
        // A segment that fails is not tried again until AVPlayer asks for it again.
        if !gaveWay { produced = index }
        evict()
        condition.unlock()
        if outOfMemory {
            Diagnostics.shared.record(.warning, "remux", "segment=\(index) out of memory; let go of \(released >> 20) MB kept")
        } else if status < 0, !gaveWay {
            Diagnostics.shared.record(.error, "remux", "segment=\(index) format=\(format) \(Self.message(error)) status=\(status)")
        } else if status >= 0 {
            Diagnostics.shared.record(.debug, "remux", "segment=\(index) tracks=\(job.active.enumerated().filter { $0.element == 1 }.map(\.offset)) ms=\(Int(Date().timeIntervalSince(began) * 1000))")
        }
    }

    /// Reads the subtitle packets of the stretch before segment `index` (at most `lookBack` long), and nothing else:
    /// the other tracks' packets are passed over unread. The cursor then goes on into the segment itself.
    private func lookBack(before index: Int, tracks: [Int]) {
        var active = [UInt8](repeating: 0, count: plan.tracks.count)
        for track in tracks { active[track] = 1 }
        let end = plan.bounds[index], start = max(plan.bounds[0], end - Self.lookBack)
        let held = writing
        writing = [:]; cues = [:]
        var error = [CChar](repeating: 0, count: 256)
        let began = Date()
        let status = active.withUnsafeBufferPointer { active in
            tvm_cursor_segment(cursor, start, end, active.baseAddress, context, remuxWrite, remuxCue, &error, Int32(error.count))
        }
        let found = cues
        cues = [:]; writing = held
        guard status >= 0 else { return }
        condition.withLock { for (track, list) in found { remember(list, track: track) } }
        Diagnostics.shared.record(.debug, "subtitles", "looked back segment=\(index) cues=\(found.values.map(\.count).reduce(0, +)) ms=\(Int(Date().timeIntervalSince(began) * 1000))")
    }

    /// Keeps the segments near where AVPlayer reads within the memory budget; read ones go first, and pictures before
    /// sound. Subtitles stay: they are a few hundred bytes each, and AVPlayer asks for them minutes after the picture. Let
    /// go with it, each cost reading its stretch of the film again, 20 MB of a 4K one, until playback ran dry (#10328).
    private func evict() {
        var total = storedBytes
        guard total > budget else { return }
        let candidates = segments.filter { $0.value.state == .done && $0.value.readers == 0 && plan.tracks[$0.key.track].kind != .subtitle }
            .map { (key: $0.key, value: $0.value, order: Self.evictionOrder(served: $0.value.served, sound: plan.tracks[$0.key.track].kind == .audio,
                                                                           distance: abs($0.key.segment - latest))) }
            .sorted { $0.order < $1.order }
        for (key, segment, _) in candidates where total > budget {
            total -= segment.count
            segments[key] = nil
        }
    }

    /// What goes first (the lowest): read before unread, picture before sound, far before near.
    static func evictionOrder(served: Bool, sound: Bool, distance: Int) -> (Int, Int, Int) { (served ? 0 : 1, sound ? 1 : 0, -distance) }

    // MARK: - Callbacks from FFmpeg

    fileprivate func read(at offset: Int64, into buffer: UnsafeMutablePointer<UInt8>, size: Int) -> Int32 {
        if offset >= source.length { return 0 }
        let result = ReadResult()
        let done = DispatchSemaphore(value: 0)
        let source = source
        let task = Task {
            do {
                // A passing -1004 while reading an open range response escapes `StreamingRemuxSource.reopen` and
                // used to fail the segment and send AVPlayer HTTP 500; give it a short bounded retry here instead.
                result.data = try await RemuxReadRecovery.perform { try await source.read(at: offset, count: size) }
            } catch { result.error = error }
            done.signal()
        }
        while done.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
            if interrupted { task.cancel(); return -1 }
        }
        guard let data = result.data, !data.isEmpty else {
            if let error = result.error, !interrupted, !TransientRetry.isCancellation(error) {
                // Reported once per run of failures, not once per read: AVPlayer asks for a failed segment again at
                // once, and each try read the same dead link again (41 installs, 3,928 reports of one -1004 in a week).
                // After a few in a row the next read waits, so a link that stays dead costs seconds, not a storm.
                let (report, wait) = readFailures.fail()
                if report { Diagnostics.shared.failure("remux", "read offset=\(offset) run=\(readFailures.count)", error) }
                let until = Date().addingTimeInterval(wait)
                while Date() < until, !interrupted { Thread.sleep(forTimeInterval: 0.1) }
            }
            return result.error == nil ? 0 : -1
        }
        if let run = readFailures.succeed() { Diagnostics.shared.record(.info, "remux", "reads again after \(run) failed") }
        let count = min(size, data.count)
        data.copyBytes(to: buffer, count: count)
        return Int32(count)
    }

    fileprivate func write(track: Int, bytes: UnsafePointer<UInt8>, size: Int) {
        guard !starved, let segment = writing[track] else { return }
        // Copied into memory of its own, which may not be had: `Data(bytes:count:)` traps when malloc fails (TestFlight
        // build 91 on iOS 27.3, after hours of playback). The segment fails instead (`produce`).
        guard let copy = allocate(size) else { starved = true; return }
        copy.copyMemory(from: bytes, byteCount: size)
        segment.append(Data(bytesNoCopy: copy, count: size, deallocator: .free))
    }

    fileprivate func cue(track: Int, start: Int64, end: Int64, text: Data) {
        // A bitmap subtitle: decoded now, in the order the file holds it (PGS builds on what came before), and
        // drawn by the player. Its WebVTT rendition stays empty.
        if let decoder = bitmapDecoders[track] {
            var subtitle = TVMBitmapSubtitle()
            let decoded = text.withUnsafeBytes { raw in
                tvm_bitmap_decode(decoder, raw.bindMemory(to: UInt8.self).baseAddress, Int32(raw.count), start, end > start ? end - start : -1, &subtitle)
            }
            if decoded == 1 {
                bitmaps[track]?.add(subtitle, offset: startTime)
                tvm_bitmap_clear(&subtitle)
            }
            return
        }
        // The raw event for libass, on the item's clock (which starts where the picture does).
        if let events = styled[track] {
            let ends = end > start ? end : start + 4_000_000
            events.add(text, start: start - startTime, end: ends - startTime)
        }
        guard let value = RemuxPlan.cueText(text, codec: plan.tracks[track].stream.codec) else { return }
        cues[track, default: []].append(RemuxPlan.Cue(start: start, end: end > start ? end : start + 4_000_000, text: value))
    }

    fileprivate var isInterrupted: Bool { interrupted }

    // MARK: -

    private static func tag(_ input: OpaquePointer, _ index: Int32, _ key: String) -> String {
        var value = [CChar](repeating: 0, count: 256)
        guard tvm_stream_tag(input, index, key, &value, Int32(value.count)) >= 0 else { return "" }
        return message(value)
    }

    private static func message(_ error: [CChar]) -> String {
        String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// What this device decodes, and whether AVPlayer shows HDR here right now: not after it refused HDR once,
    /// nor while the screen is mirrored or recorded.
    static func device() -> RemuxPlan.Device {
        var device = RemuxPlan.Device(hevc: VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC),
                                      av1: VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1),
                                      hevcEncoder: VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC),
                                      hdr: AVPlayer.eligibleForHDRPlayback && !Remux.refusesHDR && !Remux.screenCaptured)
        device.dolbyVision = device.hdr && !Remux.refusesDolbyVision
        device.bitmapSubtitles = tvm_bitmap_available("hdmv_pgs_subtitle") != 0
        device.losslessSound = tvm_encoder_available("flac") != 0
        #if !os(macOS)
        device.deinterlace = true
        // An Apple TV or iPhone tone maps a 4K picture too slowly to keep up; one that shows no HDR gets 1080p.
        device.toneMapWidth = 1920
        device.toneMapHeight = 1080
        #endif
        return device
    }

    static func stream(_ raw: TVMStream, index: Int) -> RemuxPlan.Stream {
        func text<T>(_ value: T) -> String {
            withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        let kind: RemuxPlan.Stream.Kind = switch raw.kind {
        case Int32(TVMKindVideo): .video
        case Int32(TVMKindAudio): .audio
        case Int32(TVMKindSubtitle): .subtitle
        default: .other
        }
        return RemuxPlan.Stream(index: index, kind: kind, codec: text(raw.codec), profile: Int(raw.profile), level: Int(raw.level),
                                width: Int(raw.width), height: Int(raw.height), bitDepth: Int(raw.bitDepth), chroma: Int(raw.chroma),
                                frameRate: raw.frameRate, colorTransfer: Int(raw.colorTransfer), doviProfile: Int(raw.doviProfile),
                                doviCompatibility: Int(raw.doviCompatibility), doviUndeclared: raw.doviUndeclared != 0,
                                doviEnhancement: Int(raw.doviEnhancement),
                                doviSeparateLayer: raw.doviSeparateLayer != 0,
                                intraRefresh: raw.intraRefresh != 0, interlaced: raw.interlaced != 0,
                                sampleRate: Int(raw.sampleRate), channels: Int(raw.channels),
                                bitRate: raw.bitRate, language: text(raw.language), title: text(raw.title),
                                isDefault: raw.isDefault != 0, isForced: raw.isForced != 0, isText: raw.isText != 0, pid: Int(raw.id))
    }

    private static let logOnce: Void = {
        tvm_set_log { level, message in
            guard let message else { return }
            Diagnostics.shared.record(level <= 16 ? .warning : .debug, "remux", "ffmpeg \(String(cString: message))")
        }
    }()
    static func installLog() { _ = logOnce }
}

private final class ReadResult: @unchecked Sendable {
    var data: Data?
    var error: Error?
}

private func session(_ context: UnsafeMutableRawPointer?) -> RemuxSession {
    Unmanaged<RemuxSession>.fromOpaque(context!).takeUnretainedValue()
}

private let remuxRead: TVMReadFunction = { context, offset, buffer, size in
    session(context).read(at: offset, into: buffer!, size: Int(size))
}
private let remuxInterrupted: TVMInterruptFunction = { context in session(context).isInterrupted ? 1 : 0 }
private let remuxWrite: TVMWriteFunction = { context, track, bytes, size in
    guard let bytes, size > 0 else { return }
    session(context).write(track: Int(track), bytes: bytes, size: Int(size))
}
private let remuxCue: TVMCueFunction = { context, track, start, end, text, size in
    guard let text, size > 0 else { return }
    session(context).cue(track: Int(track), start: start, end: end, text: Data(bytes: text, count: Int(size)))
}

/// One track's segment: its bytes as they are written, and the requests that read them.
final class RemuxSegment: @unchecked Sendable {
    enum State { case waiting, producing, done, failed }
    /// About the most a read hands out at once. A segment of a high-bitrate video runs to tens of MB, and one grown
    /// in a single buffer and copied whole for each read could not be allocated on a phone short of memory
    /// (Data traps 10614fb85d7d, 0ca7453db52f, bab57b807cf7).
    static let readSize = 1 << 20
    private let lock = NSLock()
    /// The bytes in the pieces they were written in, so a segment never grows by copying into a bigger buffer.
    private var pieces: [Data] = []
    private var total = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var _state = State.waiting
    private var _readers = 0
    private var _served = false
    let created = Date()

    var state: State {
        get { lock.withLock { _state } }
        set { lock.withLock { _state = newValue } }
    }
    var readers: Int { lock.withLock { _readers } }
    var served: Bool { lock.withLock { _served } }
    var count: Int { lock.withLock { total } }
    /// All the bytes in one buffer: for small segments only (an initialization segment, subtitles).
    var bytes: Data { lock.withLock { joined(from: 0, most: .max) } }

    func join() { lock.withLock { _readers += 1 } }
    func leave() { lock.withLock { _readers -= 1 } }

    func append(_ bytes: Data) { wake { pieces.append(bytes); total += bytes.count } }
    func finish() { wake { _state = .done } }
    func fail() { wake { _state = .failed } }
    /// Wakes the readers, so one whose request was cancelled can stop.
    func poke() { wake {} }

    private func wake(_ change: () -> Void) {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            change()
            defer { waiters.removeAll() }
            return waiters
        }
        for waiter in waiting { waiter.resume() }
    }

    /// The bytes from `offset` on, whole pieces until about `most` of them. Call with the lock held.
    private func joined(from offset: Int, most: Int) -> Data {
        var index = 0, start = 0
        while index < pieces.count, start + pieces[index].count <= offset { start += pieces[index].count; index += 1 }
        guard index < pieces.count else { return Data() }
        let first = pieces[index]
        if offset == start, first.count >= min(most, total - start) { return first }
        var out = Data(capacity: min(most, total - offset) + first.count)
        out.append(first[(first.startIndex + offset - start)...])
        index += 1
        while index < pieces.count, out.count < most { out.append(pieces[index]); index += 1 }
        return out
    }

    /// The bytes after `offset` once there are any, at most about `readSize` at a time; nil at the end. Throws when
    /// the segment failed.
    func next(after offset: Int, cancelled: @Sendable () -> Bool) async throws -> Data? {
        while true {
            if cancelled() { throw CancellationError() }
            enum Step { case bytes(Data), end, failed, wait }
            let step: Step = lock.withLock {
                if total > offset { return .bytes(joined(from: offset, most: Self.readSize)) }
                switch _state {
                case .done: _served = true; return .end
                case .failed: return .failed
                default: return .wait
                }
            }
            switch step {
            case .bytes(let bytes): return bytes
            case .end: return nil
            case .failed: throw TVError.unsupported("segment failed")
            case .wait:
                await withCheckedContinuation { continuation in
                    let ready = lock.withLock { () -> Bool in
                        if total > offset || _state == .done || _state == .failed { return true }
                        waiters.append(continuation)
                        return false
                    }
                    if ready { continuation.resume() }
                }
            }
        }
    }
}
