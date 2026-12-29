import Foundation
import Network

/// Plays files AVPlayer can't open: MKV and WebM, AVI, FLV, WMV/ASF, RMVB, MPEG program streams. They are
/// repackaged as HLS that AVPlayer plays like any other stream, so the picture keeps hardware decoding,
/// AirPlay audio, picture in picture and the player's own controls. See `RemuxSession`.
public enum Remux {
    /// Whether a file starting with these bytes is one the repackager opens and AVPlayer doesn't.
    public static func handles(_ head: Data) -> Bool {
        if DiscImage.handles(head) { return true }
        let bytes = [UInt8](head.prefix(16))
        guard bytes.count >= 4 else { return false }
        func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        if bytes[0..<4].elementsEqual([0x1A, 0x45, 0xDF, 0xA3]) { return true }                       // Matroska, WebM
        if bytes.count >= 12, text(0..<4) == "RIFF", text(8..<12) == "AVI " { return true }
        if text(0..<3) == "FLV" { return true }
        if bytes[0..<4].elementsEqual([0x30, 0x26, 0xB2, 0x75]) { return true }                       // ASF (WMV)
        if text(0..<4) == ".RMF" { return true }                                                      // RealMedia
        if bytes[0..<4].elementsEqual([0x00, 0x00, 0x01, 0xBA]) { return true }                       // MPEG program stream
        return false
    }

    /// Whether a link names such a file, for addresses whose bytes aren't read before playing.
    public static func handles(name: String) -> Bool {
        ["mkv", "webm", "avi", "flv", "f4v", "wmv", "asf", "rm", "rmvb", "mpg", "mpeg", "vob", "divx", "xvid"]
            .contains((name as NSString).pathExtension.lowercased())
    }

    /// Whether a file starting with these bytes is an MP4 (ISO base media) file: one that begins with its `ftyp` box.
    public static func isMP4(_ head: Data) -> Bool {
        let bytes = [UInt8](head.prefix(8))
        return bytes.count == 8 && bytes[4..<8].elementsEqual(Array("ftyp".utf8))
    }

    /// Whether repackaging shows a picture AVPlayer can't decode in the file itself, from its sample entries:
    /// HEVC that an MP4 tags `hev1` (`dvhe`) and H.264 tagged `avc3` (its parameter sets inside the stream, which
    /// AVPlayer plays as sound alone, #6633) play inside HLS as they are, and VP9 and ByteVC2 (`bvc2`, Hongguo, #957)
    /// are converted. AV1 isn't, as FFmpeg here has no decoder for it.
    public static func showsPicture(_ codecs: [String]) -> Bool {
        !codecs.isEmpty && codecs.allSatisfy { ["hev1", "dvhe", "avc3", "vp09", "bvc2"].contains($0) }
    }

    /// Opens the file and returns the address of its HLS master playlist on a loopback server. `subtitles`, the
    /// files beside it, are fetched (with `headers`) while the file opens and join its own subtitles. The picture
    /// waits for them at most `subtitleGrace` after the file is open; any later the player shows them itself
    /// (`subtitleSources`, #576). With `copyingPicture` it fails rather than convert the picture.
    public static func open(_ source: RemuxSource, subtitles: [ExternalSubtitle] = [], headers: [String: String] = [:],
                            copyingPicture: Bool = false) async throws -> URL {
        try await open(source, subtitles: subtitles, headers: headers, session: .shared, copyingPicture: copyingPicture)
    }

    static func open(_ original: RemuxSource, subtitles: [ExternalSubtitle], headers: [String: String], session subtitleSession: URLSession,
                     translator: (any SubtitleTranslating)? = SubtitleTranslation.translator, device: RemuxPlan.Device? = nil,
                     copyingPicture: Bool = false) async throws -> URL {
        // A Blu-ray or DVD image plays its main title.
        let source: RemuxSource
        do { source = try await DiscImage.title(original) ?? original }
        catch { await original.close(); throw error }
        let loading = Task { await SubtitleFile.load(subtitles, headers: headers, session: subtitleSession) }
        let session = RemuxSession(source: source, device: device, copyingPicture: copyingPicture)
        do { try await session.open() } catch { loading.cancel(); throw error }
        session.add(await waiting(for: loading, atMost: subtitleGrace))
        if let translator { await session.addTranslations(translator) }
        RemuxStore.shared.add(session)
        do {
            let base = try await RemuxServer.shared.base()
            return base.appending(path: "\(session.id)/master.m3u8")
        } catch {
            RemuxStore.shared.remove(session.id)?.close()
            throw error
        }
    }

    /// How long an open file waits for its subtitle files once the picture is ready.
    static let subtitleGrace: Duration = .seconds(2)

