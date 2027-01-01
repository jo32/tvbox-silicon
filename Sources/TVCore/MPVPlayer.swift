import AVFoundation
import Foundation
import TVMPV

/// libmpv playing into an `AVSampleBufferDisplayLayer` through the AVFoundation video output
/// (`Docs/mpv-player-plan.md`, phase 0). Frames keep their colour tags, so an HDR picture stays HDR on an HDR
/// screen and the system maps it to SDR on any other, at full size; nothing is encoded again.
///
/// mpv runs its own threads; this class only sets options, sends commands and drains events on a queue of its own.
/// Call `stop()` before letting go of it: the wakeup callback holds an unretained pointer to the player.
public final class MPVPlayer: @unchecked Sendable {
    public enum Event: Sendable {
        case fileLoaded
        /// The first frame after a load or a seek is on its way to the screen.
        case playbackRestart
        case endFile(reason: Int32, error: String?)
        case log(level: String, prefix: String, text: String)
        /// An observed property (`observe`) changed: a number, a flag as 0 or 1, or nil while it has no value.
        case property(name: String, value: Double?)
        /// An observed text property (`observeText`) changed; nil while it has no value. Node properties such as
        /// `track-list` arrive as JSON.
        case text(name: String, value: String?)
        case shutdown
    }

    public struct Failure: Error, CustomStringConvertible {
        public let call: String
        public let code: Int32
        public var description: String { "mpv \(call): \(String(cString: mpv_error_string(code))) (\(code))" }
    }

    public let layer: AVSampleBufferDisplayLayer
    /// Called on the player's event queue.
    public var onEvent: (@Sendable (Event) -> Void)?
    private var handle: OpaquePointer?
    private let events = DispatchQueue(label: "com.tvbox.yingxia.mpv.events")
    private let lock = NSLock()
    /// Byte sources `load(_:name:start:)` gave mpv, by the identifier in their `yingxia://` address.
    private var sources: [String: RemuxSource] = [:]
    /// The properties `observeText` asked for, so one without a value is still reported as text.
    private var observedText: Set<String> = []
    /// `-qaMPVTrace 1`: the stream's opens, first and slow reads, and mpv's verbose log, for QA.
    public static let traces = UserDefaults.standard.bool(forKey: "qaMPVTrace")
    /// The URL scheme mpv reads byte sources from (`mpv_stream_cb_add_ro`).
    static let sourceScheme = "yingxia"

    /// libmpv's client API version, "major.minor", for the log.
    public static var clientAPI: String {
        let version = tvmpv_client_api_version()
        return "\(version >> 16).\(version & 0xffff)"
    }

    public init(layer: AVSampleBufferDisplayLayer) {
        self.layer = layer
    }

    deinit { stop() }

