import Foundation
import TVMedia

/// A stretch of a video's sound as the speech model hears it: 16 kHz mono samples, from `start` seconds of the
/// player's clock.
public struct SpeechAudioChunk: Sendable {
    public var start: Double
    public var samples: [Float]
    public init(start: Double, samples: [Float]) { self.start = start; self.samples = samples }
    public var end: Double { start + Double(samples.count) / Double(SpeechAudio.rate) }
}

/// A video's sound, read ahead of the player for Generate Subtitles. It is read on a thread of its own
/// (`SpeechSubtitleGenerator`): the calls block while the bytes come over the network.
public protocol SpeechAudioSource: AnyObject {
    /// The video's length in seconds, when the source knows it.
    var duration: Double? { get }
    /// The next samples read from `seconds` on.
    func seek(to seconds: Double) throws
    /// About `seconds` of sound from where the last read or seek left off; nil once the sound ended.
    func read(seconds: Double) throws -> SpeechAudioChunk?
    func close()
}

/// Where the sound of what the player plays comes from. The app decodes it itself, with the FFmpeg it repackages files
/// with (`tvm_speech_*`), from its own reads of the file: whichever engine plays (AVPlayer, mpv, AetherEngine), it
/// never has to hand its sound over, and the sound can be read minutes ahead of the picture.
public enum SpeechAudio {
    public static let rate = Int(TVM_SPEECH_RATE)

    /// The sound of `url`: a file on this device, a file behind an address or on a cloud drive (range requests), or an HLS
    /// playlist (its segments fetched one by one). Blocks; `cancelled` stops the wait. `matching` is the player's length:
    /// given, a playlist's ads are left out as the player leaves them out (see `SpeechHLSAudio`).
    public static func open(_ url: URL, headers: [String: String], matching: Double? = nil, cancelled: @escaping @Sendable () -> Bool) throws -> SpeechAudioSource {
        if url.isFileURL { return try SpeechFileAudio(path: url.path, cancelled: cancelled) }
        var address = url, fields = headers
        if url.scheme == CloudStreams.scheme {
            guard let source = try SpeechWait.run(cancelled: cancelled, { await CloudStreams.source(for: url) }) else {
                throw TVError.unsupported("cloud stream gone")
            }
            address = source.url; fields = source.headers
        } else if CloudFiles.isFile(url) {
            // A Cloud Files or local file: its drive's own link. Without this only what the player opened was left to
            // read, which is this app's own address once the file is repackaged (#8873).
            let source = try SpeechWait.run(cancelled: cancelled) { try await CloudFiles.source(url) }
            if source.url.isFileURL { return try SpeechFileAudio(path: source.url.path, cancelled: cancelled) }
            address = source.url; fields = source.headers
        }
        guard ["http", "https"].contains(address.scheme?.lowercased() ?? "") else { throw TVError.unsupported("speech audio from \(address.scheme ?? "-")") }
        let (target, head) = (address, fields)
        if try SpeechWait.run(cancelled: cancelled, { await isPlaylist(target, headers: head) }) {
            return try SpeechHLSAudio(url: target, headers: head, matching: matching, cancelled: cancelled)
        }
        let source = try SpeechWait.run(cancelled: cancelled) { try await Remux.httpSource(target, headers: head) }
        return try SpeechFileAudio(source: source, cancelled: cancelled)
    }

    /// Whether the address answers with an HLS playlist: its first bytes say, whatever its name.
    static func isPlaylist(_ url: URL, headers: [String: String]) async -> Bool {
        if url.pathExtension.lowercased() == "m3u8" { return true }
        var request = URLRequest(url: url, timeoutInterval: 20)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        guard let (bytes, _) = try? await URLSession.shared.httpBytes(for: request) else { return false }
        var data = Data()
        do { for try await byte in bytes { data.append(byte); if data.count >= 1024 { break } } } catch {}
        return Transfer.isPlaylist(data)
    }
}

/// Runs async work from a thread that may block, as FFmpeg's reads do: checks `cancelled` while it waits.
enum SpeechWait {
    private final class Box<T>: @unchecked Sendable { var result: Result<T, Error>? }

    static func run<T>(cancelled: @escaping @Sendable () -> Bool, _ work: @escaping @Sendable () async throws -> T) throws -> T {
        let box = Box<T>(), done = DispatchSemaphore(value: 0)
        let task = Task {
            do { box.result = .success(try await work()) } catch { box.result = .failure(error) }
            done.signal()
        }
        while done.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
            if cancelled() { task.cancel(); throw CancellationError() }
        }
        return try box.result!.get()
    }
}