    /// The files `loading` fetched, or none if it takes longer than `limit` (it is cancelled then).
    static func waiting(for loading: Task<[SubtitleFile.Track], Never>, atMost limit: Duration) async -> [SubtitleFile.Track] {
        await withTaskGroup(of: [SubtitleFile.Track]?.self) { group in
            group.addTask { await loading.value }
            group.addTask { try? await Task.sleep(for: limit); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            guard let first else {
                loading.cancel()
                Diagnostics.shared.record(.info, "subtitles", "files late; the player shows them")
                return []
            }
            return first
        }
    }

    /// The addresses of the subtitle files that are tracks of the stream at `url`: the player leaves these to
    /// AVPlayer and shows the rest itself.
    public static func subtitleSources(_ url: URL) -> Set<URL> { session(url)?.subtitleSources ?? [] }

    /// Text renditions the player can draw independently, using cues already read for the stream. Names and
    /// positions match its subtitle menu; bitmap tracks and translated twins are left to their own renderers.
    public static func textSubtitles(_ url: URL) -> [RemuxTextSubtitleTrack] { session(url)?.textSubtitles ?? [] }

    /// How far ahead AVPlayer is asked to buffer a repackaged file whose bytes are all on this device (`readsOnDevice`),
    /// in seconds, sized to the device's memory. Loopback HTTP runs at gigabit speed, so leaving
    /// `preferredForwardBufferDuration` at 0 lets AVPlayer pull 100+ seconds of 4K segments into `mediaplaybackd` /
    /// `videocodecd` / `mediaparserd` (>1.5 GB on a 3 GB Apple TV), pushing the device into Jetsam OOM during
    /// multi-episode playback (#8261).
    public static func forwardBufferDuration(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Double {
        #if os(macOS)
        return 60
        #else
        return physicalMemory <= 4 << 30 ? 20 : 30
        #endif
    }

    /// Whether `url` is the repackager serving a file whose bytes are all on this device (`RemuxSource.isOnDevice`).
    /// Only there is AVPlayer's read-ahead capped (`forwardBufferDuration`): whatever it gives up is made again at
    /// once from the disk. A file read from a link, a drive or a plugin's server keeps the system's read-ahead, which
    /// carries playback over the network's slow stretches; capped there, a slow stretch stalls the picture sooner.
    public static func readsOnDevice(_ url: URL) -> Bool { session(url)?.source.isOnDevice ?? false }

    /// Whether `url` is served by the repackager: a file (`open`) or an HLS stream (`HLSRemux`).
    public static func isRemuxed(_ url: URL) -> Bool { identifier(url).map(RemuxStore.shared.contains) ?? false }

    /// Whether the repackaged file has sound: a file AVPlayer hears none in is repackaged only when it does (#1774).
    public static func hasSound(_ url: URL) -> Bool { session(url)?.plan.tracks.contains { $0.kind == .audio } ?? false }

    /// Whether `url` is an HLS stream the repackager serves (`HLSRemux`).
    public static func isSegmented(_ url: URL) -> Bool { identifier(url).flatMap(RemuxStore.shared.stream) != nil }

    /// Whether the picture behind `url` is served as HDR (PQ or HLG), not converted to SDR.
    public static func isHDR(_ url: URL) -> Bool {
        if let stream = identifier(url).flatMap(RemuxStore.shared.stream) { return stream.copiesHDR }
        guard let plan = session(url)?.plan, plan.tracks.first?.kind == .video else { return false }
        return plan.videoRange != "SDR"
    }

    /// Whether the repackager converts the picture behind `url` from HDR to SDR: the work the mpv engine does better,
    /// at full size and with nothing encoded again (`Docs/mpv-player-plan.md`). Not Dolby Vision 5, whose colours
    /// only the repackager reshapes.
    public static func convertsHDRPicture(_ url: URL) -> Bool {
        guard let track = session(url)?.plan?.tracks.first, track.kind == .video else { return false }
        return track.toneMap && track.stream.doviProfile != 5
    }

    /// Whether the picture behind `url` is AV1 that is converted, as AVPlayer here can't show it as it is
    /// (`RemuxPlan.Track.convertsAV1`): AetherEngine plays it instead (`AV1Playback`).
    public static func convertsAV1Picture(_ url: URL) -> Bool {
        guard let track = session(url)?.plan?.tracks.first, track.kind == .video else { return false }
        return track.convertsAV1
    }

    /// Stops repackaging the file behind `url` and returns its source, still open, for the mpv engine to play;
    /// nil when the repackager doesn't serve that file. Whoever takes it closes it.
    public static func handOff(_ url: URL) -> RemuxSource? {
        guard let id = identifier(url), let session = RemuxStore.shared.session(id) else { return nil }
        _ = RemuxStore.shared.remove(id)
        return session.handOff()
    }

    /// Whether the picture behind `url` is Dolby Vision profile 5, served as it is: it has no HDR10 picture to
    /// convert to SDR, so a device that refuses it refuses it again.
    public static func isDolbyVision(_ url: URL) -> Bool { session(url)?.plan.isDolbyVision ?? false }

    /// What the master playlist of the stream at `url` tells AVPlayer about its picture (codecs, size, frame
    /// rate, range), for a failure report; nil when the repackager doesn't serve it.
    public static func variant(_ url: URL) -> String? { session(url)?.variant }

    /// An HDR or Dolby Vision picture served as it is: what an Apple TV switches its display to before AVPlayer
    /// opens it (in SDR mode AVPlayer refuses an HDR variant of an HLS stream).
    public struct HDRPicture: Sendable, Equatable {
        public let width: Int, height: Int
        public let frameRate: Double
        /// FFmpeg's AVColorTransferCharacteristic: 16 is PQ, 18 is HLG.
        public let transfer: Int
        public let dolbyVision: Bool
    }

    /// The picture behind `url` when it is served as HDR, not converted to SDR; nil otherwise. Dolby Vision when the
    /// master playlist names it: profile 5, or profile 8 (and 7 made 8.1) on its HDR10 base, which AVKit shows in
    /// Dolby Vision too. Asked for as HDR10, the TV stayed in HDR10 with "Match Dynamic Range for HDR Only" (#4390).
    public static func hdrPicture(_ url: URL) -> HDRPicture? {
        guard let session = session(url), let plan = session.plan, let video = plan.tracks.first, video.kind == .video,
              plan.videoRange != "SDR" else { return nil }
        return HDRPicture(width: video.stream.width, height: video.stream.height, frameRate: video.stream.frameRate,
                          transfer: plan.videoRange == "HLG" ? 18 : 16,
                          dolbyVision: plan.isDolbyVision || session.variant?.contains("dvh1.") == true)
    }

    /// The source's Dolby Vision, whatever plays it: its profile, and for profile 7 whether its enhancement layer is full
    /// (FEL) or minimal (MEL), as its first RPU says. Nil when the picture behind `url` has none, or the repackager
    /// doesn't serve it. Read it before `handOff`, which forgets the file.
    public static func dolbyVisionSource(_ url: URL) -> DolbyVisionSource? {
        guard let track = session(url)?.plan.tracks.first, track.kind == .video, track.stream.dolbyVisionProfile > 0 else { return nil }
        return DolbyVisionSource(profile: track.stream.dolbyVisionProfile, enhancement: track.stream.doviEnhancement,
                                 isDeclared: !track.stream.doviUndeclared)
    }

    /// Whether the file behind `url` has a TrueHD Atmos or DTS:X track (`ObjectAudio`). Read before `handOff`, as above.
    public static func hasLosslessObjects(_ url: URL) -> Bool {
        session(url)?.plan.tracks.contains(where: \.stream.hasLosslessObjects) == true
    }

    /// The source's Dolby Vision profile when the picture behind `url` is served without it or as another profile
    /// (profile 7 as 8.1).
    public static func droppedDolbyVision(_ url: URL) -> Int? {
        guard let track = session(url)?.plan.tracks.first, track.kind == .video, [.drop, .profile81].contains(track.dolbyVision),
              track.stream.dolbyVisionProfile > 0 else { return nil }
        return track.stream.dolbyVisionProfile
    }

    /// Set once AVPlayer refused an HDR stream although the device reported HDR playback (an Apple TV can):
    /// files opened after that convert HDR pictures to SDR, as for a display that shows no HDR.
    public static var refusesHDR: Bool {
        get { hdrLock.withLock { hdrRefused } }
        set { hdrLock.withLock { hdrRefused = newValue } }
    }

    /// Set once AVPlayer refused a Dolby Vision 5 stream although the device reported HDR playback (a TV with HDR10
    /// but no Dolby Vision, say): files opened after that convert Dolby Vision 5 to SDR. HDR10 still plays as HDR.
    public static var refusesDolbyVision: Bool {
        get { hdrLock.withLock { dolbyVisionRefused } }
        set { hdrLock.withLock { dolbyVisionRefused = newValue } }
    }

    /// Whether the picture behind `url` is Dolby Vision 5 converted to SDR (`tvm_compose`) and that failed: a picture
    /// couldn't be reshaped (decoded in software, say), or AVPlayer refused the result.
    public static func dolbyVisionConversionFailed(_ url: URL, refused: Bool) -> Bool {
        guard let session = session(url), let track = session.plan.tracks.first, track.kind == .video,
              track.toneMap, track.stream.doviProfile == 5 else { return false }
        return refused || session.dolbyVisionFailed
    }

    /// Whether the screen is mirrored or recorded (AirPlay mirroring, a screen recording, a Mac showing the
    /// iPhone). iOS then refuses every HDR variant of an HLS stream (-17223), though it plays them again once
    /// that stops, so files opened meanwhile convert HDR pictures to SDR. The app sets it before each file opens.
    public static var screenCaptured: Bool {
        get { hdrLock.withLock { captured } }
        set { hdrLock.withLock { captured = newValue } }
    }
    private static let hdrLock = NSLock()
    nonisolated(unsafe) private static var hdrRefused = false
    nonisolated(unsafe) private static var dolbyVisionRefused = false
    nonisolated(unsafe) private static var captured = false

    /// The address of the file behind `url` once the loopback server listens again, on a new port: iOS and tvOS
    /// take back a suspended app's listening sockets, and AVPlayer then finds `url` refusing (-1004). Nil when
    /// the file was closed meanwhile.
    public static func relisten(_ url: URL) async throws -> URL? {
        guard let id = identifier(url), RemuxStore.shared.contains(id) else { return nil }
        let name = url.lastPathComponent == FLVLiveSession.implicitHLGMaster ? FLVLiveSession.implicitHLGMaster : "master.m3u8"
        return try await RemuxServer.shared.base(replacing: url).appending(path: "\(id)/\(name)")
    }

    public static func masterWithoutHLG(for url: URL) -> URL? {
        guard url.lastPathComponent == "master.m3u8", let id = identifier(url),
              let stream = RemuxStore.shared.stream(id) else { return nil }
        let alternate = (stream as? FLVLiveSession)?.masterWithoutHLG ?? (stream as? HLSRemuxSession)?.masterWithoutHLG
        guard alternate != nil else { return nil }
        return url.deletingLastPathComponent().appending(path: FLVLiveSession.implicitHLGMaster)
    }

    /// Stops reading and writing the file behind `url`.
    public static func stop(_ url: URL) {
        guard let id = identifier(url) else { return }
        RemuxStore.shared.remove(id)?.close()
    }

    /// What the file's stream holds past the repackager's own reads and, past `end`, the segments already made (#10249).
    static func bufferedAhead(for url: URL, after end: Double?) -> Double {
        guard let session = session(url) else { return 0 }
        return session.source.bufferedAhead + (end.map(session.madeAhead(after:)) ?? 0)
    }
    public static func transfer(for url: URL) -> (received: Int64, host: String?)? {
        if let source = session(url)?.source.transfer { return source }
        return liveTransfer(for: url)
    }

    /// The original network connection behind a continuous stream cut into local HLS.
    public static func liveTransfer(for url: URL) -> (received: Int64, host: String?)? {
        identifier(url).flatMap { RemuxStore.shared.live($0)?.transfer }
    }

    /// The server did not provide a byte range that can be used to read a file.
    public struct NoByteRanges: LocalizedError {
        public var errorDescription: String? { "no byte ranges" }
    }

    /// A file behind an HTTP(S) link that answers byte ranges, read the way a player reads a link: through one
    /// response at a time (`StreamingRemuxSource`), never in parallel chunks. The link is what the source returned to
    /// be played, and the source chose how: a plugin's proxy downloads with the threads and pieces its config set for
    /// the drive, and some drives allow one connection. Read on 6 to 10 at once, a jar's proxy ran out of threads and
    /// answered 502 (#7455), and an Emby server serving 115 refused all but two with HTTP 500 (#7471).
    /// `renewal` gives a fresh link to the same file once this one is refused (an expired signed link): the episode
    /// resolved again (`LinkRenewal`). Without it a refused link ended playback for good (`read offset=… HTTP 403`).
    public static func httpSource(_ url: URL, headers: [String: String], renewal: (@Sendable () async -> CloudStreams.Source?)? = nil) async throws -> RemuxSource {
        try await httpSource(url, headers: headers, configuration: RangeConnection.configuration, renewal: renewal)
    }

    /// A plugin's server on this device asks its drive again for every request, 5 to 10 s each (#9489), so the first one
    /// asks for the whole file and is read on, instead of a second one after a look at the first bytes.
    static func asksWholeFile(_ url: URL) -> Bool { LoopbackPlaylist.isLoopback(url) }

    static func httpSource(_ url: URL, headers: [String: String], configuration: URLSessionConfiguration,
                           renewal: (@Sendable () async -> CloudStreams.Source?)? = nil) async throws -> RemuxSource {
        let counter = CloudCounter()
        let probe = try await RangeConnection.open(url, headers: headers, from: 0, through: asksWholeFile(url) ? nil : 1, configuration: configuration, counter: counter)
        return try await streaming(url, headers: headers, probe: probe, configuration: configuration, counter: counter, renewal: renewal)
    }

    /// `StreamingRemuxSource` for a link whose first response is `probe`. A link that sent only the bytes asked for
    /// is asked again for the rest of the file, as a player asks; one that sends the rest whatever is asked goes on.
    private static func streaming(_ url: URL, headers: [String: String], probe: RangeConnection, configuration: URLSessionConfiguration,
                                  counter: CloudCounter, renewal: (@Sendable () async -> CloudStreams.Source?)?) async throws -> RemuxSource {
        var first = probe
        if probe.last < probe.length - 1 {
            probe.close()
            first = try await RangeConnection.open(url, headers: headers, from: 0, configuration: configuration, counter: counter)
        }
        Diagnostics.shared.record(.info, "remux", "link read through one connection host=\(url.host() ?? "-") length=\(first.length) restOfFile=\(first === probe)")
        return StreamingRemuxSource(url: url, headers: headers, configuration: configuration, counter: counter, first: first, renewal: renewal)
    }

    /// Whether an address is a server inside this app that doesn't name the file it sends: a plugin's own
    /// loopback proxy (`http://127.0.0.1:19981/chunk?…`, #776). Only its first bytes say what it holds.
    public static func hidesName(_ url: URL) -> Bool {
        url.scheme == "http" && ["127.0.0.1", "localhost"].contains(url.host() ?? "") && url.pathExtension.isEmpty && !isRemuxed(url)
    }

    /// The file behind a link when its first bytes are a container the repackager opens and AVPlayer doesn't
    /// (`handles`, or what `accepting` takes); nil for anything else, and for a link that answers no byte ranges.
    public static func sniffedSource(_ url: URL, headers: [String: String], accepting: (Data) -> Bool = handles(_:),
                                     renewal: (@Sendable () async -> CloudStreams.Source?)? = nil) async -> RemuxSource? {
        await sniffedSource(url, headers: headers, configuration: RangeConnection.configuration, accepting: accepting, renewal: renewal)
    }

    static func sniffedSource(_ url: URL, headers: [String: String], configuration: URLSessionConfiguration,
                              accepting: (Data) -> Bool = handles(_:), renewal: (@Sendable () async -> CloudStreams.Source?)? = nil,
                              wholeFile: Bool? = nil) async -> RemuxSource? {
        let counter = CloudCounter()
        let through: Int64? = wholeFile ?? asksWholeFile(url) ? nil : 15
        guard let probe = try? await RangeConnection.open(url, headers: headers, from: 0, through: through, configuration: configuration, counter: counter) else { return nil }
        var head = Data()
        while head.count < 16, let data = try? await probe.read(at: Int64(head.count), count: 16 - head.count, readThrough: 0), !data.isEmpty { head.append(data) }
        guard accepting(head) else { probe.close(); return nil }
        return try? await streaming(url, headers: headers, probe: probe, configuration: configuration, counter: counter, renewal: renewal)
    }

    /// A file on this device.
    public static func fileSource(_ url: URL) throws -> RemuxSource { try FileRemuxSource(url) }

    private static func identifier(_ url: URL) -> String? {
        guard ["127.0.0.1", "localhost"].contains(url.host() ?? "") else { return nil }
        let parts = url.path().split(separator: "/")
        return parts.count == 3 ? String(parts[1]) : nil
    }
    static func session(_ url: URL) -> RemuxSession? { identifier(url).flatMap(RemuxStore.shared.session) }
}

struct CloudRemuxSource: RemuxSource {
    let stream: CloudByteStream
    let length: Int64
    init(stream: CloudByteStream) {
        self.stream = stream
        length = Int64(stream.sourceLength)
    }
    func read(at offset: Int64, count: Int) async throws -> Data { try await stream.read(at: Int(offset), count: count) }
    var transfer: (received: Int64, host: String?)? { (stream.counter.value, stream.host) }
    var bufferedAhead: Double { stream.bufferedAhead.withLock { $0 } }
    func learned(duration seconds: Double) async { await stream.setDuration(seconds) }
    func close() async { await stream.clear() }
}

/// A file the repackager reads while AVPlayer still plays it, from the same stream (`CloudStreams`): closing it leaves
/// that stream to the player until the repackaged file takes over (`adopt`). A look that finds nothing worth
/// repackaging then doesn't stop the stream under the playing video.
public final class SharedRemuxSource: RemuxSource, @unchecked Sendable {
    private let base: any RemuxSource
    private let lock = NSLock()
    private var adopted = false
    public init(_ base: any RemuxSource) { self.base = base }
    public var length: Int64 { base.length }
    public func read(at offset: Int64, count: Int) async throws -> Data { try await base.read(at: offset, count: count) }
    public var transfer: (received: Int64, host: String?)? { base.transfer }
    public var isOnDevice: Bool { base.isOnDevice }
    public var bufferedAhead: Double { base.bufferedAhead }
    public func learned(duration seconds: Double) async { await base.learned(duration: seconds) }
    /// The repackaged file plays now: closing it closes the stream.
    public func adopt() { lock.withLock { adopted = true } }
    public func close() async {
        guard lock.withLock({ adopted }) else { return }
        await base.close()
    }
}

/// A link that answers every range with the rest of the file, as a plugin's drive proxy does: it downloads
/// the file with its own threads, so parallel chunk requests would each start that download again. A response
/// is read through, and another opens only when FFmpeg jumps. Each costs the plugin another drive request
/// (seconds), so a short jump forward reads through instead, and the previous response stays open, paused:
/// FFmpeg reads an MKV's index at the end of the file and then comes back to where it was.
final class StreamingRemuxSource: RemuxSource, @unchecked Sendable {
    static let readThrough: Int64 = 8 << 20
    static let kept = 2
    /// FFmpeg reads an MKV's last bytes and then jumps back a little to its index: a response this near the end starts
    /// here, so both come from it instead of a second request (7 s each from a plugin's server, #9489).
    static let tail: Int64 = 1 << 20
    /// The first wait before a response that couldn't open is asked for again.
    nonisolated(unsafe) static var retryBase = 0.5
    let length: Int64
    private var url: URL
    private var headers: [String: String]
    private let configuration: URLSessionConfiguration
    private let counter: CloudCounter
    private let renewal: (@Sendable () async -> CloudStreams.Source?)?
    private let lock = NSLock()
    /// The open responses, the one read last at the end.
    private var connections: [RangeConnection]
    private var closed = false
    /// When the link was last renewed: at most once a minute.
    private var renewedAt: Date?

    init(url: URL, headers: [String: String], configuration: URLSessionConfiguration, counter: CloudCounter, first: RangeConnection,
         renewal: (@Sendable () async -> CloudStreams.Source?)? = nil) {
        self.url = url; self.headers = headers; self.configuration = configuration; self.counter = counter; self.renewal = renewal
        length = first.length; connections = [first]
    }

    func read(at offset: Int64, count: Int) async throws -> Data {
        guard offset < length else { return Data() }
        var opened = 0
        while true {
            for connection in lock.withLock({ connections.reversed() }) {
                guard let data = try await connection.read(at: offset, count: count, readThrough: Self.readThrough) else { continue }
                lock.withLock {
                    if let index = connections.firstIndex(where: { $0 === connection }), index != connections.count - 1 {
                        connections.append(connections.remove(at: index))
                    }
                }
                return data
            }
            // A response that ends, or answers nothing, twice in a row at the same place won't do better a third time.
            guard opened < 2 else { throw TVError.unsupported("The link stopped sending the file.") }
            opened += 1
            try Task.checkCancellation()
            lock.withLock { connections.count >= Self.kept ? connections.removeFirst() : nil }?.close()
            Diagnostics.shared.record(.debug, "remux", "link reopened at=\(offset)")
            let next = try await reopen(at: opened == 1 ? min(offset, max(0, length - Self.tail)) : offset)
            let stale: Bool = lock.withLock {
                if closed { return true }
                connections.append(next)
                return false
            }
            if stale { next.close(); throw CancellationError() }
        }
    }

    /// A response from `offset`. A connection that drops or times out, and a server's passing error, are tried again a
    /// little later; a plugin's loopback proxy that stopped listening is asked where it listens now; a refused link is
    /// renewed. Anything else, or the same failure a few times over, fails the read.
    private func reopen(at offset: Int64) async throws -> RangeConnection {
        var backoff = Backoff(base: Self.retryBase, ceiling: 4, attempts: 3), gatewayFailures = 0
        while true {
            let (address, fields) = lock.withLock { (url, headers) }
            do { return try await RangeConnection.open(address, headers: fields, from: offset, configuration: configuration, counter: counter) }
            catch {
                if TransientRetry.isCancellation(error) || Task.isCancelled { throw error }
                let refused = TransientRetry.urlCode(error) == .cannotConnectToHost && LoopbackPlaylist.isLoopback(address)
                if refused, EmbeddedJarHost.isPluginProxy(address),
                   let moved = try? await EmbeddedJarHost.shared.recoverProxy(address), moved != address {
                    Diagnostics.shared.record(.warning, "remux", "plugin proxy listens again port=\(moved.port ?? 0)")
                    lock.withLock { url = moved }
                    continue
                }
                if refused, case let moved = await CatPawOpen.recoverProxy(address), moved != address {
                    lock.withLock { url = moved }
                    continue
                }
                // Suspension can take the port of a source or its precached copy. Resolve the episode again
                // just as for an expired link, so the next range starts where the buffered bytes ended (#8375).
                // A plugin's own server answers 502 for good once the drive refuses the link it holds, as after a VPN was
                // turned off: the drive gave that link to the other address (#8872). The plugin resolves it again, often
                // under the same local address.
                if LoopbackPlaylist.isLoopback(address), let status = TransientRetry.status(error), (500...504).contains(status) { gatewayFailures += 1 }
                let spent = gatewayFailures > 1
                if refused || spent || TransientRetry.isExpired(error), let renewal,
                   lock.withLock({ renewedAt.map { Date().timeIntervalSince($0) > 60 } ?? true }) {
                    lock.withLock { renewedAt = Date() }
                    if let fresh = await renewal(), Int64(fresh.length) == length, fresh.url != address || spent {
                        gatewayFailures = 0
                        Diagnostics.shared.record(.info, "remux", "link renewed host=\(fresh.url.host() ?? "-")")
                        lock.withLock { url = fresh.url; headers = fresh.headers }
                        continue
                    }
                    Diagnostics.shared.record(.warning, "remux", "link refused and not renewed host=\(address.host() ?? "-")")
                }
                guard TransientRetry.isTransient(error), let wait = backoff.next() else { throw error }
                Diagnostics.shared.record(.debug, "remux", "link reopen at=\(offset) \(Diagnostics.describe(error)); again in \(wait) s")
                try await Task.sleep(for: .seconds(wait))
            }
        }
    }

    var transfer: (received: Int64, host: String?)? { (counter.value, lock.withLock { url.host() }) }

    func close() async {
        lock.withLock {
            closed = true
            defer { connections = [] }
            return connections
        }.forEach { $0.close() }
    }
}

/// One HTTP response read as it arrives, for `StreamingRemuxSource`. It pauses while far ahead of its reader,
/// so a paused player doesn't pull the rest of a large file into memory, and keeps a little behind it for
/// FFmpeg's short jumps back.
final class RangeConnection: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let configuration: URLSessionConfiguration = {
        let configuration = URLSessionConfiguration.ephemeral
        // A plugin's proxy first asks its drive for a download address: seconds before the first byte.
        configuration.timeoutIntervalForRequest = 60
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return configuration
    }()
    /// About two seconds of a drive's speed ahead, and what FFmpeg may jump back over: at most 16 MB each.
    static let ahead = 8 << 20
    static let behind: Int64 = 4 << 20
    /// How far a response that was paused may still run ahead before it is let go (`cut`).
    static let cutAhead = 32 << 20

    let first: Int64
    /// The response's last byte and the file's length, from its Content-Range.
    private(set) var last: Int64 = 0
    private(set) var length: Int64 = 0
    private let counter: CloudCounter
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var opening: CheckedContinuation<Void, Error>?
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// The file offset of `buffer`'s first byte, and the furthest offset handed out.
    private var base: Int64
    private var position: Int64
    private var buffer = Data()
    private var finished = false
    private var paused = false

    private init(first: Int64, counter: CloudCounter) {
        self.first = first; self.counter = counter
        base = first; position = first
    }

    /// The response to `Range: bytes=<from>-<through>`, once its headers say which bytes follow.
    static func open(_ url: URL, headers: [String: String], from first: Int64, through last: Int64? = nil,
                     configuration: URLSessionConfiguration, counter: CloudCounter) async throws -> RangeConnection {
        let connection = RangeConnection(first: first, counter: counter)
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("bytes=\(first)-\(last.map(String.init) ?? "")", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let session = URLSession(configuration: configuration, delegate: connection, delegateQueue: nil)
                let task = session.dataTask(with: request)
                let cancelled = connection.lock.withLock {
                    if connection.finished { return true }
                    connection.opening = continuation; connection.session = session; connection.task = task
                    return false
                }
                if cancelled { session.invalidateAndCancel(); continuation.resume(throwing: CancellationError()) }
                else { task.resume() }
            }
        } onCancel: { connection.close() }
        return connection
    }

