import Foundation
import os
import VideoToolbox

/// Which engine plays a video (`Docs/mpv-player-plan.md`), picked in the player's menu and kept for the next video.
public enum PlayerEngine: String, CaseIterable, Sendable {
    /// mpv for a file AVPlayer can only show converted (HDR on a screen that shows no HDR); AVPlayer for the rest,
    /// so Dolby Vision, Atmos and AirPlay keep working.
    case automatic
    /// AVPlayer for everything, as before mpv: such files play converted.
    case avPlayer = "avplayer"
    /// mpv for every video but live TV: the files the app repackages (MKV and the other formats AVPlayer can't open
    /// itself), and since #7119 also the MP4 files and HLS streams AVPlayer would open itself (`readsDirectly`).
    case mpv
    /// AetherEngine for the same videos as mpv (`Docs/aether-engine.md`): FFmpeg reads the file, VideoToolbox
    /// decodes and AVFoundation shows it, so Dolby Vision, HDR and Atmos keep the system's own handling. Only where
    /// the YXAether framework runs (iOS and tvOS 17.4, every Mac, builds with it): the app's `PlayerEngine.offered`.
    /// Elsewhere mpv plays those files, except on Apple TVs below tvOS 17.4 (`applying(aetherRuns:mpvStandsIn:)`).
    case aether

    public static let key = "player.engine"

    public static var current: PlayerEngine {
        get { UserDefaults.standard.string(forKey: key).flatMap(PlayerEngine.init(rawValue:)) ?? .automatic }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    /// The engines the Player Engine menu offers: Automatic, AVPlayer and mpv, and AetherEngine where it runs.
    public static func offered(aetherRuns: Bool) -> [PlayerEngine] {
        allCases.filter { $0 != .aether || aetherRuns }
    }

    /// This choice as it applies here: AetherEngine picked where it can't run (below iOS 17.4, a build without it, a
    /// framework that wouldn't load) plays in mpv, which takes the same files. Where mpv doesn't stand in
    /// (`mpvStandsIn` false: Apple TVs below tvOS 17.4, where mpv was never tried on a real one) it counts as Automatic.
    public func applying(aetherRuns: Bool, mpvStandsIn: Bool = true) -> PlayerEngine {
        guard self == .aether, !aetherRuns else { return self }
        return mpvStandsIn ? .mpv : .automatic
    }

    /// The engine that plays a file the repackager opens, after `failed` engines already failed on it, for this
    /// choice as it applies: AetherEngine falls back to mpv, and mpv to AVPlayer (nil: the file plays converted
    /// through AVPlayer, as before the other engines). AVPlayer's choice never uses another engine.
    public func engine(after failed: Set<PlayerEngine>) -> PlayerEngine? {
        switch self {
        case .avPlayer: nil
        case .aether where !failed.contains(.aether): .aether
        case .automatic, .mpv, .aether: failed.contains(.mpv) ? nil : .mpv
        }
    }

    /// Whether this choice, as it applies, plays a video AVPlayer would open itself (an MP4, an HLS stream, a drive's
    /// transcoded copy) in another engine: only mpv or AetherEngine picked, until each engine it falls back to failed
    /// on the video. Picking one did nothing for such videos before (#7119). Automatic leaves them with AVPlayer, so
    /// Dolby Vision, Atmos and AirPlay keep working as before.
    public func readsDirectly(failed: Set<PlayerEngine>) -> Bool {
        [.mpv, .aether].contains(self) && engine(after: failed) != nil
    }

    public var title: String {
        switch self {
        case .automatic: L10n.text("Automatic")
        case .avPlayer: "AVPlayer"
        case .mpv: "mpv"
        case .aether: "AetherEngine"
        }
    }
}

/// A video's Dolby Vision as its file has it (`Remux.dolbyVisionSource`): the profile, and for profile 7 its enhancement
/// layer. Profile 7 (UHD Blu-ray) is an HDR10 base layer, an enhancement layer and an RPU per frame; a full enhancement
/// layer (FEL) adds a residual the base layer lacks, a minimal one (MEL) adds nothing (Docs/dolby-vision-fel.md).
public struct DolbyVisionSource: Equatable, Sendable {
    public var profile: Int
    /// "FEL" or "MEL" for profile 7; nil for other profiles, or when the RPU couldn't be read.
    public var layer: String?
    public var isFEL: Bool { layer == "FEL" }
    /// Whether the container says so; false when only the picture's own metadata does.
    public var isDeclared: Bool