/// A whole file, read where the model needs it (range requests for a remote one), decoded by FFmpeg.
final class SpeechFileAudio: SpeechAudioSource {
    /// FFmpeg's reads, by the context pointer it passes back.
    fileprivate final class Reader {
        let source: RemuxSource
        let cancelled: @Sendable () -> Bool
        init(source: RemuxSource, cancelled: @escaping @Sendable () -> Bool) { self.source = source; self.cancelled = cancelled }
        func read(at offset: Int64, into buffer: UnsafeMutablePointer<UInt8>, size: Int) -> Int32 {
            if offset >= source.length { return 0 }
            let source = source
            guard let data = try? SpeechWait.run(cancelled: cancelled, { try await source.read(at: offset, count: size) }), !data.isEmpty else { return -1 }
            let count = min(size, data.count)
            data.copyBytes(to: buffer, count: count)
            return Int32(count)
        }
    }

    private var input: OpaquePointer?
    private var audio: OpaquePointer?
    private var reader: Reader?
    /// The file's clock at the player's 0: the picture's first time (what the repackager and mpv start from).
    private let offset: Int64
    let duration: Double?
    private var buffer: [Float] = []

    init(path: String, cancelled: @escaping @Sendable () -> Bool) throws {
        var error = [CChar](repeating: 0, count: 256)
        guard let input = tvm_open_file(path, &error, Int32(error.count)) else { throw TVError.unsupported(Self.message(error)) }
        self.input = input
        (offset, duration) = Self.clock(input)
        try openAudio()
    }

    init(source: RemuxSource, cancelled: @escaping @Sendable () -> Bool) throws {
        let reader = Reader(source: source, cancelled: cancelled)
        self.reader = reader
        var error = [CChar](repeating: 0, count: 256)
        let context = Unmanaged.passUnretained(reader).toOpaque()
        guard let input = tvm_open(context, speechRead, speechInterrupted, source.length, &error, Int32(error.count)) else {
            Task { await source.close() }
            throw TVError.unsupported(Self.message(error))
        }
        self.input = input
        (offset, duration) = Self.clock(input)
        try openAudio()
    }

    deinit { close() }

    private func openAudio() throws {
        let stream = tvm_speech_stream(input, -1)
        guard stream >= 0 else { close(); throw TVError.unsupported(L10n.text("This video has no sound to listen to.")) }
        var error = [CChar](repeating: 0, count: 256)
        guard let audio = tvm_speech_open(input, stream, &error, Int32(error.count)) else { close(); throw TVError.unsupported(Self.message(error)) }
        self.audio = audio
    }

    private static func clock(_ input: OpaquePointer) -> (Int64, Double?) {
        var start = tvm_start_time(input)
        for index in 0..<tvm_stream_count(input) {
            var stream = TVMStream()
            if tvm_stream(input, index, &stream) == 0, stream.kind == Int32(TVMKindVideo), stream.startTime >= 0 { start = stream.startTime; break }
        }
        let length = tvm_duration(input)
        return (start, length > 0 ? Double(length) / 1_000_000 : nil)
    }

    func seek(to seconds: Double) throws {
        guard let audio else { return }
        let status = tvm_speech_seek(audio, Int64(max(0, seconds) * 1_000_000) + offset)
        if status < 0 { throw TVError.unsupported("seek \(status)") }
    }

    func read(seconds: Double) throws -> SpeechAudioChunk? {
        guard let audio else { return nil }
        let wanted = max(1, Int(seconds * Double(SpeechAudio.rate)))
        if buffer.count < wanted { buffer = [Float](repeating: 0, count: wanted) }
        var start: Int64 = 0
        let count = buffer.withUnsafeMutableBufferPointer { tvm_speech_read(audio, $0.baseAddress, Int32(wanted), &start) }
        if count == 0 { return nil }
        guard count > 0 else { throw TVError.unsupported("audio \(count)") }
        return SpeechAudioChunk(start: Double(start - offset) / 1_000_000, samples: Array(buffer.prefix(Int(count))))
    }

    func close() {
        if let audio { tvm_speech_close(audio) }
        if let input { tvm_close(input) }
        audio = nil; input = nil
        if let source = reader?.source { Task { await source.close() } }
        reader = nil
    }

    static func message(_ error: [CChar]) -> String {
        let text = String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return text.isEmpty ? "FFmpeg" : text
    }
}