    /// Up to `count` bytes at `offset`, waiting for them while they are on their way (within `readThrough`
    /// of what arrived). Nil when this response can't supply them: the caller opens another.
    func read(at offset: Int64, count: Int, readThrough: Int64) async throws -> Data? {
        enum Step { case data(Data), elsewhere, wait }
        while true {
            try Task.checkCancellation()
            var resume: URLSessionDataTask?
            let step: Step = lock.withLock {
                let end = base + Int64(buffer.count)
                guard offset >= base, offset <= last, offset <= max(end, position) + readThrough else { return .elsewhere }
                if offset < end {
                    let start = buffer.startIndex + Int(offset - base)
                    let data = Data(buffer[start..<min(buffer.endIndex, start + count)])
                    position = max(position, offset + Int64(data.count))
                    // Drop what lies well behind the reader, keeping `behind` for jumps back. A read that skipped ahead
                    // and was let go before its bytes came leaves `position` past what arrived: count from the end then.
                    let keep = min(position, end) - Self.behind
                    if keep - base > Self.behind {
                        buffer.removeSubrange(buffer.startIndex..<buffer.startIndex + Int(keep - base))
                        base = keep
                    }
                    if paused, base + Int64(buffer.count) - position < Int64(Self.ahead / 2) { paused = false; resume = task }
                    return .data(data)
                }
                if finished { return .elsewhere }
                // The reader skips ahead to `offset`: what arrives before it no longer counts as read-ahead.
                position = max(position, offset)
                if paused { paused = false; resume = task }
                return .wait
            }
            resume?.resume()
            switch step {
            case .data(let data): return data
            case .elsewhere: return nil
            case .wait: await arrival(beyond: offset)
            }
        }
    }