    /// `enhancement` as `TVMStream.doviEnhancement` has it: 2 full, 1 minimal, 0 unknown.
    public init(profile: Int, enhancement: Int, isDeclared: Bool = true) {
        self.profile = profile
        self.isDeclared = isDeclared
        layer = profile == 7 ? [1: "MEL", 2: "FEL"][enhancement] : nil
    }

    /// Whether `engine` shows this picture in its colours. Profile 5 has Dolby's own colour coding and no HDR10 picture
    /// beneath: mpv's output here shows it green and purple, and so does AetherEngine when the container doesn't declare
    /// it, which it looks for only in files it opens by address (#10113). AVPlayer shows it, through the repackager.
    public func showsColors(in engine: PlayerEngine) -> Bool {
        guard profile == 5 else { return true }
        return engine == .aether ? isDeclared : engine != .mpv
    }

    /// The profile a Dolby Vision configuration box (`dvcC`, `dvvC`, `dvwC`) declares: its third byte's top seven bits.
    public static func profile(record data: Data) -> Int? {
        guard data.count >= 4 else { return nil }
        return Int(data[data.startIndex + 2] >> 1)
    }
}

/// Settings › Playback › Full Dolby Vision (FEL): Dolby Vision 7 with a full enhancement layer plays in AetherEngine
/// with both layers composed (its `DualLayerDolbyVision` component), also when the Player Engine is Automatic; where the
/// device can't compose them in real time, AetherEngine plays 8.1 with the layer folded into its curves. Off, every
/// engine plays the base layer as before (8.1 through AVPlayer or AetherEngine, HDR10 through mpv). On unless turned off.
public enum DolbyVisionFEL {
    public static let key = "player.dolbyVisionFEL"

    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: key) as? Bool ?? true }

    /// Whether both layers are to be composed: the setting is on, and this device's decoder kept up with them so far.
    public static func composes(_ defaults: UserDefaults = .standard) -> Bool { isOn(defaults) && !gaveUp.withLock { $0 } }

    /// Set once the decoder failed picture after picture with both layers (iPhone 12 and 13, #7611, #7621): the video
    /// flickered to its end. Until the app opens again, such files play as with the setting off.
    public static func giveUp() { gaveUp.withLock { $0 = true } }
    private static let gaveUp = OSAllocatedUnfairLock(initialState: false)

    /// Whether a line of AetherEngine's log says so: it counts the pictures its hardware decoder failed on, and writes
    /// at the first and then every hundredth. A seek or a damaged spot costs a few, not a hundred.
    public static func decoderFails(_ line: String) -> Bool {
        guard line.contains("[HardwareVideoDecoder] decode callback error"),
              let count = line.firstMatch(of: /(\d+) this session/)?.output.1 else { return false }
        return (Int(count) ?? 0) >= 100
    }

    /// Under the switch in Settings.
    public static var note: String {
        L10n.text("Dolby Vision profile 7 with a full enhancement layer (FEL, the two-layer format of UHD Blu-ray discs) plays in AetherEngine with both layers put together, as it was graded, also when the Player Engine is Automatic. Off, only its base layer plays.")
    }

    /// Whether Automatic plays this file in AetherEngine rather than where it would go (AVPlayer, or mpv when the
    /// screen shows no HDR): only Dolby Vision 7 FEL, with the setting on, where AetherEngine runs and hasn't failed on it.
    public static func playsInAether(_ source: DolbyVisionSource?, engine: PlayerEngine, isOn: Bool, aetherRuns: Bool,
                                     failed: Set<PlayerEngine>, hardwareHEVC: Bool = decodesHEVCInHardware) -> Bool {
        engine == .automatic && readsLayer(engine: engine, isOn: isOn, aetherRuns: aetherRuns, failed: failed, hardwareHEVC: hardwareHEVC)
            && source?.isFEL == true
    }

    /// Whether a Dolby Vision 7 file AVPlayer opens by itself (an MP4) is repackaged instead, so that its RPUs say which
    /// layer it has and a full one plays in AetherEngine: where Automatic or AetherEngine could compose it.
    public static func readsLayer(engine: PlayerEngine, isOn: Bool, aetherRuns: Bool, failed: Set<PlayerEngine>,
                                  hardwareHEVC: Bool = decodesHEVCInHardware) -> Bool {
        [.automatic, .aether].contains(engine) && isOn && aetherRuns && hardwareHEVC && !failed.contains(.aether)
    }

    /// AetherEngine composes the layers only as the hardware decodes them; without an HEVC decoder (a Simulator, an
    /// Apple TV HD) it would decode 4K in software, so Automatic keeps its usual engine there.
    public static let decodesHEVCInHardware = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)

    /// Settings shows the switch only where it does something: AetherEngine runs and decodes HEVC in hardware.
    public static func offered(aetherRuns: Bool) -> Bool { aetherRuns && decodesHEVCInHardware }
}