private let speechRead: TVMReadFunction = { context, offset, buffer, size in
    guard let context, let buffer else { return -1 }
    return Unmanaged<SpeechFileAudio.Reader>.fromOpaque(context).takeUnretainedValue().read(at: offset, into: buffer, size: Int(size))
}
private let speechInterrupted: TVMInterruptFunction = { context in
    guard let context else { return 0 }
    return Unmanaged<SpeechFileAudio.Reader>.fromOpaque(context).takeUnretainedValue().cancelled() ? 1 : 0
}

/// An HLS stream's sound: its segments fetched one at a time, each decoded whole. A master playlist's sound rendition is
/// read when it has one (much smaller than a picture's), else its smallest variant. Only on-demand playlists: a live
/// stream has nothing ahead to listen to.
final class SpeechHLSAudio: SpeechAudioSource {
    struct Part { var segment: HLSRemux.Segment; var start: Double }
    private let parts: [Part]
    private let headers: [String: String]
    private let cancelled: @Sendable () -> Bool
    let duration: Double?
    private var index = 0
    private var pending: [Float] = []
    private var pendingStart = 0.0
    private var notBefore: Double?
    private var keys: [URL: Data] = [:]

    /// `matching`: the player's length. The ads spliced into the playlist (`AdSkip`) are then never heard, and count for
    /// time only when the player plays them too, which its length tells.
    init(url: URL, headers: [String: String], matching: Double? = nil, cancelled: @escaping @Sendable () -> Bool) throws {
        self.headers = headers; self.cancelled = cancelled
        var (text, base) = try SpeechWait.run(cancelled: cancelled) { try await Self.fetchText(url, headers: headers) }
        if text.contains("#EXT-X-STREAM-INF") {
            guard let next = Self.soundPlaylist(text, base: base) else { throw TVError.unsupported("no variant") }
            (text, base) = try SpeechWait.run(cancelled: cancelled) { try await Self.fetchText(next, headers: headers) }
        }
        guard text.contains("#EXT-X-ENDLIST") else { throw TVError.unsupported(L10n.text("Subtitles can't be generated for a live stream.")) }
        guard let segments = HLSRemux.segments(text, base: base, fragmented: true) else { throw TVError.unsupported("playlist") }
        var at = 0.0, parts: [Part] = []
        // The segments left in place keep their sequence numbers, which a key without an IV needs.
        let cleaned = matching == nil ? nil : AdSkip.clean(text, origin: base)
        let film = cleaned.flatMap { HLSRemux.segments($0.text, base: base, fragmented: true) }.map { Set($0.map(\.url)) }
        let whole = segments.reduce(0) { $0 + $1.duration }
        let cut = matching.map { abs(whole - (cleaned?.seconds ?? 0) - $0) < abs(whole - $0) } ?? false
        for segment in segments {
            if let film, !film.contains(segment.url) {
                if !cut { at += segment.duration }
                continue
            }
            parts.append(Part(segment: segment, start: at)); at += segment.duration
        }
        self.parts = parts
        duration = at > 0 ? at : nil
    }