    /// Returns once bytes past `offset` arrived, the response ended, or the read was cancelled.
    private func arrival(beyond offset: Int64) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let ready = lock.withLock {
                    if finished || base + Int64(buffer.count) > offset || Task.isCancelled { return true }
                    waiters[id] = continuation
                    return false
                }
                if ready { continuation.resume() }
            }
        } onCancel: {
            lock.withLock { waiters.removeValue(forKey: id) }?.resume()
        }
    }

    func close() {
        let session = lock.withLock {
            finished = true
            return self.session
        }
        session?.invalidateAndCancel()
        end(CancellationError())
    }

    private func end(_ error: Error?) {
        let (opening, waiters): (CheckedContinuation<Void, Error>?, [CheckedContinuation<Void, Never>]) = lock.withLock {
            finished = true
            defer { self.opening = nil; self.waiters = [:] }
            return (self.opening, Array(self.waiters.values))
        }
        opening?.resume(throwing: error ?? TVError.unsupported("no response"))
        waiters.forEach { $0.resume() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let range = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range")
        guard status == 206, let match = range?.firstMatch(of: /^bytes (\d+)-(\d+)\/(\d+)$/), Int64(match.1) == first,
              let end = Int64(match.2), let total = Int64(match.3), end < total else {
            completionHandler(.cancel)
            self.end(status >= 400 ? TVError.http(status) : Remux.NoByteRanges())
            return
        }
        let opening = lock.withLock {
            last = end; length = total
            defer { self.opening = nil }
            return self.opening
        }
        completionHandler(.allow)
        opening?.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        counter.add(data.count)
        var cut = false, at: Int64 = 0
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard !finished else { return [] }
            buffer.append(data)
            let ahead = base + Int64(buffer.count) - position
            if !paused, ahead > Int64(Self.ahead) { paused = true; dataTask.suspend() }
            // Paused and still arriving: the suspension didn't hold. A task resumed once may let `suspend()` pass and
            // send on at the line's speed (seen on macOS 27 from a server on this Mac: the whole 4 GB file in seconds),
            // and an Apple TV repackaging a drive's 4.7 GB episode for an AirPlay speaker was quit for memory within
            // minutes (#7715). The response is let go here, its bytes kept; reading past them opens another at that
            // place (`StreamingRemuxSource`), so it costs one request per `cutAhead` read, and memory stays bounded.
            else if paused, ahead > Int64(Self.cutAhead) { cut = true; finished = true; at = base + Int64(buffer.count) }
            defer { self.waiters = [:] }
            return Array(self.waiters.values)
        }
        if cut {
            Diagnostics.shared.record(.debug, "remux", "link ran on while paused; let go at=\(at)")
            dataTask.cancel()
        }
        waiters.forEach { $0.resume() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        end(error)
        session.finishTasksAndInvalidate()
    }
}