/// Settings › Playback › Lossless Atmos & DTS:X: TrueHD Atmos and DTS:X keep their objects and heights (#9746). No Apple
/// device takes either as it is or sends it on to a receiver, and FFmpeg decodes their 7.1 alone, so AetherEngine renders
/// the objects to 7.1.4 (its `TrueHDObjectAudio` and `DTSXObjectAudio` components): spatial audio on iPhone, iPad and Mac,
/// Dolby Atmos on a receiver behind an Apple TV. Off unless turned on: AetherEngine plays such a file, without what only
/// AVPlayer offers. Docs/object-audio.md.
public enum ObjectAudio {
    public static let key = "player.objectAudio"

    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key) }

    /// The system plays the rendered sound as spatial audio from 26 on.
    public static var systemPlaysIt: Bool {
        if #available(iOS 26, tvOS 26, macOS 26, *) { true } else { false }
    }

    /// Settings shows the switch only where it does something.
    public static func offered(aetherRuns: Bool, systemPlaysIt: Bool = systemPlaysIt) -> Bool { aetherRuns && systemPlaysIt }

    /// Whether Automatic plays this file in AetherEngine for its sound. Not one whose HDR picture has to be converted for
    /// this screen (`convertsPicture`), which stays in mpv, nor where AetherEngine would decode 4K HEVC in software.
    public static func playsInAether(_ hasObjects: Bool, engine: PlayerEngine, isOn: Bool, aetherRuns: Bool, convertsPicture: Bool,
                                     failed: Set<PlayerEngine>, systemPlaysIt: Bool = systemPlaysIt,
                                     hardwareHEVC: Bool = DolbyVisionFEL.decodesHEVCInHardware) -> Bool {
        engine == .automatic && hasObjects && isOn && offered(aetherRuns: aetherRuns, systemPlaysIt: systemPlaysIt)
            && hardwareHEVC && !convertsPicture && !failed.contains(.aether)
    }

    /// Under the switch in Settings.
    public static var note: String {
        L10n.text("TrueHD Atmos and DTS:X play in AetherEngine with their height channels, as spatial audio on headphones or as Dolby Atmos on a receiver. Off, they play as lossless 7.1. The sound is rendered on this device, not passed through.")
    }
}