    /// The playlist to read the sound from: the default sound rendition, or the variant with the lowest bandwidth.
    static func soundPlaylist(_ text: String, base: URL) -> URL? {
        var renditions: [(fields: [String: String], url: URL)] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("#EXT-X-MEDIA:") else { continue }
            let fields = HLS.attributes(String(line.dropFirst("#EXT-X-MEDIA:".count)))
            guard fields["TYPE"] == "AUDIO", let uri = fields["URI"], let url = URL(string: uri, relativeTo: base)?.absoluteURL else { continue }
            renditions.append((fields, url))
        }
        if let chosen = renditions.first(where: { $0.fields["DEFAULT"] == "YES" }) ?? renditions.first { return chosen.url }
        return HLS.variants(text, base: base).min { $0.bandwidth < $1.bandwidth }?.url
    }

    func seek(to seconds: Double) throws {
        index = parts.lastIndex { $0.start <= seconds } ?? 0
        pending = []
        notBefore = seconds
    }

    func read(seconds: Double) throws -> SpeechAudioChunk? {
        let wanted = max(1, Int(seconds * Double(SpeechAudio.rate)))
        while pending.count < wanted, index < parts.count {
            if cancelled() { throw CancellationError() }
            let part = parts[index]
            index += 1
            var samples = try decode(part.segment)
            var start = part.start
            if pending.isEmpty {
                pendingStart = start
            } else {
                // Each segment at its playlist time: a gap becomes silence, an overlap is dropped.
                let expected = pendingStart + Double(pending.count) / Double(SpeechAudio.rate)
                let shift = Int(((start - expected) * Double(SpeechAudio.rate)).rounded())
                if shift > 0 { pending += [Float](repeating: 0, count: shift) } else if shift < 0 { samples = Array(samples.dropFirst(-shift)) }
                start = expected
            }
            pending += samples
            if let notBefore {
                let drop = min(pending.count, max(0, Int(((notBefore - pendingStart) * Double(SpeechAudio.rate)).rounded())))
                pending.removeFirst(drop)
                pendingStart += Double(drop) / Double(SpeechAudio.rate)
                if !pending.isEmpty { self.notBefore = nil }
            }
        }
        guard !pending.isEmpty else { return nil }
        let count = min(wanted, pending.count)
        let chunk = SpeechAudioChunk(start: pendingStart, samples: Array(pending.prefix(count)))
        pending.removeFirst(count)
        pendingStart += Double(count) / Double(SpeechAudio.rate)
        return chunk
    }

    func close() { pending = []; keys = [:] }

    /// One segment's sound, all of it.
    private func decode(_ segment: HLSRemux.Segment) throws -> [Float] {
        let headers = headers
        var data = try SpeechWait.run(cancelled: cancelled) { try await Self.fetch(segment.url, headers: headers) }
        if let key = segment.key {
            let bytes = try keys[key.url] ?? SpeechWait.run(cancelled: cancelled) { try await Self.fetch(key.url, headers: headers) }
            keys[key.url] = bytes
            data = try HLSRemux.decrypt(data, key: bytes, iv: key.iv ?? HLSRemux.iv(segment.sequence))
        }
        if let initialization = segment.initialization {
            let bytes = try keys[initialization] ?? SpeechWait.run(cancelled: cancelled) { try await Self.fetch(initialization, headers: headers) }
            keys[initialization] = bytes
            data = bytes + data
        } else {
            data = MediaPayload.transportStream(data)
        }
        let memory = SpeechMemory(data)
        let context = Unmanaged.passUnretained(memory).toOpaque()
        var error = [CChar](repeating: 0, count: 256)
        guard let input = tvm_open_segment(context, speechMemoryRead, speechMemoryInterrupted, Int64(data.count), &error, Int32(error.count)) else {
            throw TVError.unsupported(SpeechFileAudio.message(error))
        }
        defer { tvm_close(input) }
        let stream = tvm_speech_stream(input, -1)
        guard stream >= 0, let audio = tvm_speech_open(input, stream, &error, Int32(error.count)) else {
            throw TVError.unsupported(L10n.text("This video has no sound to listen to."))
        }
        defer { tvm_speech_close(audio) }
        var samples: [Float] = [], buffer = [Float](repeating: 0, count: SpeechAudio.rate * 4)
        while true {
            var start: Int64 = 0
            let count = buffer.withUnsafeMutableBufferPointer { tvm_speech_read(audio, $0.baseAddress, Int32($0.count), &start) }
            if count <= 0 { break }
            samples += buffer.prefix(Int(count))
        }
        return samples
    }

    static func fetchText(_ url: URL, headers: [String: String]) async throws -> (String, URL) {
        var request = URLRequest(url: url, timeoutInterval: 30)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await BoundedHTTPData.load(request, session: URLSession.shared, maximumBytes: 16_000_000)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { throw TVError.http(status) }
        return (String(decoding: data, as: UTF8.self), response.url ?? url)
    }

    static func fetch(_ url: URL, headers: [String: String]) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 30)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await BoundedHTTPData.load(request, session: URLSession.shared, maximumBytes: 256_000_000)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { throw TVError.http(status) }
        return data
    }
}

/// A segment's bytes in memory for FFmpeg.
private final class SpeechMemory {
    let data: Data
    init(_ data: Data) { self.data = data }
}

private let speechMemoryRead: TVMReadFunction = { context, offset, buffer, size in
    guard let context, let buffer else { return -1 }
    let data = Unmanaged<SpeechMemory>.fromOpaque(context).takeUnretainedValue().data
    guard offset >= 0, offset < Int64(data.count), size > 0 else { return 0 }
    let count = min(Int(size), data.count - Int(offset))
    data.withUnsafeBytes { bytes in
        buffer.update(from: bytes.baseAddress!.advanced(by: Int(offset)).assumingMemoryBound(to: UInt8.self), count: count)
    }
    return Int32(count)
}
private let speechMemoryInterrupted: TVMInterruptFunction = { _ in 0 }