final class FileRemuxSource: RemuxSource, @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    let length: Int64
    init(_ url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        length = Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }
    func read(at offset: Int64, count: Int) async throws -> Data {
        try lock.withLock {
            try handle.seek(toOffset: UInt64(offset))
            return try handle.read(upToCount: count) ?? Data()
        }
    }
    var transfer: (received: Int64, host: String?)? { nil }
    var isOnDevice: Bool { true }
    func close() async { lock.withLock { try? handle.close() } }
}

/// A file or HLS stream the loopback server serves.
protocol RemuxStored: AnyObject, Sendable {
    var id: String { get }
    func close()
}

extension RemuxSession: RemuxStored {}

/// A stream served as HLS whose segments are made on the way (`HLSRemuxSession`, `FLVLiveSession`): a master
/// playlist, a media playlist per track (0 video, 1 audio), and `<track>-<segment>.mp4` initialization segments for
/// the discontinuity beginning at that segment and `<track>-<segment>.m4s` segments.
protocol SegmentedStream: RemuxStored {
    var master: String { get }
    /// The picture is HDR, copied as it is.
    var copiesHDR: Bool { get }
    func playlist(_ track: Int) async -> String?
    func initialization(track: Int, index: Int) async throws -> Data
    func segment(track: Int, index: Int) async throws -> Data
}