    /// Creates the mpv core with the options the engine relies on, in the order the AVFoundation output needs
    /// (`avfoundation-composite-osd` right after `vo`, before any `hwdec` option; otherwise tvOS freezes on exit).
    public func start(logLevel: String = "info") throws {
        guard handle == nil else { return }
        guard let mpv = mpv_create() else { throw Failure(call: "create", code: MPV_ERROR_NOMEM.rawValue) }
        handle = mpv
        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        try check(mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &wid), "wid")
        try set("vo", "avfoundation")
        #if os(iOS)
        // Subtitles drawn into the frames, so they show in picture in picture too.
        try set("avfoundation-composite-osd", "yes")
        #else
        // A separate subtitle layer; compositing tints the picture grey on tvOS.
        try set("avfoundation-composite-osd", "no")
        #endif
        try set("hwdec", "videotoolbox")
        try set("hwdec-codecs", "all")
        try set("hwdec-software-fallback", "yes")
        // Tag frames with the content's colours so the display layer (and the TV) see HDR as HDR.
        try set("target-colorspace-hint", "yes")
        #if os(tvOS)
        // The AVFoundation audio output's clock carries no HDMI latency, so video stutters against it on a real
        // Apple TV; AudioUnit's clock is the hardware's (Streamyfin's finding).
        try set("ao", "audiounit")
        #endif
        try set("keep-open", "yes")
        try set("idle", "yes")
        try set("input-default-bindings", "no")
        try set("input-vo-keyboard", "no")
        // Bounded read-ahead and read-behind: low memory is the first thing to go wrong on an Apple TV.
        try set("cache", "yes")
        try set("demuxer-max-bytes", "150MiB")
        try set("demuxer-max-back-bytes", "50MiB")
        try check(mpv_request_log_messages(mpv, logLevel), "request_log_messages")
        try check(mpv_initialize(mpv), "initialize")
        try check(mpv_stream_cb_add_ro(mpv, Self.sourceScheme, Unmanaged.passUnretained(self).toOpaque()) { context, uri, info in
            guard let context, let uri, let info else { return MPV_ERROR_LOADING_FAILED.rawValue }
            let player = Unmanaged<MPVPlayer>.fromOpaque(context).takeUnretainedValue()
            guard let source = player.source(for: String(cString: uri)) else { return MPV_ERROR_LOADING_FAILED.rawValue }
            if MPVPlayer.traces { Diagnostics.shared.record(.debug, "mpv", "stream open \(String(cString: uri)) length=\(source.length)") }
            MPVSourceReader(source).install(in: info)
            return 0
        }, "stream_cb_add_ro")
        mpv_set_wakeup_callback(mpv, { context in
            guard let context else { return }
            Unmanaged<MPVPlayer>.fromOpaque(context).takeUnretainedValue().wake()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    /// Shuts mpv down; safe to call twice. Commands and property reads return nothing from here on. The core is
    /// destroyed on the event queue, after any event drain that is still running (it must not overlap one).
    public func stop() {
        lock.lock()
        let mpv = handle
        handle = nil
        lock.unlock()
        guard let mpv else { return }
        mpv_set_wakeup_callback(mpv, nil, nil)
        let opened = lock.withLock { () -> [RemuxSource] in defer { sources = [:] }; return Array(sources.values) }
        let address = Int(bitPattern: UnsafeRawPointer(mpv))
        events.async {
            guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
            mpv_terminate_destroy(OpaquePointer(pointer))
            // Closed once mpv, which may still be reading them, is gone.
            Task { for source in opened { await source.close() } }
        }
    }

    /// Plays `source` through mpv's stream callbacks: a file, an HTTP link with its headers and renewal, or a drive's
    /// stream, read the same way the repackager reads it. `name` (the file name) only hints at the format. The player
    /// closes the source when it stops.
    public func load(_ source: RemuxSource, name: String, start: Double? = nil) {
        let id = UUID().uuidString
        lock.withLock { sources[id] = source }
        let suffix = (name as NSString).pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        load(address: "\(Self.sourceScheme)://\(id)" + (suffix.isEmpty ? "" : ".\(suffix)"), start: start)
    }

    private func source(for address: String) -> RemuxSource? {
        guard let rest = address.split(separator: "://", maxSplits: 1).last else { return nil }
        let id = String(rest.prefix { $0 != "." })
        return lock.withLock { sources[id] }
    }

    /// Reports `name` with `.property` events from now on: as a flag, or as a number.
    public func observe(_ name: String, flag: Bool = false) {
        guard let mpv = current() else { return }
        mpv_observe_property(mpv, 0, name, flag ? MPV_FORMAT_FLAG : MPV_FORMAT_DOUBLE)
    }

    /// Reports `name` with `.text` events from now on, as mpv formats it (JSON for a node such as `track-list`).
    public func observeText(_ name: String) {
        guard let mpv = current() else { return }
        lock.withLock { observedText.insert(name) }
        mpv_observe_property(mpv, 0, name, MPV_FORMAT_STRING)
    }

    public func load(_ url: URL, start: Double? = nil) {
        load(address: url.isFileURL ? url.path : url.absoluteString, start: start)
    }

    private func load(address: String, start: Double?) {
        if let start, start > 0 {
            command(["loadfile", address, "replace", "-1", "start=\(start)"])
        } else {
            command(["loadfile", address])
        }
    }

    public var paused: Bool {
        get { flag("pause") ?? false }
        set { setProperty("pause", newValue ? "yes" : "no") }
    }

    /// `relative` seeks by that many seconds; otherwise to that position. Exact, so the time is comparable.
    public func seek(_ seconds: Double, relative: Bool) {
        command(["seek", String(seconds), relative ? "relative+exact" : "absolute+exact"])
    }

    /// Sends a command without waiting for mpv to run it; nonzero when mpv refused to take it.
    ///
    /// Commands and property writes never wait: on tvOS the video output creates its subtitle layer on the main
    /// thread with `dispatch_sync` while it starts, so a caller on the main thread waiting for mpv's core then
    /// would deadlock the app (a black, frozen screen on load). Reads (`double`, `flag`, ...) do wait: call them on the
    /// main thread only once the first frame is out, and use `read` for any that repeats.
    @discardableResult
    public func command(_ arguments: [String]) -> Int32 {
        guard let mpv = current() else { return MPV_ERROR_UNINITIALIZED.rawValue }
        var strings: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { strings.forEach { free($0) } }
        return strings.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buffer.count) { mpv_command_async(mpv, 0, $0) }
        }
    }

