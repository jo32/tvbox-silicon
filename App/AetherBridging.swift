import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

// The AetherEngine player engine (`Docs/aether-engine.md`) lives in its own framework, YXAether
// (`Packages/AetherBridge`, built by `Scripts/build-apple-aether.sh`). The app never links it: AetherEngine needs
// iOS and tvOS 17.4 (the app runs on 17.0), and it must call its own FFmpeg, not the app's static one. The app
// loads the framework at run time and talks to it through these two Objective-C protocols, so this one file is
// compiled into both (the package links to it), and the runtime matches the protocols by their names.

#if canImport(UIKit)
public typealias AetherHostView = UIView
#else
public typealias AetherHostView = NSView
#endif

/// The bytes of the file AetherEngine plays: the repackager's source (`RemuxSource`), read at any offset.
@objc(YXAetherByteSource) public protocol AetherByteSource: NSObjectProtocol {
    /// The file's size in bytes; 0 when unknown.
    var length: Int64 { get }
    /// Starts reading up to `count` bytes at `offset`. `done` gets them on any thread: fewer is fine, empty only at the
    /// end, nil on failure. Returns a ticket for `cancelRead`.
    func read(at offset: Int64, count: Int, done: @escaping @Sendable (Data?) -> Void) -> Int
    /// Gives up the read `ticket`: its `done` may still come, with nil.
    func cancelRead(_ ticket: Int)
}

/// One AetherEngine player, made by the YXAether framework's `YXAetherBridge` class. Main thread only.
@MainActor @objc(YXAetherBridging) public protocol AetherBridging: NSObjectProtocol {
    /// The picture, with the file's subtitles over it.
    var view: AetherHostView { get }
    /// The engine could be made: a player that isn't ready is never started.
    var isReady: Bool { get }
    /// AetherEngine's version: "7.83.1".
    var engineVersion: String { get }
    /// What happens, on the main thread: "firstFrame", "tracks", "ended", "failed" (detail: why), "log" (detail: a
    /// line of the engine's log worth keeping), "info" (detail: a line on leaving the app and coming back),
    /// "pictureInPicture" (the picture's layer for the window changed).
    var onEvent: ((String, String) -> Void)? { get set }

    /// Plays `source` from `start` seconds. `name` is the file's name (its extension names the container).
    /// Options: "matchContent" (Bool, Apple TV: the TV switches to the video's frame rate and range), "binaural" (Bool).
    func start(_ source: AetherByteSource, name: String, start: Double, options: [String: Any])
    func stop()
    func play()
    func pause()
    func seek(to seconds: Double)
    func setRate(_ rate: Float)
    func setVolume(_ volume: Float)
    func setMuted(_ muted: Bool)
    /// Fill the view (cropping) instead of fitting the picture in it.
    func setFills(_ fills: Bool)

    var position: Double { get }
    var duration: Double { get }
    var isPaused: Bool { get }
    var isBuffering: Bool { get }
    /// The first picture is on screen.
    var hasPicture: Bool { get }
    /// The file's audio and subtitle tracks, each a dictionary: "id" (Int), "kind" ("audio" or "sub"), "title",
    /// "lang", "codec", "profile" (String), "channels" (Int), "default", "forced", "external", "image", "selected" (Bool).
    var tracks: [[String: Any]] { get }
    func selectAudio(_ id: Int)
    /// A negative id turns the file's subtitles off.
    func selectSubtitle(_ id: Int)
    /// What plays: "width", "height" (Int), "frameRate" (Double), "videoCodec", "audioCodec", "format" ("sdr",
    /// "hdr10", "dolbyVision"...), "route" ("native", "software"), "decoder" (String), "channels" (Int).
    var media: [String: Any] { get }
    /// The look of the subtitles the engine's view draws: "scale" (Double, 1 = normal), "lift" (Double, the share of
    /// the height above the bottom), "color" and "background" ([red, green, blue, alpha] Doubles).
    func setSubtitleStyle(_ style: [String: Any])
    /// Seconds the file's subtitles wait; negative shows them early.
    func setSubtitleDelay(_ seconds: Double)

    // Optional: a YXAether built before the Sync panel (#6620) has none of these, and the app hides what needs them.

    /// The sound can be moved against the picture on the route this file plays (not where AVPlayer reads it directly).
    @objc optional var canDelayAudio: Bool { get }
    /// Seconds the sound comes later (negative: earlier), up to two either way. A change re-anchors playback where it
    /// is, so set it once a change is settled rather than on every step.
    @objc optional func setAudioDelay(_ seconds: Double)
    /// Surround sound as binaural stereo for headphones, or as it is (`HeadphoneSurround`; the "binaural" option sets it
    /// for the load). A change rebuilds playback where it is, playing or paused.
    @objc optional func setBinaural(_ on: Bool)
    /// The file's text subtitle lines that show between two times of its own clock (before any delay), each a
    /// dictionary: "start", "end" (Double seconds), "text" (String). Picture subtitles are left out.
    @objc optional func subtitleLines(from start: Double, to end: Double) -> [[String: Any]]

    // Optional: Picture in Picture (12-17). The window shows the engine's own picture, which the app's layer hasn't got.
    // "pictureInPicture" events say when it changes (the load made it, or the route changed).

    // Optional: a YXAether built before #7119 plays only files, and an HLS stream picked for AetherEngine plays in mpv.

    /// Plays the HLS stream at `url` from `start` seconds, read by the engine itself: an address on this device's
    /// loopback (`HLSProxy`, the repackager's, a download's), which sends the source's headers itself. Options as `start`'s.
    @objc optional func startStream(_ url: URL, start: Double, options: [String: Any])

    /// The picture's gravity by raw value (`AVLayerVideoGravity`): "resize" stretches it to the view, which is how a
    /// chosen aspect ratio (16:9, 4:3) and Stretch reach the engine; `setFills` alone turned both into fitting (#7275).
    /// Optional: a YXAether built before this has none, and the app falls back to `setFills`.
    @objc optional func setGravity(_ gravity: String)

    /// AVPlayer's layer (an `AVPlayerLayer`) on the engine's AVPlayer routes, or its `AVSampleBufferDisplayLayer` on the
    /// software route; nil before the load has one.
    @objc optional var pictureInPictureLayer: CALayer? { get }
    /// On the software route, the `AVPictureInPictureSampleBufferPlaybackDelegate` that answers the window's controls on
    /// the clock of the frames in its layer; nil on AVPlayer's routes.
    @objc optional var pictureInPicturePlaybackDelegate: AnyObject? { get }
    /// The window opened (from its will-start) or closed (did-stop, or a failed start): while it is up the engine keeps
    /// the picture going with the app away.
    @objc optional func setPictureInPictureActive(_ active: Bool)
}
