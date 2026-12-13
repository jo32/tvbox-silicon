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
        let address = Int(bitPattern: UnsafeRawPointer(mpv))
        events.async {
            guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
            mpv_terminate_destroy(OpaquePointer(pointer))
        }
    }

    public func load(_ url: URL, start: Double? = nil) {
        let address = url.isFileURL ? url.path : url.absoluteString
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

    @discardableResult
    public func command(_ arguments: [String]) -> Int32 {
        guard let mpv = current() else { return MPV_ERROR_UNINITIALIZED.rawValue }
        var strings: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { strings.forEach { free($0) } }
        return strings.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buffer.count) { mpv_command(mpv, $0) }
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

    public func setProperty(_ name: String, _ value: String) {
        guard let mpv = current() else { return }
        mpv_set_property_string(mpv, name, value)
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
            case MPV_EVENT_SHUTDOWN:
                onEvent?(.shutdown)
                return
            default: break
            }
        }
    }
}