/// Settings › Playback › Surround on Headphones: what AetherEngine plays in surround becomes binaural stereo (its
/// `AudioShaping.binaural`), each channel, heights included, a speaker around the listener, instead of a flat downmix.
/// Only while the sound goes to headphones the system plays no Spatial Audio on: AirPods keep theirs, with head tracking,
/// and speakers and receivers their channels. Off unless turned on. Docs/object-audio.md.
public enum HeadphoneSurround {
    public static let key = "player.headphoneSurround"

    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key) }

    /// One output of the audio route: `AVAudioSession.Port`'s raw value, and whether the system plays Spatial Audio on it.
    public struct Output: Sendable {
        let port: String, spatial: Bool
        public init(port: String, spatial: Bool) { self.port = port; self.spatial = spatial }
    }

    /// The ports headphones are on. A Bluetooth speaker or a USB DAC on desk speakers can't be told from headphones.
    static let ports: Set<String> = ["Headphones", "BluetoothA2DPOutput", "BluetoothLE", "USBAudio"]

    /// Whether everything the sound goes to is headphones without the system's own Spatial Audio.
    public static func fits(_ outputs: [Output]) -> Bool {
        !outputs.isEmpty && outputs.allSatisfy { ports.contains($0.port) && !$0.spatial }
    }

    /// Whether a Mac's output is Apple's own Bluetooth headphones (AirPods, Beats), by CoreAudio's model: the Bluetooth
    /// product and vendor in hexadecimal, "2014 4c", where 4c is Apple. Other outputs have names there ("Speaker").
    public static func isAppleBluetooth(modelUID: String?) -> Bool {
        guard let parts = modelUID?.split(separator: " "), parts.count == 2 else { return false }
        return UInt32(parts[0], radix: 16) != nil && UInt32(parts[1], radix: 16) == 0x4c
    }

    /// Under the switch in Settings.
    public static var note: String {
        L10n.text("On ordinary wired or Bluetooth headphones, surround sound played in AetherEngine comes from around and above you (binaural rendering). Turn on Lossless Atmos & DTS:X to include their height channels. Other surround videos need AetherEngine as the Player Engine.")
            + L10n.text(" Headphones the system plays Spatial Audio on, such as AirPods, keep it.")
    }
}

/// AV1 the system player can't show (no AV1 hardware: iPhones and iPads before the A17 Pro and M4, Macs before the
/// M3, every Apple TV) played its sound alone in an MP4 (#8060). Such a video plays in AetherEngine instead, which
/// decodes it with dav1d, and says so; only this playback, the Player Engine setting stays as it is.
public enum AV1Playback {
    /// AVFoundation's codes of an AV1 picture: plain, and Dolby Vision on an AV1 base.
    static let codes: Set<String> = ["av01", "dav1"]

    /// Whether the codes of a picture AVPlayer refused (its video tracks not playable) are all AV1's.
    public static func refused(_ codecs: [String]) -> Bool { !codecs.isEmpty && codecs.allSatisfy(codes.contains) }

    /// Whether a video whose picture is AV1 the system player can't show as it is (`unplayable`: AVPlayer refused it, or
    /// the repackager would convert it, `Remux.convertsAV1Picture`) plays in AetherEngine: with Automatic or AVPlayer
    /// picked, which would leave it to AVPlayer, where AetherEngine runs and hasn't failed on it. mpv decodes AV1
    /// itself, and AetherEngine picked plays it there anyway.
    public static func playsInAether(unplayable: Bool, engine: PlayerEngine, aetherRuns: Bool, failed: Set<PlayerEngine>) -> Bool {
        unplayable && [.automatic, .avPlayer].contains(engine) && aetherRuns && !failed.contains(.aether)
    }

    /// The player's notice once AetherEngine shows the picture.
    public static var notice: String { L10n.text("This video is AV1, so it's playing with AetherEngine.") }
}