    /// Reads off the caller's thread. mpv's core can stop answering for seconds (its video output while the app goes to
    /// the background), and a repeated read on the main thread then hung the app until iOS ended it (5e342a3e6a8e).
    /// On the event queue, where `stop` also destroys the core: a read never overlaps that, and after it finds nothing.
    public func read<Value: Sendable>(_ body: @escaping @Sendable (MPVPlayer) -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            events.async { continuation.resume(returning: body(self)) }
        }
    }

    public func string(_ name: String) -> String? {
        guard let mpv = current(), let value = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(value) }
        return String(cString: value)
    }

    public func double(_ name: String) -> Double? {
        guard let mpv = current() else { return nil }
        var value = 0.0
        return mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &value) >= 0 ? value : nil
    }

    public func int(_ name: String) -> Int64? {
        guard let mpv = current() else { return nil }
        var value: Int64 = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_INT64, &value) >= 0 ? value : nil
    }

    public func flag(_ name: String) -> Bool? {
        guard let mpv = current() else { return nil }
        var value: Int32 = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_FLAG, &value) >= 0 ? value != 0 : nil
    }

    /// Sets a property without waiting for mpv (see `command`).
    public func setProperty(_ name: String, _ value: String) {
        guard let mpv = current() else { return }
        value.withCString { text in
            var pointer: UnsafePointer<CChar>? = text
            _ = withUnsafeMutablePointer(to: &pointer) { mpv_set_property_async(mpv, 0, name, MPV_FORMAT_STRING, $0) }
        }
    }

    private func current() -> OpaquePointer? {
        lock.lock()
        defer { lock.unlock() }
        return handle
    }

    private func set(_ name: String, _ value: String) throws {
        guard let mpv = handle else { return }
        try check(mpv_set_option_string(mpv, name, value), name)
    }

    private func check(_ code: Int32, _ call: String) throws {
        if code < 0 { throw Failure(call: call, code: code) }
    }

    private func wake() {
        events.async { [self] in drain() }
    }

    private func drain() {
        while let mpv = current(), let event = mpv_wait_event(mpv, 0) {
            let id = event.pointee.event_id
            if id == MPV_EVENT_NONE { return }
            switch id {
            case MPV_EVENT_FILE_LOADED: onEvent?(.fileLoaded)
            case MPV_EVENT_PLAYBACK_RESTART: onEvent?(.playbackRestart)
            case MPV_EVENT_END_FILE:
                if let data = event.pointee.data?.assumingMemoryBound(to: mpv_event_end_file.self) {
                    let error = data.pointee.error < 0 ? String(cString: mpv_error_string(data.pointee.error)) : nil
                    onEvent?(.endFile(reason: Int32(data.pointee.reason.rawValue), error: error))
                }
            case MPV_EVENT_LOG_MESSAGE:
                if let data = event.pointee.data?.assumingMemoryBound(to: mpv_event_log_message.self) {
                    let text = String(cString: data.pointee.text).trimmingCharacters(in: .newlines)
                    onEvent?(.log(level: String(cString: data.pointee.level), prefix: String(cString: data.pointee.prefix), text: text))
                }
            case MPV_EVENT_PROPERTY_CHANGE:
                if let data = event.pointee.data?.assumingMemoryBound(to: mpv_event_property.self) {
                    let property = data.pointee, name = String(cString: property.name)
                    if property.format == MPV_FORMAT_STRING || property.format == MPV_FORMAT_NONE && lock.withLock({ observedText.contains(name) }) {
                        let text = property.format == MPV_FORMAT_STRING
                            ? property.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee.map { String(cString: $0) } : nil
                        onEvent?(.text(name: name, value: text))
                        continue
                    }
                    var value: Double?
                    if property.format == MPV_FORMAT_DOUBLE, let pointer = property.data {
                        value = pointer.assumingMemoryBound(to: Double.self).pointee
                    } else if property.format == MPV_FORMAT_FLAG, let pointer = property.data {
                        value = pointer.assumingMemoryBound(to: Int32.self).pointee != 0 ? 1 : 0
                    }
                    onEvent?(.property(name: name, value: value))
                }
            case MPV_EVENT_SHUTDOWN:
                onEvent?(.shutdown)
                return
            default: break
            }
        }
    }
}