/// The open files and streams; the oldest is closed when a fourth opens (an episode queued behind another holds two).
final class RemuxStore: @unchecked Sendable {
    static let shared = RemuxStore()
    private let lock = NSLock()
    private var sessions: [String: any RemuxStored] = [:]
    private var order: [String] = []

    func add(_ session: any RemuxStored) {
        let retired: [any RemuxStored] = lock.withLock {
            sessions[session.id] = session; order.append(session.id)
            var old: [any RemuxStored] = []
            while order.count > 3 { if let value = sessions.removeValue(forKey: order.removeFirst()) { old.append(value) } }
            return old
        }
        retired.forEach { $0.close() }
    }
    func session(_ id: String) -> RemuxSession? { lock.withLock { sessions[id] as? RemuxSession } }
    func segmented(_ id: String) -> HLSRemuxSession? { lock.withLock { sessions[id] as? HLSRemuxSession } }
    func live(_ id: String) -> FLVLiveSession? { lock.withLock { sessions[id] as? FLVLiveSession } }
    func stream(_ id: String) -> (any SegmentedStream)? { lock.withLock { sessions[id] as? any SegmentedStream } }
    func contains(_ id: String) -> Bool { lock.withLock { sessions[id] != nil } }
    func remove(_ id: String) -> (any RemuxStored)? {
        lock.withLock {
            order.removeAll { $0 == id }
            return sessions.removeValue(forKey: id)
        }
    }
}

/// Serves the repackaged files to AVPlayer over loopback, behind a per-launch token. A segment is sent while
/// it is being written (chunked), so playback starts once its first second is ready.
actor RemuxServer {
    static let shared = RemuxServer()
    private let token = UUID().uuidString.lowercased()
    private let queue = DispatchQueue(label: "tvbox.remux.server")
    private var listener: NWListener?
    private var address: URL?
    private var starting: Task<URL, Error>?
    /// Whether nothing listens at an address any more.
    private let refuses: @Sendable (URL) async -> Bool

    init(refuses: @escaping @Sendable (URL) async -> Bool = { await PlaybackFailure.loopbackPortRefuses($0) }) { self.refuses = refuses }

    func base() async throws -> URL {
        // iOS takes back a suspended app's listening sockets, and the listener may still say it is ready while its port
        // refuses: a stream opened after a pause in the background got the dead address (#9470).
        if let address, let current = listener, current.state == .ready {
            guard await refuses(address) else { return address }
            // Another caller may have replaced it meanwhile.
            guard listener === current else { return try await base() }
        }
        if let starting { return try await starting.value }
        listener?.cancel(); listener = nil; address = nil
        let task = Task { try await self.listen() }
        starting = task
        defer { starting = nil }
        let value = try await task.value
        address = value
        return value
    }

    /// A new listener in place of the one `stale` was served on, which refused AVPlayer though it may still say
    /// it is ready; addresses that fail together share one new listener.
    func base(replacing stale: URL) async throws -> URL {
        if starting == nil, address == nil || address?.port == stale.port {
            listener?.cancel(); listener = nil; address = nil
        }
        return try await base()
    }

    private func listen() async throws -> URL {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let server = try NWListener(using: parameters)
        listener = server
        let token = token
        server.newConnectionHandler = { connection in
            connection.start(queue: .global(qos: .userInitiated))
            Self.receive(connection, buffer: Data(), token: token)
        }
        let ready = OneShot<URL>()
        return try await withCheckedThrowingContinuation { continuation in
            ready.set(continuation)
            server.stateUpdateHandler = { [token] state in
                switch state {
                case .ready:
                    guard let port = server.port else { return }
                    ready.resume(.success(URL(string: "http://127.0.0.1:\(port.rawValue)/\(token)/")!))
                case .failed(let error): ready.resume(.failure(error))
                case .cancelled: ready.resume(.failure(CancellationError()))
                default: break
                }
            }
            server.start(queue: queue)
        }
    }

    private nonisolated static func receive(_ connection: NWConnection, buffer: Data, token: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, complete, error in
            var bytes = buffer
            if let data { bytes.append(data) }
            if bytes.range(of: Data("\r\n\r\n".utf8)) != nil { serve(connection, request: bytes, token: token) }
            else if error != nil || complete || bytes.count > 16384 { connection.cancel() }
            else { receive(connection, buffer: bytes, token: token) }
        }
    }

    private nonisolated static func serve(_ connection: NWConnection, request: Data, token: String) {
        let lines = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
        let fields = (lines.first ?? "").split(separator: " ")
        guard fields.count >= 2, fields[0] == "GET" || fields[0] == "HEAD" else { return send(connection, status: 405) }
        let head = fields[0] == "HEAD"
        let parts = String(fields[1]).components(separatedBy: "?")[0].split(separator: "/").map(String.init)
        guard parts.count == 3, parts[0] == token else { return send(connection, status: 404) }
        if let stream = RemuxStore.shared.stream(parts[1]) { return serve(connection, file: parts[2], head: head, of: stream) }
        guard let session = RemuxStore.shared.session(parts[1]) else { return send(connection, status: 404) }
        let file = parts[2], name = (file as NSString).deletingPathExtension
        switch (file as NSString).pathExtension {
        case "m3u8":
            let text = name == "master" ? session.master
                : name == RemuxPlan.iFramesBase ? session.iFrames
                : Int(name).flatMap { session.playlists[$0] }
            guard let text else { return send(connection, status: 404) }
            send(connection, status: 200, body: head ? Data() : Data(text.utf8), length: text.utf8.count, mime: "application/vnd.apple.mpegurl")
        case "mp4":
            guard let data = Int(name).flatMap({ session.initializations[$0] }) else { return send(connection, status: 404) }
            send(connection, status: 200, body: head ? Data() : data, length: data.count, mime: "video/mp4")
        case "m4s", "vtt":
            let numbers = name.split(separator: "-").compactMap { Int($0) }
            guard numbers.count == 2 else { return send(connection, status: 404) }
            if head { return send(connection, status: 200, mime: file.hasSuffix("vtt") ? "text/vtt" : "video/mp4") }
            guard let segment = session.segment(track: numbers[0], index: numbers[1]) else { return send(connection, status: 404) }
            stream(segment, of: session, to: connection, mime: file.hasSuffix("vtt") ? "text/vtt" : "video/mp4")
        default:
            send(connection, status: 404)
        }
    }

    /// An HLS stream's playlists, and its segments once repackaged (`SegmentedStream`): `<track>-<segment>.mp4` is the
    /// initialization segment of the discontinuity beginning there, `<track>-<segment>.m4s` the segment.
    private nonisolated static func serve(_ connection: NWConnection, file: String, head: Bool, of stream: any SegmentedStream) {
        let name = (file as NSString).deletingPathExtension
        switch (file as NSString).pathExtension {
        case "m3u8":
            // A live stream's playlist is read again before it is answered.
            Task {
                var text: String?
                if name == "master" { text = stream.master }
                else if file == FLVLiveSession.implicitHLGMaster {
                    text = (stream as? FLVLiveSession)?.masterWithoutHLG ?? (stream as? HLSRemuxSession)?.masterWithoutHLG
                }
                else if let track = Int(name) { text = await stream.playlist(track) }
                guard let text else { return send(connection, status: 404) }
                send(connection, status: 200, body: head ? Data() : Data(text.utf8), length: text.utf8.count, mime: "application/vnd.apple.mpegurl")
            }
        case "mp4", "m4s":
            let numbers = name.split(separator: "-").compactMap { Int($0) }
            guard numbers.count == 2 else { return send(connection, status: 404) }
            if head { return send(connection, status: 200, mime: "video/mp4") }
            let initialization = file.hasSuffix(".mp4")
            Task {
                do {
                    let data = initialization ? try await stream.initialization(track: numbers[0], index: numbers[1])
                        : try await stream.segment(track: numbers[0], index: numbers[1])
                    send(connection, status: 200, body: data, mime: "video/mp4")
                } catch {
                    send(connection, status: 500)
                }
            }
        default:
            send(connection, status: 404)
        }
    }

    private nonisolated static func stream(_ segment: RemuxSegment, of session: RemuxSession, to connection: NWConnection, mime: String) {
        let closed = ClosedFlag()
        // AVPlayer cancels a request by closing its connection: one more receive learns of it.
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { _, _, complete, error in
            if complete || error != nil { closed.set(); segment.poke() }
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled: closed.set(); segment.poke()
            default: break
            }
        }
        Task {
            defer { session.leave(segment); connection.cancel() }
            var offset = 0, started = false
            do {
                while let bytes = try await segment.next(after: offset, cancelled: { closed.value }) {
                    if !started {
                        started = true
                        let header = "HTTP/1.1 200 OK\r\nContent-Type: \(mime)\r\nTransfer-Encoding: chunked\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                        try await write(Data(header.utf8), to: connection)
                    }
                    offset += bytes.count
                    // The chunk's size line, its bytes and its end go out as three sends, in order: joining them copied each
                    // read (up to `RemuxSegment.readSize`) into a new buffer, and on a phone short of memory that
                    // allocation trapped (d8ea366ee165, a015dc6bae28, 85ccf66417f4). The last send paces the loop.
                    connection.send(content: Data("\(String(bytes.count, radix: 16))\r\n".utf8), completion: .idempotent)
                    connection.send(content: bytes, completion: .idempotent)
                    try await write(Data("\r\n".utf8), to: connection)
                }
                if !started {
                    // An empty segment (a subtitle one without cues has its header at least).
                    try await write(Data("HTTP/1.1 200 OK\r\nContent-Type: \(mime)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), to: connection)
                } else {
                    try await write(Data("0\r\n\r\n".utf8), to: connection)
                }
            } catch {
                if !started, !closed.value {
                    try? await write(Data("HTTP/1.1 500 Internal Server Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), to: connection)
                }
            }
        }
    }

    private nonisolated static func write(_ data: Data, to connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    private nonisolated static func send(_ connection: NWConnection, status: Int, body: Data = Data(), length: Int? = nil, mime: String = "text/plain") {
        let reason = [200: "OK", 404: "Not Found", 405: "Method Not Allowed"][status] ?? "Error"
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(mime)\r\nContent-Length: \(length ?? body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}

private final class ClosedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    var value: Bool { lock.withLock { closed } }
    func set() { lock.withLock { closed = true } }
}