/// One opened `yingxia://` stream: mpv's demuxer thread reads it synchronously, so each read waits for the source's
/// asynchronous one. `cancel_fn` (a seek elsewhere, a stop) ends the wait at once.
private final class MPVSourceReader: @unchecked Sendable {
    private let source: RemuxSource
    /// Only mpv's stream thread reads and moves it.
    private var offset: Int64 = 0
    private let lock = NSLock()
    private var cancelled = false
    private var reading: Task<Void, Never>?
    private var reads = 0
    /// The most one read asks the source for: mpv asks for its buffer size, a cloud stream reads ahead on its own.
    private static let largestRead = 1 << 20

    init(_ source: RemuxSource) { self.source = source }

    /// Fills mpv's callbacks with this reader, which mpv holds (retained) until `close_fn`.
    func install(in info: UnsafeMutablePointer<mpv_stream_cb_info>) {
        info.pointee.cookie = Unmanaged.passRetained(self).toOpaque()
        info.pointee.read_fn = { cookie, buffer, count in
            guard let cookie, let buffer else { return -1 }
            return Unmanaged<MPVSourceReader>.fromOpaque(cookie).takeUnretainedValue().read(into: buffer, count: count)
        }
        info.pointee.seek_fn = { cookie, offset in
            guard let cookie else { return Int64(MPV_ERROR_GENERIC.rawValue) }
            return Unmanaged<MPVSourceReader>.fromOpaque(cookie).takeUnretainedValue().seek(to: offset)
        }
        info.pointee.size_fn = { cookie in
            guard let cookie else { return Int64(MPV_ERROR_UNSUPPORTED.rawValue) }
            let length = Unmanaged<MPVSourceReader>.fromOpaque(cookie).takeUnretainedValue().source.length
            return length > 0 ? length : Int64(MPV_ERROR_UNSUPPORTED.rawValue)
        }
        info.pointee.close_fn = { cookie in
            guard let cookie else { return }
            Unmanaged<MPVSourceReader>.fromOpaque(cookie).release()
        }
        info.pointee.cancel_fn = { cookie in
            guard let cookie else { return }
            Unmanaged<MPVSourceReader>.fromOpaque(cookie).takeUnretainedValue().cancel()
        }
    }

    private func seek(to target: Int64) -> Int64 {
        guard target >= 0, source.length <= 0 || target <= source.length else { return Int64(MPV_ERROR_GENERIC.rawValue) }
        offset = target
        return target
    }

    private func read(into buffer: UnsafeMutablePointer<CChar>, count: UInt64) -> Int64 {
        if source.length > 0, offset >= source.length { return 0 }
        let wanted = Int(min(count, UInt64(Self.largestRead)))
        guard wanted > 0 else { return 0 }
        final class Outcome: @unchecked Sendable { var data: Data?; var error: Error? }
        let outcome = Outcome(), done = DispatchSemaphore(value: 0)
        let began = Date()
        reads += 1
        let task = Task { [source, offset] in
            do { outcome.data = try await source.read(at: offset, count: wanted) } catch { outcome.error = error }
            done.signal()
        }
        let stopped = lock.withLock { () -> Bool in
            if cancelled { return true }
            reading = task
            return false
        }
        if stopped { task.cancel() }
        done.wait()
        lock.withLock { reading = nil }
        guard let data = outcome.data else {
            if let error = outcome.error, !(error is CancellationError), !lock.withLock({ cancelled }) {
                Diagnostics.shared.failure("mpv", "source read at=\(offset)", error)
            }
            return -1
        }
        let count = min(data.count, wanted)
        let took = Date().timeIntervalSince(began)
        if MPVPlayer.traces, reads <= 3 || took > 1 {
            Diagnostics.shared.record(.debug, "mpv", "stream read #\(reads) at=\(offset) asked=\(count) got=\(data.count) ms=\(Int(took * 1000))")
        }
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            UnsafeMutableRawPointer(buffer).copyMemory(from: base, byteCount: count)
        }
        offset += Int64(count)
        return Int64(count)
    }

    private func cancel() {
        let task = lock.withLock { () -> Task<Void, Never>? in cancelled = true; return reading }
        task?.cancel()
    }
}
