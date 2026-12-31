import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import AVKit
import CoreMedia
import CoreVideo
import VideoToolbox
import Metal
import os
import TVCore

/// Sharper and smoother video with Apple's own machine-learning frame processors (VideoToolbox, OS 26):
/// super resolution upscales a picture smaller than the screen, and frame interpolation lifts 24–30 fps
/// to 60. AVPlayer still decodes and keeps time. Frames come out of an AVPlayerItemVideoOutput, go
/// through the processors on a queue of their own, and are drawn by a sample-buffer layer above AVKit's
/// picture (under danmaku and the controls), on the item's own timebase so sound stays in sync. When
/// there is nothing to improve (HDR, AirPlay, a hot device, a picture already big and fast enough, an
/// older system) that layer steps aside and AVKit's own picture shows. SDR to HDR turns SDR frames into HLG HDR
/// ones on the GPU, for a screen that shows HDR (#3494).
enum VideoEnhancement {
    static let upscaleKey = "videoUpscale"
    static let smoothKey = "videoSmoothMotion"
    static let hdrKey = "videoSDRToHDR"

    static var upscaleNote: String { L10n.text("Upscales video smaller than your screen with on-device machine learning.") }
    static var smoothNote: String { L10n.text("Adds in-between frames so 24–30 fps video plays at 60 fps. Uses more battery, and films can look like TV soap operas.") }
    static var hdrNote: String { L10n.text("Shows SDR video in HDR on an HDR screen, with brighter highlights. Uses more battery.") }
    static var hdrStrengthNote: String { L10n.text("HDR Strength sets how much brighter the highlights get; faces and other midtones stay as they are.") }
    /// Every note, for a settings group that explains its switches underneath.
    static var note: String {
        [canUpscale ? upscaleNote : nil, canSmooth ? smoothNote : nil, canConvertHDR ? hdrNote + " " + hdrStrengthNote : nil]
            .compactMap { $0 }.joined(separator: " ")
    }
    /// Whether any picture switch is offered on this device.
    static var offered: Bool { canUpscale || canSmooth || canConvertHDR }
    /// Keep the surface and observer available when an HDR display is connected later.
    static var supported: Bool { canUpscale || canSmooth || supportsHDRConversion }

    /// Whether Sharper Picture is offered: with Apple's scaler, or with Anime4K or Waifu2x (`VideoUpscaler`).
    static var canUpscale: Bool { canUpscaleWithApple || canUpscaleWithAI }

    /// Anime4K and Waifu2x need only the GPU (and the Neural Engine, which Core ML falls back from), but they run in
    /// this pipeline, which needs OS 26 on a real device.
    static let canUpscaleWithAI: Bool = {
        #if targetEnvironment(simulator)
        return false
        #else
        if #available(macOS 26, iOS 26, tvOS 26, *) { return MTLCreateSystemDefaultDevice() != nil }
        return false
        #endif
    }()

    /// Whether Apple's scaler runs here: OS 26 on a real device (the Simulator has no processors), unless the scaler
    /// failed every size it was started at on this system before (`EnhancementHealth`).
    static let canUpscaleWithApple: Bool = {
        #if targetEnvironment(simulator)
        return false
        #else
        if #available(macOS 26, iOS 26, tvOS 26, *) { return VTLowLatencySuperResolutionScalerConfiguration.isSupported && usable(.scale) }
        return false
        #endif
    }()

    static let canSmooth: Bool = {
        #if targetEnvironment(simulator)
        return false
        #else
        if #available(macOS 26, iOS 26, tvOS 26, *) { return VTLowLatencyFrameInterpolationConfiguration.isSupported && usable(.smooth) }
        return false
        #endif
    }()

    /// SDR to HDR: OS 26 on a real device with a GPU and a screen that shows HDR (on a Mac or an Apple TV, one
    /// connected that does). The conversion is a Metal pass, not a machine-learning model, so it has no health record.
    /// Read each time: a Mac can move to another display and an Apple TV to another TV.
    static var canConvertHDR: Bool { supportsHDRConversion && AVPlayer.eligibleForHDRPlayback }
    static let supportsHDRConversion: Bool = {
        #if targetEnvironment(simulator)
        return false
        #else
        if #available(macOS 26, iOS 26, tvOS 26, *) { return MTLCreateSystemDefaultDevice() != nil }
        return false
        #endif
    }()

    /// What the processors turned out able to do on this device and system, shared by every player and kept across
    /// launches: an A13 iPad started both for every video and size, and both failed their first frames each time (#2737).
    static let health = OSAllocatedUnfairLock(initialState: EnhancementHealth.load(system: ProcessInfo.processInfo.operatingSystemVersionString))

    static func usable(_ kind: EnhancementHealth.Kind) -> Bool { health.withLock { $0.usable(kind) } }

    /// A processor of `kind` got through frames: its later failures are a size's, never the device's.
    static func worked(_ kind: EnhancementHealth.Kind) {
        let saved: EnhancementHealth? = health.withLock { health in
            guard !health.hasWorked(kind) else { return nil }
            health.worked(kind)
            return health
        }
        saved?.save()
    }

    /// A size of `kind` failed before getting through frames. True when that leaves the kind off on this device.
    static func failedAtOnce(_ configuration: String, kind: EnhancementHealth.Kind) -> Bool {
        let (unusable, saved) = health.withLock { health in (health.failedAtOnce(configuration, kind: kind), health) }
        saved.save()
        return unusable
    }
}

#if !os(tvOS)
/// Whether Low Power Mode is on, for the views that say what it pauses.
@MainActor @Observable final class LowPowerMode {
    static let shared = LowPowerMode()
    private(set) var isOn = ProcessInfo.processInfo.isLowPowerModeEnabled

    private init() {
        // Posted on any thread.
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            Task { @MainActor in LowPowerMode.shared.isOn = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
    }
}

/// Under the picture switches while Low Power Mode pauses them (`VideoEnhancer.allowed`): a switch stayed on with nothing
/// to say why the video wasn't smoother. Nothing while Low Power Mode or every switch is off.
struct EnhancementPausedNote: View {
    @AppStorage(VideoEnhancement.upscaleKey) private var upscales = false
    @AppStorage(VideoEnhancement.smoothKey) private var smooths = false
    @AppStorage(VideoEnhancement.hdrKey) private var converts = false

    var body: some View {
        if VideoEnhancement.offered, upscales || smooths || converts, LowPowerMode.shared.isOn {
            Label(L10n.text("Low Power Mode is on, so Smooth Motion, Sharper Picture and SDR to HDR are paused."), systemImage: "battery.25percent")
                .accessibilityIdentifier("enhancement.lowPower")
        }
    }
}
#endif

struct VideoEnhancementOptions: Equatable, Sendable {
    var upscale = false
    /// Apple's scaler, or the model chains of Anime4K or Waifu2x, best first: a device that can't keep up with one
    /// moves to the next (Waifu2x, then Anime4K's, then its lighter one). Only downloaded models are listed.
    var upscaler = VideoUpscaler.apple
    var chains: [[URL]] = []
    var smooth = false
    /// The picture's size on screen, in pixels.
    var target = CGSize.zero
    /// QA: a block stepping along the bottom once per drawn frame, proving the processed frames are on screen.
    var mark = false
    /// The grid smoothed frames are drawn on: the screen's refresh rate while smoothing.
    var outputRate = 60.0
    /// SDR frames converted to HLG HDR before they are drawn.
    var hdr = false
    /// How much the conversion lifts the highlights (#3882).
    var hdrStrength = HDRStrength.standard
}

/// A frame format handed from the pipeline's queue to the main actor; format descriptions are immutable.
struct VideoFormatBox: @unchecked Sendable { let format: CMFormatDescription }

struct VideoEnhancementStatus: Equatable, Sendable {
    var upscaling = false
    /// Which upscaler takes the frames now: Apple's, or Anime4K or Waifu2x (also once a device too slow for Waifu2x
    /// moved to Anime4K). Nil while none does: the player's tags name it only then (#3646).
    var upscaler: VideoUpscaler?
    var smoothing = false
    /// The source's frames per second, to the hundredth; 0 until two frames have been seen.
    var sourceRate = 0.0
    /// The frames drawn are SDR made HDR.
    var converting = false
    var active: Bool { upscaling || smoothing || converting }
}

private protocol EnhancementEngine: AnyObject, Sendable {
    func setOutput(_ output: AVPlayerItemVideoOutput?)
    func setOptions(_ options: VideoEnhancementOptions)
    func setTimebaseReady(_ ready: Bool)
    func discontinuity()
}

/// Notification tokens that unregister when their owner goes away.
private final class EnhancementObserverBag {
    var tokens: [NSObjectProtocol] = []
    deinit { tokens.forEach { NotificationCenter.default.removeObserver($0) } }
}

/// One per playback session: follows the player's item and owns the layer the surfaces show.
@MainActor @Observable final class VideoEnhancer {
    /// What is on screen now: processed frames drawn over AVKit's picture.
    private(set) var status = VideoEnhancementStatus()
    /// A line for logs and QA: the processors running, frame counts and timing.
    private(set) var summary = "off"
    @ObservationIgnored let layer = AVSampleBufferDisplayLayer()
    @ObservationIgnored private weak var player: AVPlayer?
    @ObservationIgnored private weak var surface: EnhancedVideoSurface.SurfaceView?
    @ObservationIgnored private var engine: (any EnhancementEngine)?
    @ObservationIgnored private var item: AVPlayerItem?
    @ObservationIgnored private var output: AVPlayerItemVideoOutput?
    @ObservationIgnored private var inspectedItem: AVPlayerItem?
    @ObservationIgnored private var inspectingHDR: Task<Void, Never>?
    @ObservationIgnored private var sourceHDR: Bool?
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var externalObservation: NSKeyValueObservation?
    @ObservationIgnored private let settingObservers = EnhancementObserverBag()
    /// The settings `refresh` reads, as last seen: defaults change for many other reasons while
    /// playing (history, skip marks), and only these should wake it.
    @ObservationIgnored private var settingsSnapshot: String?
    /// The slow check for what posts no notification (below); nil while every switch is off.
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var jumpObserver: NSObjectProtocol?
    @ObservationIgnored private var options = VideoEnhancementOptions()
    @ObservationIgnored private var displaySize = CGSize.zero
    /// The frames' format, for asking the TV for a display mode.
    @ObservationIgnored private var format: CMFormatDescription?
    @ObservationIgnored private var announced: String?
    @ObservationIgnored private var displayState = ""
    /// Called when what the screen should do changes: smoothing, its rate, or the first known format.
    @ObservationIgnored var onDisplayChange: (() -> Void)?
    /// True while Picture in Picture owns the video: the floating window shows AVPlayer's own layer, so the
    /// enhancement surface steps aside instead of drawing a second picture or running ML frames off screen (#2318, #1847).
    @ObservationIgnored var suspended = false { didSet { if suspended != oldValue { refresh() } } }

    /// The rate converted frames ask the screen for, fixed once known: the measured rate wobbles in its last digits,
    /// and every change would switch the TV's mode again.
    @ObservationIgnored private var convertedRate: Double?

    /// Smoothed frames need the screen at `rate`, and frames made HDR need an HDR mode at the video's own rate;
    /// nil when the screen should follow the video as usual.
    var displayRequest: (rate: Double, format: CMFormatDescription)? {
        guard let format else { return nil }
        if status.smoothing { return (options.outputRate, format) }
        if status.converting, let convertedRate, Self.isHLG(format) { return (convertedRate, format) }
        return nil
    }

    /// The common frame rate nearest a measured one.
    static func displayRate(source: Double) -> Double {
        let rates = [24000 / 1001.0, 24, 25, 30000 / 1001.0, 30, 50, 60000 / 1001.0, 60]
        return rates.min { abs($0 - source) < abs($1 - source) } ?? 60
    }

    /// Inspect the source track as well as output pixels: an 8-bit video output may already be tone mapped.
    static func containsHDRVideo(_ asset: AVAsset) async throws -> Bool {
        let advertised = try await asset.loadTracks(withMediaCharacteristic: .containsHDRVideo)
        if !advertised.isEmpty { return true }
        // A source may carry PQ or HLG format tags without advertising the HDR track characteristic.
        let tracks = try await asset.loadTracks(withMediaType: .video)
        for track in tracks {
            for format in try await track.load(.formatDescriptions) {
                let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
                if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String
                    || transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { return true }
            }
        }
        return false
    }

    static func isHLG(_ format: CMFormatDescription) -> Bool {
        let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        return transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String
    }

    /// The grid for smoothed frames. 25 fps doubles to 50 when the TV follows the video's rate (Match Frame
    /// Rate), so every new frame sits exactly halfway; otherwise 60 Hz (59.94 for the 1000/1001 rates), where
    /// 24 and 25 fps need uneven in-between positions.
    static func outputRate(source: Double, matching: Bool) -> Double {
        if matching, abs(source - 25) < 0.3 { return 50 }
        if abs(source - 30000 / 1001) < 0.02 || abs(source - 24000 / 1001) < 0.02 { return 60000 / 1001 }
        return 60
    }

    init(player: AVPlayer) {
        self.player = player
        layer.videoGravity = .resizeAspect
        layer.isHidden = true
        layer.backgroundColor = nil
        guard VideoEnhancement.supported else { return }
        #if !targetEnvironment(simulator)
        if #available(macOS 26, iOS 26, tvOS 26, *) {
            engine = EnhancementPipeline(renderer: layer.sampleBufferRenderer) { [weak self] status, summary, note, format in
                Task { @MainActor [weak self] in self?.apply(status, summary: summary, note: note, format: format) }
            }
        }
        #endif
        itemObservation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        externalObservation = player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        // The switches and the strength are settings: their change is posted, so a choice applies
        // at once without asking four times a second. Low Power Mode posts too.
        settingObservers.tokens.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.settingsChanged() }
        })
        #if !os(tvOS)
        settingObservers.tokens.append(NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        })
        #endif
        settingsSnapshot = Self.settingsSnapshot()
        refresh()
    }

    private static func settingsSnapshot() -> String {
        let defaults = UserDefaults.standard
        return [VideoEnhancement.upscaleKey, VideoEnhancement.smoothKey, VideoEnhancement.hdrKey]
            .map { defaults.bool(forKey: $0) ? "1" : "0" }.joined()
            + "|" + (defaults.string(forKey: HDRStrength.key) ?? "")
            + "|" + (defaults.bool(forKey: "qaEnhanceHUD") ? "1" : "0")
    }

    private func settingsChanged() {
        let snapshot = Self.settingsSnapshot()
        guard snapshot != settingsSnapshot else { return }
        settingsSnapshot = snapshot
        refresh()
    }

    /// What no notification covers — the item's timebase arriving, an HDR screen being connected,
    /// the TV's display matching, an upscaler model finishing its download — is checked slowly,
    /// and only while a switch is on: with every switch off there is nothing to start, so no
    /// timer runs at all (the settings notification above wakes this when one is turned on).
    /// Until the item's clock exists and the picture is in a window, the check stays quick, or enhancement would start
    /// up to two seconds late with every video.
    private var starting: Bool {
        (item != nil && layer.controlTimebase == nil) || (player?.currentItem != nil && surface?.window == nil)
    }

    private func schedulePoll() {
        let defaults = UserDefaults.standard
        let wanted = defaults.bool(forKey: VideoEnhancement.upscaleKey)
            || defaults.bool(forKey: VideoEnhancement.smoothKey)
            || defaults.bool(forKey: VideoEnhancement.hdrKey)
        guard wanted else { pollTask?.cancel(); pollTask = nil; return }
        guard pollTask == nil else { return }
        // (No strong reference across the sleep, or the session would never be released.)
        pollTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                try? await Task.sleep(for: self?.starting == true ? .milliseconds(250) : .seconds(2))
                if Task.isCancelled { return }
                self?.refresh()
            }
        }
    }

    func setSurface(_ surface: EnhancedVideoSurface.SurfaceView) {
        self.surface = surface
        refresh()
    }

    /// The actual player window can be on an SDR screen even when another connected screen supports HDR.
    private var displaysHDR: Bool {
        #if os(macOS)
        return (surface?.window?.screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 1
        #elseif os(tvOS)
        // A TV in SDR mode must be allowed to request its HDR mode through display criteria.
        return surface?.window != nil && AVPlayer.eligibleForHDRPlayback
        #else
        guard let screen = surface?.window?.screen else { return false }
        if #available(iOS 16, *) { return screen.potentialEDRHeadroom > 1 }
        return false
        #endif
    }

    /// The surface's size in pixels, which decides how much to upscale.
    func setDisplaySize(_ size: CGSize) {
        guard size != displaySize else { return }
        displaySize = size
        refresh()
    }

    private func refresh() {
        guard let engine, let player else { return }
        defer { schedulePoll() }
        if inspectedItem !== player.currentItem {
            inspectingHDR?.cancel()
            inspectedItem = player.currentItem
            sourceHDR = nil
            if let inspectedItem {
                inspectingHDR = Task { [weak self] in
                    let hdr = try? await Self.containsHDRVideo(inspectedItem.asset)
                    guard !Task.isCancelled, let self, self.inspectedItem === inspectedItem else { return }
                    self.sourceHDR = hdr
                    self.refresh()
                }
            }
        }
        let defaults = UserDefaults.standard
        // A kind found unusable during this run is off from then on: no frames pulled for it, no output on the item.
        let upscaling = defaults.bool(forKey: VideoEnhancement.upscaleKey) ? upscalerOptions : (false, .apple, [])
        var next = VideoEnhancementOptions(upscale: upscaling.upscale, upscaler: upscaling.upscaler, chains: upscaling.chains,
                                           smooth: VideoEnhancement.canSmooth && defaults.bool(forKey: VideoEnhancement.smoothKey)
                                               && VideoEnhancement.usable(.smooth),
                                           target: displaySize)
        // Read on every refresh: HDR only while the screen showing the picture takes it. The switch first: asking
        // AVPlayer whether the display takes HDR costs milliseconds on the main thread, four times a second.
        next.hdr = defaults.bool(forKey: VideoEnhancement.hdrKey) && sourceHDR == false && displaysHDR
            && VideoEnhancement.canConvertHDR
        if next.hdr { next.hdrStrength = HDRStrength.stored(defaults.string(forKey: HDRStrength.key)) }
        // Keep native HDR on AVKit even if its 8-bit video output loses the original transfer metadata.
        if sourceHDR == true { next.upscale = false; next.smooth = false }
        if !allowed(player) { next.upscale = false; next.smooth = false; next.hdr = false }
        #if DEBUG
        next.mark = defaults.bool(forKey: "qaEnhanceHUD")
        #endif
        let current = (next.upscale || next.smooth || next.hdr) ? player.currentItem : nil
        if current !== item || (current != nil && output == nil) {
            if let item, let output { item.keepingPlace { item.remove(output) } }
            if let jumpObserver { NotificationCenter.default.removeObserver(jumpObserver) }
            jumpObserver = nil
            item = current; output = nil
            // Asked again at the quick pace: the last wait may have a while to go.
            pollTask?.cancel(); pollTask = nil
            layer.controlTimebase = nil
            engine.setTimebaseReady(false)
            if let current {
                let made = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
                    kCVPixelBufferMetalCompatibilityKey as String: true])
                current.keepingPlace { current.add(made) }
                output = made
                jumpObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: current, queue: .main) { [weak engine] _ in
                    engine?.discontinuity()
                }
            }
            engine.setOutput(output)
        }
        // Frames wait for their time on the item's own clock; until it exists they would show at once.
        if let item, layer.controlTimebase == nil, let timebase = item.timebase {
            layer.controlTimebase = timebase
            engine.setTimebaseReady(true)
        }
        #if os(tvOS)
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first }.first
        let matching = window?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? false
        displayState = window == nil ? "no window" : "match \(matching) switching \(window!.avDisplayManager.isDisplayModeSwitchInProgress)"
        #else
        let matching = false
        #endif
        next.outputRate = Self.outputRate(source: status.sourceRate, matching: matching)
        if next != options {
            options = next
            engine.setOptions(next)
        }
        announceDisplay()
    }

    /// The upscaler Settings chose and the model chains of it already on the device. Until Anime4K's or Waifu2x's
    /// models are downloaded (asked for here, once per run), Apple's scaler upscales where it can.
    private var upscalerOptions: (upscale: Bool, upscaler: VideoUpscaler, chains: [[URL]]) {
        let apple = VideoEnhancement.canUpscaleWithApple && VideoEnhancement.usable(.scale)
        let chosen = VideoUpscaler.current
        guard chosen != .apple else { return (apple, .apple, []) }
        let chains = chosen.chains.compactMap { ids -> [URL]? in
            let files = ids.compactMap(AIUpscaleModels.installed)
            return files.count == ids.count ? files : nil
        }
        if chains.count < chosen.chains.count { VideoUpscaler.download(chosen) }
        if chains.isEmpty { return (apple, .apple, []) }
        return (true, chosen, chains)
    }

    private func announceDisplay() {
        if !status.converting { convertedRate = nil }
        else if convertedRate == nil, status.sourceRate > 0 { convertedRate = Self.displayRate(source: status.sourceRate) }
        let key = displayRequest.map { "\($0.rate) \(Self.isHLG($0.format) ? "hlg" : "sdr")" }
        guard key != announced else { return }
        announced = key
        onDisplayChange?()
    }

    /// Not while AirPlay shows the video elsewhere or the device is saving power. Until 12-04 also not once the device
    /// got warm (#1428, #1384); see below.
    private func allowed(_ player: AVPlayer) -> Bool {
        if suspended || player.isExternalPlaybackActive { return false }
        // Not stopped for heat: these are only on when chosen, and a choice made in the player was undone without a word
        // the moment an iPhone read "fair" (charging was enough), so Anime4K never started. The system slows a hot device
        // down itself. Low Power Mode is a choice too, and it wins.
        #if !os(tvOS)
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return false }
        #endif
        return true
    }

    private func apply(_ status: VideoEnhancementStatus, summary: String, note: String?, format: VideoFormatBox?) {
        if let note { Diagnostics.shared.record(.info, "enhance", note) }
        self.format = format?.format
        defer { announceDisplay() }
        #if DEBUG
        let frame = layer.frame, host = layer.superlayer
        self.summary = summary + " · layer \(Int(frame.width))x\(Int(frame.height)) hidden \(layer.isHidden) hosted \(host != nil) timebase \(layer.controlTimebase != nil) · grid \(options.outputRate) \(displayState) request \(displayRequest.map { "\($0.rate)" } ?? "none")"
        #else
        self.summary = summary
        #endif
        guard status != self.status else { return }
        self.status = status
        layer.isHidden = !status.active
    }
}

#if os(tvOS)
/// In-between frames need the TV at 60 Hz, but AVKit's automatic display matching would switch it to the film's
/// own 24 Hz and drop them, and AVKit refuses to turn that off once playback has begun. So on an Apple TV that can
/// smooth, or with "Match Dynamic Range for HDR Only" on, the player applies the display criteria itself
/// (`DisplayModeRule`): the video's own, as AVKit would, or none for an SDR video with that setting (#3835), which
/// AVKit can't be told; and while smoothing, the rate of the frames drawn.
@MainActor final class DisplayCriteriaKeeper {
    private weak var controller: AVPlayerViewController?
    private weak var enhancer: VideoEnhancer?
    private var observation: NSKeyValueObservation?
    private var applying: Task<Void, Never>?
    /// The manager the criteria went to: the controller has left its window by the time it goes away (#2691).
    private var manager: AVDisplayManager?
    /// Gone with its player view: the enhancer's and the item's late news change nothing.
    private var closed = false
    private weak var player: AVPlayer?
    /// Watches a mode switch asked for while the item may already play (`resync`).
    private var switchWatch: Task<Void, Never>?

    init(controller: AVPlayerViewController, player: AVPlayer, enhancer: VideoEnhancer) {
        self.controller = controller
        self.enhancer = enhancer
        self.player = player
        controller.appliesPreferredDisplayCriteriaAutomatically = false
        observation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.apply() }
        }
        enhancer.onDisplayChange = { [weak self] in self?.apply() }
    }

    /// Back to the TV's own mode when the player goes away, as AVKit does after full-screen playback.
    func reset() {
        closed = true
        if DisplayCriteria.qa {
            Diagnostics.shared.record(.info, "player", "qa display keeper closed inWindow=\(controller?.view.window != nil) asked=\(manager != nil)")
        }
        applying?.cancel()
        switchWatch?.cancel(); switchWatch = nil
        observation = nil
        // Its own mode, on the manager it asked: one that a newer player view asked for since stays.
        if let asked = manager ?? controller?.view.window?.avDisplayManager { DisplayCriteria.withdraw(on: asked, by: self) }
        manager = nil
    }

    private func apply() {
        guard !closed else { return }
        #if os(tvOS)
        // The blank stand-in while mpv or AetherEngine plays (`MPVStandInItem`) says nothing about the video: the mode stays.
        if controller?.player?.currentItem is MPVStandInItem { return }
        #endif
        applying?.cancel()
        // Smoothing: the rate the frames are drawn at. Otherwise the video's own criteria, as AVKit would.
        let request = enhancer?.displayRequest
        let wanted = request.map { AVDisplayCriteria(refreshRate: Float($0.rate), formatDescription: $0.format) }
        let asset = request == nil ? controller?.player?.currentItem?.asset : nil
        applying = Task { [weak self] in
            var criteria = wanted
            if let asset {
                // With "Match Dynamic Range for HDR Only", an SDR picture leaves the TV in the mode chosen in Settings
                // (#3835): asking for its own criteria switched a TV kept in HDR to SDR and back, black each time.
                let hdrOnly = DisplayCriteria.hdrOnly
                let hdr = hdrOnly ? await DisplayCriteria.showsHDR(asset) : false
                guard !Task.isCancelled else { return }
                let choice = DisplayModeRule.choose(smoothing: false, sourceHDR: hdr, hdrOnly: hdrOnly)
                criteria = choice == .content ? try? await asset.load(.preferredDisplayCriteria) : nil
                if hdrOnly { Diagnostics.shared.record(.info, "player", "display criteria hdrOnly hdr=\(hdr) asked=\(criteria != nil)") }
            }
            // The HDR mode the player switched to before the item opened (`HDRDisplay`) stays until it stops.
            if criteria == nil, HDRDisplay.requested != nil { return }
            // The controller joins its window a moment after it is made.
            for _ in 0..<20 {
                guard !Task.isCancelled, let self, !self.closed else { return }
                if let manager = self.controller?.view.window?.avDisplayManager {
                    // A new window: the old one's request is taken back first.
                    if let old = self.manager, old !== manager { DisplayCriteria.withdraw(on: old, by: self) }
                    self.manager = manager
                    DisplayCriteria.prefer(criteria, on: manager, by: self)
                    if criteria != nil, self.switchWatch == nil { self.switchWatch = Task { [weak self] in await self?.resync(after: manager) } }
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// AVKit refuses a display mode switch once playback has begun; this player asks for it as the item opens, while the
    /// item may already play (a drive that keeps up plays at once). With Match Frame Rate on, the TV then changes to the
    /// video's 24, 25 or 50 Hz under a running sound clock, and on an Apple TV the sound stayed out of step with the
    /// picture for the rest of the episode (#3951). Once such a switch is over, the player goes back to the very spot
    /// it is at, which starts sound and picture together again. A switch over before playback began needs nothing.
    private func resync(after manager: AVDisplayManager) async {
        defer { switchWatch = nil }
        let start = ContinuousClock.now
        var began = false, whilePlaying = false
        while start.duration(to: .now) < .seconds(10) {
            guard !Task.isCancelled, !closed else { return }
            if manager.isDisplayModeSwitchInProgress {
                began = true
                if player?.timeControlStatus == .playing { whilePlaying = true }
            } else if began || start.duration(to: .now) > .milliseconds(1500) { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard began else { return }
        let took = Int(start.duration(to: .now) / .milliseconds(1))
        // Still opening or seeking (a resume): it starts after the switch, in step. Waits a moment for it to play on.
        for _ in 0..<20 where player?.timeControlStatus != .playing {
            guard !Task.isCancelled, !closed else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard whilePlaying, !Task.isCancelled, !closed, let player = self.player, let item = player.currentItem, item.status == .readyToPlay,
              player.timeControlStatus == .playing else {
            Diagnostics.shared.record(.info, "player", "display mode switched ms=\(took) whilePlaying=\(whilePlaying)")
            return
        }
        let at = player.currentTime()
        let done = await player.seek(to: at, toleranceBefore: .zero, toleranceAfter: .zero)
        Diagnostics.shared.record(.info, "player", "display mode switched ms=\(took) whilePlaying=true resynced=\(done) at=\(Int(at.seconds))s")
    }
}
#endif

extension AVPlayerItem {
    /// Adds or removes a video output without losing the place. AVPlayer rebuilds the item's picture for it, and some
    /// files (IMDb's trailers) then start over from 0, as long as nothing was sought in them (#6849). The jump comes
    /// 0.1–0.2 s later: going back to where it was takes one seek, which every other video is spared.
    @MainActor func keepingPlace(_ change: () -> Void) {
        let place = currentTime()
        guard status == .readyToPlay, place.seconds.isFinite, place.seconds > 1 else { return change() }
        let watch = PlaceWatch()
        watch.token = NotificationCenter.default.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, watch.token != nil, self.currentTime().seconds < 0.5 else { return }
                watch.end()
                Diagnostics.shared.record(.info, "player", "output change went back to the start, returning to \(Int(place.seconds))s")
                self.seek(to: place, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
            }
        }
        change()
        Task {
            try? await Task.sleep(for: .seconds(1))
            watch.end()
        }
    }

    @MainActor private final class PlaceWatch {
        var token: NSObjectProtocol?
        func end() {
            if let token { NotificationCenter.default.removeObserver(token) }
            token = nil
        }
    }
}

/// Where the enhanced picture is drawn: the session's layer, sized to the player's own picture.
struct EnhancedVideoSurface: View {
    let enhancer: VideoEnhancer
    var fills = false
    /// Stretched to the view's shape (the iPhone and iPad player's Stretch).
    var stretches = false
    /// Whether AVKit's picture runs under the safe areas, as it does on a screen of its own. At the top of an iPhone
    /// watch page it keeps to its frame, so the enhanced picture must too.
    var bleeds = true
    var body: some View {
        if VideoEnhancement.supported {
            // The same area as AVKit's own picture: inside the safe area (under the Mac's title bar) the fitted
            // picture came out smaller than AVKit's, and under the status bar above a watch page's player it came out
            // taller and higher; either way AVKit's picture showed around its edges.
            Host(enhancer: enhancer, gravity: stretches ? .resize : fills ? .resizeAspectFill : .resizeAspect).ignoresSafeArea(edges: bleeds ? .all : []).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    #if os(macOS)
    private struct Host: NSViewRepresentable {
        let enhancer: VideoEnhancer
        let gravity: AVLayerVideoGravity
        func makeNSView(context: Context) -> SurfaceView { SurfaceView(enhancer: enhancer) }
        func updateNSView(_ view: SurfaceView, context: Context) {
            enhancer.layer.videoGravity = gravity
        }
    }

    final class SurfaceView: NSView {
        private let enhancer: VideoEnhancer
        init(enhancer: VideoEnhancer) {
            self.enhancer = enhancer
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(enhancer.layer)
            enhancer.setSurface(self)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            place()
        }
        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            place()
        }
        private func place() {
            if enhancer.layer.superlayer !== layer { layer?.addSublayer(enhancer.layer) }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            enhancer.layer.frame = bounds
            CATransaction.commit()
            let scale = window?.backingScaleFactor ?? 2
            enhancer.setDisplaySize(CGSize(width: bounds.width * scale, height: bounds.height * scale))
        }
    }
    #else
    private struct Host: UIViewRepresentable {
        let enhancer: VideoEnhancer
        let gravity: AVLayerVideoGravity
        func makeUIView(context: Context) -> SurfaceView { SurfaceView(enhancer: enhancer) }
        func updateUIView(_ view: SurfaceView, context: Context) {
            enhancer.layer.videoGravity = gravity
        }
    }

    final class SurfaceView: UIView {
        private let enhancer: VideoEnhancer
        init(enhancer: VideoEnhancer) {
            self.enhancer = enhancer
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            layer.addSublayer(enhancer.layer)
            enhancer.setSurface(self)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layoutSubviews() {
            super.layoutSubviews()
            if enhancer.layer.superlayer !== layer { layer.addSublayer(enhancer.layer) }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            enhancer.layer.frame = bounds
            CATransaction.commit()
            let scale = traitCollection.displayScale
            enhancer.setDisplaySize(CGSize(width: bounds.width * scale, height: bounds.height * scale))
        }
    }
    #endif
}

#if !targetEnvironment(simulator)
/// The frame pipeline. Everything below runs on `queue`; session starts (which load ML models and can
/// take longer than a frame) run on `setup` so playback never waits for them.
@available(macOS 26, iOS 26, tvOS 26, *)
private final class EnhancementPipeline: EnhancementEngine, @unchecked Sendable {
    /// How far ahead of the clock frames are pulled, so processing finishes before they are due.
    private static let lookahead = 0.08

    private struct Frame {
        let buffer: CVPixelBuffer
        let time: CMTime
        /// A smaller copy for the interpolator, when the picture is bigger than it can keep up with.
        var work: CVPixelBuffer? = nil
        /// A frame of the video itself, not one made in between.
        var real = true
    }

    private let queue = DispatchQueue(label: "com.tvbox.video-enhancement", qos: .userInteractive)
    private let setup = DispatchQueue(label: "com.tvbox.video-enhancement.setup", qos: .userInitiated)
    private let renderer: AVSampleBufferVideoRenderer
    private let report: @Sendable (VideoEnhancementStatus, String, String?, VideoFormatBox?) -> Void

    private var timer: DispatchSourceTimer?
    private var output: AVPlayerItemVideoOutput?
    private var options = VideoEnhancementOptions()
    private var timebaseReady = false
    private var status = VideoEnhancementStatus()
    private var previous: Frame?
    /// Seconds between source frames.
    private var interval: Double?
    /// Whether the frames come too fast on screen to smooth, decided with hysteresis (#7224).
    private var rateGate = SmoothMotionGate()
    private var hdr = false
    private var scaler: Stage?
    private var interpolator: Stage?
    private var wanted: (scale: String?, smooth: String?) = (nil, nil)
    /// Anime4K or Waifu2x in place of Apple's scaler (`options.upscaler`), and the chain wanted now.
    private var aiScaler: AIScaler?
    private var wantedAI: String?
    private var starting: Set<String> = []
    /// Configurations that failed or ran too slowly, not tried again for this item.
    private var refused: Set<String> = []
    private var slow = 0
    /// The most pixels interpolated per frame. 1080p takes about 90 ms a frame on an M1 Pro against 15 ms
    /// for 720p, so bigger pictures are interpolated from a 720p copy; 540p when even that is too slow.
    private var workBudget = 1280 * 720
    /// What this device was too slow for in earlier videos of this run, shared by every player.
    private static let limits = OSAllocatedUnfairLock(initialState: SmoothingLimits())
    /// The picture size (in pixels) `limits` was last asked about, and whether it ruled smoothing out.
    private var limitedFor = 0
    private var smoothingRuledOut = false
    private var shrinker: VTPixelTransferSession?
    private var counts = (frames: 0, shown: 0, late: 0, failed: 0, busy: 0.0, lead: 0.0, cuts: 0)
    private var lastReport = 0.0
    /// Frames drawn per second over the last report, against the source's own rate.
    private var shownAtReport = 0
    private var drawnRate = 0.0
    private var lastFormat: CMVideoFormatDescription?
    /// Where the output grid starts: a source frame, so at 2x every other drawn frame is an original.
    private var gridOrigin = 0.0
    private var changeMax = (histogram: 0.0, difference: 0.0)
    /// QA (with `mark`): new pictures the layer actually showed per second, read back from the marker, and how
    /// far each in-between frame is from its two neighbours (a copy of either would read 0).
    private var probe = (slot: -1, changes: 0, since: 0.0, rate: 0.0)
    private var distance = (previous: 0.0, current: 0.0, between: 0.0, count: 0)
    private var brightness = (previous: 0.0, middle: 0.0, current: 0.0, range: "")
    private var inspection: (CVPixelBuffer, CVPixelBuffer, CVPixelBuffer)?
    /// Frames wait here and are handed to the layer one at a time, as each falls due, marked to display at
    /// once: given them ahead of time with their timestamps, the layer showed only about 25 of 60 a second.
    private let presenter = DispatchQueue(label: "com.tvbox.video-enhancement.present", qos: .userInteractive)
    private let pendingLock = NSLock()
    private var pending: [(sample: CMSampleBuffer, real: Bool)] = []
    /// Paused on an in-between frame, the picture would stay on it; the latest real frame replaces it.
    private var latestReal: CMSampleBuffer?
    private var showingReal = true
    /// A flush waiting for the main thread (true: it also clears the picture). Frames stay in `pending` until it ran.
    private var flushWaiting: Bool?
    private var presentTimer: DispatchSourceTimer?
    /// The marker is read on a queue of its own: `queue` is busy for most of each frame while processing.
    private let probeQueue = DispatchQueue(label: "com.tvbox.video-enhancement.probe", qos: .userInteractive)
    private var probeTimer: DispatchSourceTimer?

    /// Keeps still parts of in-between frames (subtitles, logos, background) at the video's own sharpness.
    private var stillRegions: StillRegions?
    /// Makes SDR frames HLG HDR; nil until its shader is compiled, or where it can't be.
    private var converter: HDRConverter?
    /// Conversions that failed in a row, and whether this item gave up on converting (too slow or failing).
    private var convertFailures = 0
    private var convertRuledOut = false
    /// Converted frames are what the layer shows: a conversion that fails for a frame or two holds the last
    /// converted picture instead of flipping the layer off and on, which read as the picture flickering between
    /// SDR and HDR (#11260). Only the run of failures that rules converting out lets the layer go.
    private var convertingShown = false
    /// Seconds spent per step since the item started (QA).
    private var timing = (shrink: 0.0, interpolate: 0.0, compose: 0.0, scale: 0.0, convert: 0.0)

    init(renderer: AVSampleBufferVideoRenderer, report: @escaping @Sendable (VideoEnhancementStatus, String, String?, VideoFormatBox?) -> Void) {
        self.renderer = renderer
        self.report = report
        // Compiling the shader takes a moment: off the frame queue.
        setup.async { [weak self] in
            let regions = StillRegions()
            let converter = HDRConverter()
            self?.queue.async { [weak self] in self?.stillRegions = regions; self?.converter = converter }
        }
    }

    deinit { timer?.cancel(); probeTimer?.cancel(); presentTimer?.cancel() }

    /// The layer's flush commits a Core Animation transaction, which lays out the views around the layer. Off the main
    /// thread UIKit throws "Modifications to the layout engine must not be performed from a background thread" (tvOS 26,
    /// flushing a renderer that needed it to resume decoding), so it runs there: once, however often it was asked meanwhile.
    private func flush(removingImage: Bool = false) {
        pendingLock.lock()
        pending.removeAll(); latestReal = nil; showingReal = true
        let waiting = flushWaiting != nil
        flushWaiting = (flushWaiting ?? false) || removingImage
        pendingLock.unlock()
        guard !waiting else { return }
        DispatchQueue.main.async { [weak self] in self?.flushWaitingFlush() }
    }

    /// On the main thread. Nothing reached the layer since the flush was asked for, so one flush does, unless clearing the
    /// picture was asked for while a plain one ran.
    private func flushWaitingFlush() {
        var cleared: Bool?
        while true {
            pendingLock.lock()
            let removing = flushWaiting ?? false
            if let cleared, cleared || !removing { flushWaiting = nil; pendingLock.unlock(); return }
            pendingLock.unlock()
            if removing { renderer.flush(removingDisplayedImage: true, completionHandler: nil) } else { renderer.flush() }
            cleared = removing
        }
    }

    /// Every 2 ms: the newest frame whose time has come (a few ms early, for the next refresh) goes to the layer.
    private func present() {
        let due = CMTimebaseGetTime(renderer.timebase).seconds + 0.004
        let paused = CMTimebaseGetRate(renderer.timebase) == 0
        pendingLock.lock()
        // Frames for after a flush wait for it, or it would take them off the layer too.
        guard flushWaiting == nil else { return pendingLock.unlock() }
        var ready: (sample: CMSampleBuffer, real: Bool)?
        var skipped = 0
        while let first = pending.first, CMSampleBufferGetPresentationTimeStamp(first.sample).seconds <= due {
            if ready != nil { skipped += 1 }
            ready = pending.removeFirst()
            if ready?.real == true { latestReal = ready?.sample }
        }
        if let ready { showingReal = ready.real }
        // Paused on an in-between frame: show the real one it came from instead (sharper, and what AVKit would show).
        var still: CMSampleBuffer?
        if ready == nil, paused, !showingReal, let latestReal { still = latestReal; showingReal = true }
        pendingLock.unlock()
        if skipped > 0 { queue.async { [self] in counts.late += skipped } }
        if let ready { renderer.enqueue(ready.sample) }
        if let still { renderer.enqueue(still) }
    }

    func setOutput(_ output: AVPlayerItemVideoOutput?) {
        queue.async { [self] in
            self.output = output
            timebaseReady = false
            previous = nil; interval = nil; lastFormat = nil; hdr = false; slow = 0; workBudget = 1280 * 720
            rateGate = SmoothMotionGate()
            limitedFor = 0; smoothingRuledOut = false
            scaler = nil; interpolator = nil; aiScaler = nil; wantedAI = nil; refused = []
            convertFailures = 0; convertRuledOut = false; convertingShown = false
            counts = (0, 0, 0, 0, 0, 0, 0); timing = (0, 0, 0, 0, 0)
            flush(removingImage: true)
            update(VideoEnhancementStatus())
            if output == nil { presentTimer?.cancel(); presentTimer = nil }
            else if presentTimer == nil {
                let timer = DispatchSource.makeTimerSource(queue: presenter)
                timer.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .microseconds(500))
                timer.setEventHandler { [weak self] in self?.present() }
                timer.resume()
                presentTimer = timer
            }
            if output == nil { timer?.cancel(); timer = nil }
            else if timer == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .milliseconds(1))
                timer.setEventHandler { [weak self] in self?.tick() }
                timer.resume()
                self.timer = timer
            }
        }
    }

    func setOptions(_ options: VideoEnhancementOptions) {
        queue.async { [self] in
            let old = self.options
            self.options = options
            // Another choice of what runs: Smooth Motion dropped as too slow beside Anime4K gets a fresh try once that is
            // off, instead of staying off for the rest of the video while its menu still showed it on.
            if (old.upscale, old.upscaler, old.chains, old.smooth, old.hdr) != (options.upscale, options.upscaler, options.chains, options.smooth, options.hdr) {
                refused = refused.filter { !$0.hasPrefix("smooth ") }
                slow = 0; limitedFor = 0
            }
        }
    }

    func setTimebaseReady(_ ready: Bool) {
        queue.async { [self] in timebaseReady = ready }
    }

    /// A seek: frames already queued belong to the old position, and the next one has no neighbour.
    func discontinuity() {
        queue.async { [self] in
            previous = nil
            flush()
        }
    }

    // MARK: Frames

    private func tick() {
        guard let output else { return }
        if options.mark, probeTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: probeQueue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(3), leeway: .microseconds(500))
            timer.setEventHandler { [weak self] in self?.sampleDisplayed() }
            timer.resume()
            probeTimer = timer
        }
        if renderer.requiresFlushToResumeDecoding || renderer.status == .failed { flush() }
        let now = CACurrentMediaTime()
        let ahead = output.itemTime(forHostTime: now + Self.lookahead)
        guard ahead.isValid, output.hasNewPixelBuffer(forItemTime: ahead) else { return }
        let pulled = output.pixelBufferAndDisplayTime(forItemTime: ahead)
        guard let readOnly = pulled.pixelBuffer, pulled.itemTimeForDisplay.isValid else { return }
        // The processors take a CVPixelBuffer; this one is only read, by them and by the layer.
        nonisolated(unsafe) var pixels: CVPixelBuffer?
        readOnly.withUnsafeBuffer { pixels = $0 }
        guard let buffer = pixels else { return }
        handle(Frame(buffer: buffer, time: pulled.itemTimeForDisplay), output: output)
    }

    private func handle(_ frame: Frame, output: AVPlayerItemVideoOutput) {
        guard options.upscale || options.smooth || options.hdr else { return update(VideoEnhancementStatus()) }
        if Self.isHDR(frame.buffer) {
            // Processing is 8-bit SDR; HDR keeps AVKit's own picture and the TV's HDR mode (and needs no converting).
            let entered = !hdr
            hdr = true
            convertingShown = false
            previous = nil; interval = nil; lastFormat = nil
            update(VideoEnhancementStatus(), note: entered ? "hdr source, left to AVKit" : nil)
            return
        }
        if hdr { hdr = false; previous = nil; interval = nil; lastFormat = nil }
        counts.frames += 1
        let width = CVPixelBufferGetWidth(frame.buffer), height = CVPixelBufferGetHeight(frame.buffer)
        if let last = previous {
            let gap = frame.time.seconds - last.time.seconds
            if gap <= 0 || gap > 0.25 || CVPixelBufferGetWidth(last.buffer) != width || CVPixelBufferGetHeight(last.buffer) != height {
                previous = nil
                if gap <= 0 { flush() }
            } else if let known = interval, abs(gap - known) < known * 0.2 {
                interval = known * 0.9 + gap * 0.1
            } else {
                interval = gap
            }
        }
        if width * height != limitedFor {
            // A size this device couldn't keep up with a moment ago starts where that video ended up,
            // not with the same seconds of dropped frames (#866).
            limitedFor = width * height
            let known = Self.limits.withLock { $0.budget(pixels: width * height, now: CACurrentMediaTime()) }
            smoothingRuledOut = known == nil
            if let known { workBudget = min(workBudget, known) }
            else if options.smooth { note("smooth \(width)x\(height) skipped: too slow on this device earlier") }
        }
        rateGate.update(shownInterval: shownInterval, now: CACurrentMediaTime())
        let work = workSize(width: width, height: height)
        prepare(width: width, height: height, work: work, format: CVPixelBufferGetPixelFormatType(frame.buffer))
        if previous == nil { gridOrigin = frame.time.seconds }

        let started = CACurrentMediaTime()
        var current = frame
        // The interpolator works from a copy of a picture it can't take as it is: a big one is interpolated from a
        // smaller copy (only the in-between frames are drawn at that size), and one laid out otherwise than it asks
        // from a copy laid out its way (#2781).
        let copies = interpolator.map { !$0.takes(frame.buffer) } ?? false
        let shrinking = CACurrentMediaTime()
        if copies, let interpolator { current.work = interpolator.copy(frame.buffer) }
        timing.shrink += CACurrentMediaTime() - shrinking
        var frames = [current]
        let smoothing = interpolator != nil && smoothable
        if smoothing, let interpolator, let last = previous, !copies || (last.work != nil && current.work != nil) {
            // Across a cut the two frames show different shots, and morphing one into the other gives a
            // scrambled mix of both: hold each shot instead, as TVs do.
            let change = Self.sceneChange(last.work ?? last.buffer, current.work ?? current.buffer)
            let cut = change.cut
            if cut { counts.cuts += 1 }
            changeMax = (max(changeMax.histogram, change.histogram), max(changeMax.difference, change.difference))
            if let made = interpolate(from: last, to: current, with: interpolator, cut: cut) { frames = made }
            else { failed(interpolator) }
        }
        // The in-between frames' own share, which alone decides whether this device can smooth this size.
        let smoothSpent = CACurrentMediaTime() - started
        let upscaling = scaler != nil || aiScaler != nil
        // The one that takes this frame's size: a scaler made for the size before a change passes frames through.
        let upscaler: VideoUpscaler? = if let aiScaler, aiScaler.accepts(frame.buffer) { aiScaler.kind }
            else if let scaler, scaler.accepts(frame.buffer) { .apple } else { nil }
        if let aiScaler {
            let began = CACurrentMediaTime()
            frames = frames.map { source in
                guard aiScaler.accepts(source.buffer) else { return source }
                if let scaled = aiScaler.scale(source.buffer) { return Frame(buffer: scaled, time: source.time, real: source.real) }
                failed(aiScaler)
                return source
            }
            timing.scale += CACurrentMediaTime() - began
        }
        if let scaler {
            frames = frames.map { source in
                guard scaler.accepts(source.buffer) else { return source }
                if let scaled = scale(source, with: scaler) { return scaled }
                failed(scaler)
                return source
            }
        }
        // Last, on the frames as drawn: the processors take 8-bit SDR, and converting is cheapest done once per frame shown.
        var converting = false
        var held = false
        // Upscaled by Anime4K or Waifu2x, frames are BGRA, which the converter doesn't take.
        if options.hdr, !convertRuledOut, aiScaler == nil, let converter {
            let converted = CACurrentMediaTime()
            if let made = converter.convert(frames.map(\.buffer), strength: options.hdrStrength) {
                frames = zip(frames, made).map { Frame(buffer: $1, time: $0.time, real: $0.real) }
                converting = true
                convertingShown = true
                convertFailures = 0
            } else {
                convertFailures += 1
                if convertFailures >= 30 {
                    convertRuledOut = true
                    convertingShown = false
                    note("sdr to hdr failed \(convertFailures) frames in a row (\(Self.fourCC(frame.buffer))), dropped")
                } else if convertingShown, convertFailures <= 8 {
                    // Hold the converted picture: this frame goes undrawn rather than the layer flipping to the
                    // SDR picture under it and back (#11260).
                    converting = true
                    held = true
                }
            }
            timing.convert += CACurrentMediaTime() - converted
        }
        if !options.hdr { convertingShown = false }
        let spent = CACurrentMediaTime() - started
        counts.busy += spent
        if counts.frames % 15 == 0 { inspect() } else { inspection = nil }
        previous = current
        let next = VideoEnhancementStatus(upscaling: upscaling, upscaler: upscaler, smoothing: smoothing, sourceRate: interval.map { (100 / $0).rounded() / 100 } ?? 0,
                                          converting: converting)
        if next.active, !held, timebaseReady {
            enqueue(frames, now: output.itemTime(forHostTime: CACurrentMediaTime()).seconds, upscaling: upscaling)
        }
        // Report the format just queued, so HDR mode changes never use the previous SDR format.
        update(next)
        budget(spent, smoothing: smoothSpent)
    }

    /// Whether the source is slow enough to gain from in-between frames (24–30 fps, up to 47).
    private var smoothable: Bool {
        guard let interval, rateGate.tooFast == false else { return false }
        return interval < 1 / 18.0
    }

    /// Seconds between source frames on screen: played faster, they come closer together, and 30 fps at 2x already
    /// fills a 60 Hz screen. Above 2x the frame times read from the output also jump between one and three frames
    /// apart, so the media interval alone switched smoothing on and off many times a second and the picture
    /// flashed between AVKit's and this layer's (#223).
    private var shownInterval: Double? {
        guard let interval else { return nil }
        let rate = CMTimebaseGetRate(renderer.timebase)
        return rate > 1 ? interval / rate : interval
    }

    private func enqueue(_ frames: [Frame], now: Double, upscaling: Bool) {
        for (index, frame) in frames.enumerated() {
            // A frame already past its turn would only flash; the last one still shows the newest picture.
            if frame.time.seconds < now - 1 / options.outputRate, index < frames.count - 1 { counts.late += 1; continue }
            // isReadyForMoreMediaData is advice for a source that could run ahead; frames here arrive at
            // playback speed, at most a few dozen milliseconds early, so the queue stays short.
            var buffer = frame.buffer
            // The marker is drawn and read as 8-bit luma: converted frames go without it.
            if options.mark, CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange {
                // A source frame is shared with AVKit's own picture, so it is marked on a copy.
                if !upscaling, let copy = markCopy(buffer) { buffer = copy }
                if upscaling || buffer !== frame.buffer { Self.mark(buffer, index: counts.shown) }
            }
            do {
                let format = try CMVideoFormatDescription(imageBuffer: buffer)
                let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: frame.time, decodeTimeStamp: .invalid)
                let sample = try CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
                if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
                    attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
                }
                pendingLock.lock(); pending.append((sample, frame.real)); pendingLock.unlock()
                lastFormat = format
                counts.shown += 1
                counts.lead += frame.time.seconds - now
            } catch { counts.failed += 1 }
        }
    }

    /// QA only: a private copy of a frame to draw the marker on.
    private func markCopy(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
        if shrinker == nil {
            var session: VTPixelTransferSession?
            VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &session)
            shrinker = session
        }
        var copy: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), CVPixelBufferGetPixelFormatType(buffer),
                            [kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()] as CFDictionary, &copy)
        guard let shrinker, let copy, VTPixelTransferSessionTransferImage(shrinker, from: buffer, to: copy) == noErr else { return nil }
        CVBufferPropagateAttachments(buffer, copy)
        return copy
    }

    private func sampleDisplayed() {
        let now = CACurrentMediaTime()
        if let shown = renderer.displayedPixelBuffer(), let slot = Self.markSlot(shown), slot != probe.slot {
            probe.slot = slot; probe.changes += 1
        }
        if now - probe.since >= 1 {
            probe.rate = probe.since > 0 ? Double(probe.changes) / (now - probe.since) : 0
            probe.changes = 0; probe.since = now
        }
    }

    /// Which of the 60 marker positions the buffer shows, if any.
    private static func markSlot(_ buffer: CVPixelBuffer) -> Int? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let size = max(8, height / 24), step = (width - size) / 60
        let line = base + (height - size * 2 + size / 2) * row
        var x = 0
        while x + size <= width {
            if line[x] == 235, line[x + size - 1] == 235, line[x + size / 2] == 235 { return x / max(1, step) }
            x += 1
        }
        return nil
    }

    private static func meanLuma(_ buffer: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(buffer, .readOnly); defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let p = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self) else { return -1 }
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        var total = 0, count = 0
        for y in stride(from: 0, to: height, by: 6) { for x in stride(from: 0, to: width, by: 6) { total += Int(p[y * row + x]); count += 1 } }
        return Double(total) / Double(max(1, count))
    }

    private static func fourCC(_ buffer: CVPixelBuffer) -> String {
        let code = CVPixelBufferGetPixelFormatType(buffer)
        return String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }, encoding: .ascii) ?? "\(code)"
    }

    /// A scene change between two frames of the same size: their brightness histograms differ a lot, or the
    /// pictures differ a lot and the histograms clearly. A pan or fast motion moves the picture but keeps
    /// its histogram, so it is still interpolated. Reads about 15,000 luma samples.
    private static func sceneChange(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> (cut: Bool, histogram: Double, difference: Double) {
        guard CVPixelBufferGetWidth(a) == CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(a) == CVPixelBufferGetHeight(b) else { return (true, -1, -1) }
        CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let pa = CVPixelBufferGetBaseAddressOfPlane(a, 0)?.assumingMemoryBound(to: UInt8.self),
              let pb = CVPixelBufferGetBaseAddressOfPlane(b, 0)?.assumingMemoryBound(to: UInt8.self) else { return (false, -2, -2) }
        let ra = CVPixelBufferGetBytesPerRowOfPlane(a, 0), rb = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        let width = CVPixelBufferGetWidthOfPlane(a, 0), height = CVPixelBufferGetHeightOfPlane(a, 0)
        let step = max(4, Int((Double(width * height) / 15_000).squareRoot()))
        var ha = [Int](repeating: 0, count: 32), hb = [Int](repeating: 0, count: 32)
        var total = 0, count = 0
        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) {
                let va = Int(pa[y * ra + x]), vb = Int(pb[y * rb + x])
                ha[va >> 3] += 1; hb[vb >> 3] += 1
                total += abs(va - vb); count += 1
            }
        }
        guard count > 0 else { return (false, -3, -3) }
        let histogram = Double(zip(ha, hb).reduce(0) { $0 + abs($1.0 - $1.1) }) / Double(count)   // 0...2
        let difference = Double(total) / Double(count)
        return (histogram > 0.5 || (difference > 30 && histogram > 0.25), histogram, difference)
    }

    /// Mean luma difference on a sparse grid.
    private static func difference(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(a, .readOnly); CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(a, .readOnly); CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let pa = CVPixelBufferGetBaseAddressOfPlane(a, 0)?.assumingMemoryBound(to: UInt8.self),
              let pb = CVPixelBufferGetBaseAddressOfPlane(b, 0)?.assumingMemoryBound(to: UInt8.self) else { return -1 }
        let ra = CVPixelBufferGetBytesPerRowOfPlane(a, 0), rb = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        let width = min(CVPixelBufferGetWidthOfPlane(a, 0), CVPixelBufferGetWidthOfPlane(b, 0))
        let height = min(CVPixelBufferGetHeightOfPlane(a, 0), CVPixelBufferGetHeightOfPlane(b, 0))
        var total = 0, count = 0
        for y in stride(from: 0, to: height, by: 5) { for x in stride(from: 0, to: width, by: 5) {
            total += abs(Int(pa[y * ra + x]) - Int(pb[y * rb + x])); count += 1
        } }
        return count > 0 ? Double(total) / Double(count) : -1
    }

    private static func mark(_ buffer: CVPixelBuffer, index: Int) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return }
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let size = max(8, height / 24), slots = 60, step = (width - size) / slots
        let left = (index % slots) * step, top = height - size * 2
        for y in top..<(top + size) { memset(base + y * row + left, 235, size) }
    }

    /// The source frame's slots on the 60 Hz grid between the previous frame and this one, each the
    /// nearer source frame or an interpolated one: 30 fps gets one new frame between two, 24 fps
    /// alternates two and three.
    private func interpolate(from last: Frame, to frame: Frame, with stage: Stage, cut: Bool) -> [Frame]? {
        let start = last.time.seconds, end = frame.time.seconds, span = end - start
        var slots: [(time: CMTime, phase: Float)] = []
        let rate = options.outputRate, origin = gridOrigin
        var index = ((start - origin) * rate + 0.0005).rounded(.down) + 1
        while origin + index / rate <= end + 0.0005 {
            // The exact position: the processor takes any phase (it resolves about an eighth of a frame), and
            // rounding to quarters made 25 fps move in uneven steps on a 60 Hz screen.
            let raw = (origin + index / rate - start) / span
            let phase = Float(raw < 0.03 ? 0 : raw > 0.97 ? 1 : (raw * 1000).rounded() / 1000)
            slots.append((CMTime(seconds: origin + index / rate, preferredTimescale: 90_000), phase))
            index += 1
        }
        let phases = Array(Set(slots.map(\.phase).filter { $0 > 0 && $0 < 1 })).sorted()
        var made: [Float: CVPixelBuffer] = [:]
        if cut {
            return slots.map { Frame(buffer: $0.phase < 0.5 ? last.buffer : frame.buffer, time: $0.time) }
        }
        if !phases.isEmpty {
            guard let source = VTFrameProcessorFrame(buffer: frame.work ?? frame.buffer, presentationTimeStamp: frame.time),
                  let prior = VTFrameProcessorFrame(buffer: last.work ?? last.buffer, presentationTimeStamp: last.time) else { return nil }
            var buffers: [CVPixelBuffer] = [], destinations: [VTFrameProcessorFrame] = []
            for phase in phases {
                guard let buffer = stage.makeBuffer(),
                      let destination = VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: CMTime(seconds: start + Double(phase) * span, preferredTimescale: 90_000))
                else { return nil }
                buffers.append(buffer); destinations.append(destination)
            }
            guard let parameters = VTLowLatencyFrameInterpolationParameters(sourceFrame: source, previousFrame: prior, interpolationPhase: phases, destinationFrames: destinations),
                  timed(&timing.interpolate, { stage.run(parameters) }) else { return nil }
            // Made from a smaller copy, an in-between frame blurs subtitles and still detail (24 against 35 dB on
            // burned-in subtitles): where the two real frames agree, their own pixels are used instead.
            let composing = CACurrentMediaTime()
            #if DEBUG
            let still = UserDefaults.standard.bool(forKey: "qaNoStill") ? nil : stillRegions
            #else
            let still = stillRegions
            #endif
            let kept = still?.compose(previous: last.buffer, next: frame.buffer, made: buffers, phases: phases) ?? buffers
            timing.compose += CACurrentMediaTime() - composing
            for (phase, buffer) in zip(phases, kept) {
                CVBufferPropagateAttachments(frame.buffer, buffer)
                made[phase] = buffer
            }
            if options.mark, let middle = buffers.first {
                inspection = (last.work ?? last.buffer, middle, frame.work ?? frame.buffer)
            }
        }
        return slots.map { slot in
            let made = slot.phase <= 0 || slot.phase >= 1 ? nil : made[slot.phase]
            return Frame(buffer: made ?? (slot.phase < 0.5 ? last.buffer : frame.buffer), time: slot.time, real: made == nil)
        }
    }

    /// QA only, every 15th source frame and outside the time budget: how the in-between frame compares.
    private func inspect() {
        guard let (before, middle, after) = inspection else { return }
        inspection = nil
        distance.previous += Self.difference(middle, before); distance.current += Self.difference(middle, after)
        distance.between += Self.difference(before, after); distance.count += 1
        brightness = (Self.meanLuma(before), Self.meanLuma(middle), Self.meanLuma(after),
                      "\(Self.fourCC(before))/\(Self.fourCC(middle)) \((CVBufferCopyAttachments(middle, .shouldPropagate) as? [String: Any])?[kCVImageBufferYCbCrMatrixKey as String] as? String ?? "no-matrix")")
    }

    private func timed(_ total: inout Double, _ work: () -> Bool) -> Bool {
        let began = CACurrentMediaTime()
        defer { total += CACurrentMediaTime() - began }
        return work()
    }

    private func scale(_ frame: Frame, with stage: Stage) -> Frame? {
        guard let buffer = stage.makeBuffer(),
              let input = stage.takes(frame.buffer) ? frame.buffer : stage.copy(frame.buffer),
              let source = VTFrameProcessorFrame(buffer: input, presentationTimeStamp: frame.time),
              let destination = VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: frame.time),
              stage.run(VTLowLatencySuperResolutionScalerParameters(sourceFrame: source, destinationFrame: destination)) else { return nil }
        CVBufferPropagateAttachments(frame.buffer, buffer)
        return Frame(buffer: buffer, time: frame.time, real: frame.real)
    }

    // MARK: Processors

    /// Starts the processors this source needs and drops the ones it no longer does.
    private func prepare(width: Int, height: Int, work: (width: Int, height: Int), format: OSType) {
        let factor = options.upscale && options.upscaler == .apple ? Self.scaleFactor(width: width, height: height, target: options.target) : nil
        let ai = options.upscale && options.upscaler != .apple ? aiChoice(width: width, height: height) : nil
        wantedAI = ai?.key
        if aiScaler?.key != ai?.key { aiScaler = nil }
        if let ai, aiScaler == nil { startAI(ai.key, models: ai.models, width: width, height: height) }
        let scaleKey = factor.map { "scale \(width)x\(height) x\($0)" }
        // Not one frame gap but the gate decides, or one late frame at 2x rebuilt the interpolator (#7224); none until it has.
        let tooFast = rateGate.tooFast ?? true
        let smoothKey = options.smooth && !tooFast && !smoothingRuledOut && Self.interpolationFits(width: work.width, height: work.height)
            ? "smooth \(work.width)x\(work.height)\(work != (width, height) ? " from \(width)x\(height)" : "")" : nil
        wanted = (scaleKey, smoothKey)
        if scaler?.key != scaleKey { scaler = nil }
        if interpolator?.key != smoothKey { interpolator = nil }
        if let scaleKey, let factor, scaler == nil {
            start(scaleKey, kind: .scale) {
                let configuration = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: width, frameHeight: height, scaleFactor: factor)
                guard configuration.supportedPixelFormats.contains(format) else { throw StageError.format }
                return try Stage(key: scaleKey, kind: .scale, configuration: configuration, destination: configuration.destinationPixelBufferAttributes,
                                 source: (width, height), width: Int((Float(width) * factor).rounded()), height: Int((Float(height) * factor).rounded()),
                                 format: format)
            }
        }
        if let smoothKey, interpolator == nil {
            start(smoothKey, kind: .smooth) {
                // Two: exact phases come back at about an eighth of a frame either way, and three cost ~5 ms more a frame (M1 Pro).
                guard let configuration = VTLowLatencyFrameInterpolationConfiguration(frameWidth: work.width, frameHeight: work.height, numberOfInterpolatedFrames: 2)
                else { throw StageError.unsupported }
                guard configuration.supportedPixelFormats.contains(format) else { throw StageError.format }
                return try Stage(key: smoothKey, kind: .smooth, configuration: configuration, destination: configuration.destinationPixelBufferAttributes,
                                 source: work, width: work.width, height: work.height, format: format)
            }
        }
    }

    private func start(_ key: String, kind: EnhancementHealth.Kind, make: @escaping @Sendable () throws -> Stage) {
        guard !refused.contains(key), !starting.contains(key) else { return }
        // A size that failed its first frames before (this run or an earlier one) would load its model only to fail again.
        if VideoEnhancement.health.withLock({ $0.refused(key, kind: kind) }) {
            refused.insert(key)
            note("\(key) skipped: it failed at once on this device before")
            return
        }
        starting.insert(key)
        setup.async { [weak self] in
            let began = CACurrentMediaTime()
            let result = Result { try make() }
            let took = Int((CACurrentMediaTime() - began) * 1000)
            self?.queue.async { [weak self] in
                guard let self else { return }
                starting.remove(key)
                switch result {
                case .success(let stage):
                    if wanted.scale == key { scaler = stage }
                    else if wanted.smooth == key { interpolator = stage }
                    else { return }
                    note("\(key) started in \(took) ms")
                case .failure(let error):
                    refused.insert(key)
                    note("\(key) unavailable: \(Diagnostics.describe(error))")
                }
            }
        }
    }

    /// The model chain to upscale with: the first of `options.chains` that suits the picture and wasn't dropped for
    /// this video (too slow, failing), or nil when the picture needs no upscaling.
    private func aiChoice(width: Int, height: Int) -> (key: String, models: [URL])? {
        guard options.target.width > 0, options.target.height > 0, width > 0, height > 0 else { return nil }
        let need = min(options.target.width / CGFloat(width), options.target.height / CGFloat(height))
        guard need > 1.05 else { return nil }
        for models in options.chains {
            // Waifu2x is the heavier network: about 75 ms for a 720p frame on an M5 (tiles on the Neural Engine), so
            // past 540p it can't keep up with video anywhere, and bigger pictures go straight to Anime4K.
            if models.contains(where: { $0.pathExtension == "mlmodelc" }), width * height > 960 * 544 { continue }
            let key = models.map { $0.deletingPathExtension().lastPathComponent }.joined(separator: "+") + " \(width)x\(height) x2"
            if refused.contains(key) { continue }
            return (key, models)
        }
        return nil
    }

    private func startAI(_ key: String, models: [URL], width: Int, height: Int) {
        guard !starting.contains(key) else { return }
        starting.insert(key)
        setup.async { [weak self] in
            let began = CACurrentMediaTime()
            let result = Result { try AIScaler(key: key, models: models, width: width, height: height) }
            let took = Int((CACurrentMediaTime() - began) * 1000)
            self?.queue.async { [weak self] in
                guard let self else { return }
                starting.remove(key)
                switch result {
                case .success(let made):
                    guard wantedAI == key else { return }
                    aiScaler = made
                    note("\(key) started in \(took) ms")
                case .failure(let error):
                    refused.insert(key)
                    note("\(key) unavailable: \(Diagnostics.describe(error))")
                }
            }
        }
    }

    private func failed(_ stage: AIScaler) {
        counts.failed += 1
        stage.failures += 1
        guard stage.failures >= 10 else { return }
        refused.insert(stage.key)
        if aiScaler === stage { aiScaler = nil }
        note("\(stage.key) dropped after repeated failures (\(stage.successes) worked; \(stage.lastError ?? "no buffer"))")
    }

    /// A processor that keeps failing (some systems accept a size at start and then refuse every frame) is dropped.
    private func failed(_ stage: Stage) {
        counts.failed += 1
        stage.failures += 1
        guard stage.failures >= 10 else { return }
        refused.insert(stage.key)
        if scaler === stage { scaler = nil }
        if interpolator === stage { interpolator = nil }
        note("\(stage.key) dropped after repeated failures (\(stage.successes) worked; \(stage.lastError ?? "no buffer"))")
        // Failing from the start (more failures than frames through) is the device refusing this size, not a busy moment.
        guard stage.successes < stage.failures, VideoEnhancement.failedAtOnce(stage.key, kind: stage.kind) else { return }
        note("\(stage.kind.rawValue) failed at once at \(EnhancementHealth.limit) sizes: left off on this device until the system is updated")
    }

    /// When the work takes most of a frame's time, the device can't keep up: give up upscaling first, then smoothing.
    private func budget(_ spent: Double, smoothing: Double) {
        let allowance = (interval ?? 1 / 30.0) * 0.92
        slow = spent > allowance ? slow + 1 : max(0, slow - 1)
        guard slow > 45 else { return }
        slow = 0
        if let aiScaler {
            // The next chain (Waifu2x to Anime4K, Anime4K to its lighter network) takes over at the next frame.
            refused.insert(aiScaler.key); self.aiScaler = nil
            note("\(aiScaler.key) too slow (\(Int(spent * 1000)) ms a frame), dropped")
        } else if let scaler {
            refused.insert(scaler.key); self.scaler = nil
            note("\(scaler.key) too slow (\(Int(spent * 1000)) ms a frame), dropped")
        } else if interpolator == nil, status.converting {
            convertRuledOut = true
            note("sdr to hdr too slow (\(Int(spent * 1000)) ms a frame), dropped")
        } else if let interpolator {
            refused.insert(interpolator.key); self.interpolator = nil
            let times = "\(Int(spent * 1000)) ms a frame, \(Int(smoothing * 1000)) of them smoothing"
            // Remembered for this device (`SmoothingLimits`) only when the in-between frames alone ran over: the rest of the
            // frame's work is what was slow otherwise, and the next video shouldn't lose Smooth Motion for it.
            let alone = smoothing > allowance
            let pixels = limitedFor
            // A copy smaller than the picture helps only when the picture is bigger than 540p.
            if alone && workBudget > SmoothingLimits.reduced && pixels > SmoothingLimits.reduced {
                let tried = workBudget
                Self.limits.withLock { $0.tooSlow(pixels: pixels, budget: tried, now: CACurrentMediaTime()) }
                workBudget = SmoothingLimits.reduced
                note("\(interpolator.key) too slow (\(times)), trying 540p")
            } else {
                if alone { Self.limits.withLock { $0.tooSlow(pixels: pixels, budget: SmoothingLimits.reduced, now: CACurrentMediaTime()) } }
                note("\(interpolator.key) too slow (\(times)), dropped\(alone ? "" : " for this video")")
            }
        }
    }

    /// The size the interpolator works at: the picture itself, or a copy within `workBudget`.
    private func workSize(width: Int, height: Int) -> (width: Int, height: Int) {
        guard width * height > workBudget else { return (width, height) }
        let scale = (Double(workBudget) / Double(width * height)).squareRoot()
        return (Int(Double(width) * scale) / 16 * 16, Int(Double(height) * scale) / 2 * 2)
    }

    /// Upscale any picture drawn larger than it is, by the processor's factor nearest the gap. Below 1.5x the
    /// layer shrinks the result to fit and keeps the detail: 720p in a 1613-pixel-wide window (a 1x monitor)
    /// needs only 1.1x, and a 1.4x floor left it unprocessed.
    private static func scaleFactor(width: Int, height: Int, target: CGSize) -> Float? {
        guard target.width > 0, target.height > 0, width > 0, height > 0 else { return nil }
        let need = Float(min(target.width / CGFloat(width), target.height / CGFloat(height)))
        guard need > 1.05 else { return nil }
        let factors = VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: width, frameHeight: height).filter { $0 > 1 }.sorted()
        return factors.min { abs($0 - need) < abs($1 - need) }
    }

    /// OS 27 reports the interpolator's size limit. OS 26 has no query, and above 1280×720 its sessions
    /// start and then fail every frame (reported by other developers), so stay within that there.
    private static func interpolationFits(width: Int, height: Int) -> Bool {
        guard let limit = interpolationLimit else { return max(width, height) <= 1280 && width * height <= 1280 * 720 }
        return max(width, height) <= limit.side && width * height <= limit.pixels
    }

    /// The SDK marks the size query 27.0, but iOS 27.0 lacks its Swift wrappers: calling them jumped to address 0
    /// (crash report e8d4f2a2b133). The Objective-C methods are asked for by selector instead, once; 0 means unsupported.
    private static let interpolationLimit: (side: Int, pixels: Int)? = {
        guard #available(macOS 27, iOS 27, tvOS 27, *) else { return nil }
        let type = VTLowLatencyFrameInterpolationConfiguration.self
        guard type.responds(to: #selector(VTLowLatencyFrameInterpolationConfiguration.__maximumDimension(forSpatialScaleFactor:))),
              type.responds(to: #selector(VTLowLatencyFrameInterpolationConfiguration.__maximumPixelCount(forSpatialScaleFactor:)))
        else { return nil }
        return (type.__maximumDimension(forSpatialScaleFactor: 1), type.__maximumPixelCount(forSpatialScaleFactor: 1))
    }()

    private static func isHDR(_ buffer: CVPixelBuffer) -> Bool {
        let attachments = CVBufferCopyAttachments(buffer, .shouldPropagate) as? [String: Any]
        guard let transfer = attachments?[kCVImageBufferTransferFunctionKey as String] as? String else { return false }
        return transfer == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String || transfer == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String
    }

    // MARK: Reporting

    private func update(_ next: VideoEnhancementStatus, note: String? = nil) {
        let now = CACurrentMediaTime()
        guard next != status || note != nil || now - lastReport > 1 else { return }
        if next != status, !next.active { flush(removingImage: true) }
        if now - lastReport > 0.5 {
            drawnRate = lastReport > 0 ? Double(counts.shown - shownAtReport) / (now - lastReport) : 0
            shownAtReport = counts.shown
            lastReport = now
        }
        status = next
        report(next, summary, note, lastFormat.map(VideoFormatBox.init))
    }

    private func note(_ text: String) { update(status, note: text) }

    /// What the layer itself reports: its status, the frame it shows now, and its clock against the item's.
    private var rendererState: String {
        #if !DEBUG
        return ""
        #else
        var text = " · renderer \(renderer.status.rawValue)"
        if let error = renderer.error { text += " error \((error as NSError).code)" }
        if let shown = renderer.displayedPixelBuffer() { text += " showing \(CVPixelBufferGetWidth(shown))x\(CVPixelBufferGetHeight(shown))" }
        else { text += " showing nothing" }
        if let timebase = renderer.timebase as CMTimebase?, let output {
            let clock = CMTimebaseGetTime(timebase).seconds, item = output.itemTime(forHostTime: CACurrentMediaTime()).seconds
            text += String(format: " clock %.2f item %.2f rate %.1f", clock, item, CMTimebaseGetRate(timebase))
        }
        return text
        #endif
    }

    private var summary: String {
        let average = counts.frames > 0 ? counts.busy / Double(counts.frames) * 1000 : 0
        let parts = [scaler?.key, aiScaler?.key, interpolator?.key, status.converting ? "sdr to hdr" : nil, hdr ? "hdr" : nil].compactMap { $0 }
        return (parts.isEmpty ? "idle" : parts.joined(separator: ", "))
            + String(format: " · %.1f → %.1f fps", interval.map { 1 / $0 } ?? 0.0, drawnRate)
            + rendererState
            + (options.mark ? String(format: " · displayed %.1f fps · mid-prev %.1f mid-next %.1f prev-next %.1f", probe.rate,
                                     distance.previous / Double(max(1, distance.count)), distance.current / Double(max(1, distance.count)),
                                     distance.between / Double(max(1, distance.count)))
                           + String(format: " · luma prev %.1f mid %.1f next %.1f ", brightness.previous, brightness.middle, brightness.current) + brightness.range : "")
            + String(format: " · shrink %.1f interp %.1f compose %.1f scale %.1f convert %.1f ms", timing.shrink / Double(max(1, counts.frames)) * 1000,
                            timing.interpolate / Double(max(1, counts.frames)) * 1000, timing.compose / Double(max(1, counts.frames)) * 1000,
                            timing.scale / Double(max(1, counts.frames)) * 1000, timing.convert / Double(max(1, counts.frames)) * 1000)
            + String(format: " · in %d shown %d late %d failed %d cuts %d (max %.2f/%.0f) · %.1f ms, lead %.0f ms", counts.frames, counts.shown, counts.late,
                            counts.failed, counts.cuts, changeMax.histogram, changeMax.difference, average, counts.shown > 0 ? counts.lead / Double(counts.shown) * 1000 : 0.0)
    }
}

private enum StageError: Error { case unsupported, format, pool }

/// Where the two real frames around an in-between one agree (subtitles, logos, a still background), the nearer real
/// frame's own full-resolution pixels; where they differ, the in-between frame (made from a smaller copy for big
/// pictures). Two Metal passes: a half-resolution map of what moves, once per interval, then a blend per frame.
@available(macOS 26, iOS 26, tvOS 26, *)
private final class StillRegions: @unchecked Sendable {
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    // 1 where the two real frames differ (anything moving, with a margin), 0 where they agree.
    kernel void motion(texture2d<float, access::read> prev [[texture(0)]], texture2d<float, access::read> next [[texture(1)]],
                       texture2d<float, access::write> out [[texture(2)]], constant float &threshold [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
        int2 last = int2(prev.get_width(), prev.get_height()) - 1;
        float d = 0;
        for (int dy = -1; dy <= 1; dy++) for (int dx = -1; dx <= 1; dx++) {
            uint2 p = uint2(clamp(int2(gid) * 2 + int2(dx, dy) * 2, int2(0), last));
            d = max(d, abs(prev.read(p).r - next.read(p).r));
        }
        out.write(float4(smoothstep(threshold, threshold * 2.5, d)), gid);
    }
    kernel void compose(texture2d<float, access::read> prev [[texture(0)]], texture2d<float, access::read> next [[texture(1)]],
                        texture2d<float, access::sample> made [[texture(2)]], texture2d<float, access::sample> moving [[texture(3)]],
                        texture2d<float, access::write> out [[texture(4)]], constant float &phase [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
        uint2 size = uint2(out.get_width(), out.get_height());
        if (gid.x >= size.x || gid.y >= size.y) return;
        constexpr sampler linear(filter::linear, coord::normalized, address::clamp_to_edge);
        float2 uv = (float2(gid) + 0.5) / float2(size);
        float4 real = phase < 0.5 ? prev.read(gid) : next.read(gid);
        out.write(mix(real, made.sample(linear, uv), moving.sample(linear, uv).r), gid);
    }
    """
    /// Below this difference (0...1) a pixel counts as still: above compression noise, below real motion.
    private static let threshold: Float = 0.04

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let motion: MTLComputePipelineState
    private let blend: MTLComputePipelineState
    private let cache: CVMetalTextureCache
    private var pool: (width: Int, height: Int, pool: CVPixelBufferPool)?
    private var map: MTLTexture?

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shader, options: nil),
              let motion = library.makeFunction(name: "motion").flatMap({ try? device.makeComputePipelineState(function: $0) }),
              let blend = library.makeFunction(name: "compose").flatMap({ try? device.makeComputePipelineState(function: $0) }) else { return nil }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess, let cache else { return nil }
        self.device = device; self.queue = queue; self.motion = motion; self.blend = blend; self.cache = cache
    }

    /// All the in-between frames of one interval in a single GPU submission; nil when any of it fails.
    func compose(previous: CVPixelBuffer, next: CVPixelBuffer, made: [CVPixelBuffer], phases: [Float]) -> [CVPixelBuffer]? {
        let width = CVPixelBufferGetWidth(previous), height = CVPixelBufferGetHeight(previous)
        guard CVPixelBufferGetPlaneCount(previous) == 2, CVPixelBufferGetWidth(next) == width, CVPixelBufferGetHeight(next) == height,
              let map = motionMap(width: (width + 1) / 2, height: (height + 1) / 2),
              let commands = queue.makeCommandBuffer() else { return nil }
        var textures: [CVMetalTexture] = []   // kept until the GPU is done
        var planes: [[MTLTexture]] = []
        for plane in 0...1 {
            guard let prev = texture(previous, plane, &textures), let nextTexture = texture(next, plane, &textures) else { return nil }
            planes.append([prev, nextTexture])
        }
        guard let encoder = commands.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(motion)
        encoder.setTexture(planes[0][0], index: 0); encoder.setTexture(planes[0][1], index: 1); encoder.setTexture(map, index: 2)
        var threshold = Self.threshold
        encoder.setBytes(&threshold, length: MemoryLayout<Float>.size, index: 0)
        encoder.dispatchGrid(width: map.width, height: map.height)
        var outputs: [CVPixelBuffer] = []
        encoder.setComputePipelineState(blend)
        for (buffer, phase) in zip(made, phases) {
            guard CVPixelBufferGetPlaneCount(buffer) == 2,
                  let out = makeBuffer(width: width, height: height, format: CVPixelBufferGetPixelFormatType(previous)) else { encoder.endEncoding(); return nil }
            for plane in 0...1 {
                guard let madeTexture = texture(buffer, plane, &textures), let target = texture(out, plane, &textures) else { encoder.endEncoding(); return nil }
                for (index, item) in [planes[plane][0], planes[plane][1], madeTexture, map, target].enumerated() { encoder.setTexture(item, index: index) }
                var value = phase
                encoder.setBytes(&value, length: MemoryLayout<Float>.size, index: 0)
                encoder.dispatchGrid(width: target.width, height: target.height)
            }
            CVBufferPropagateAttachments(previous, out)
            outputs.append(out)
        }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        withExtendedLifetime(textures) {}
        return commands.status == .completed ? outputs : nil
    }

    private func motionMap(width: Int, height: Int) -> MTLTexture? {
        if let map, map.width == width, map.height == height { return map }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        map = device.makeTexture(descriptor: descriptor)
        return map
    }

    private func texture(_ buffer: CVPixelBuffer, _ plane: Int, _ keep: inout [CVMetalTexture]) -> MTLTexture? {
        var made: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, buffer, nil, plane == 0 ? .r8Unorm : .rg8Unorm,
                                                  CVPixelBufferGetWidthOfPlane(buffer, plane), CVPixelBufferGetHeightOfPlane(buffer, plane), plane, &made)
        guard let made, let texture = CVMetalTextureGetTexture(made) else { return nil }
        keep.append(made)
        return texture
    }

    private func makeBuffer(width: Int, height: Int, format: OSType) -> CVPixelBuffer? {
        if pool?.width != width || pool?.height != height {
            var made: CVPixelBufferPool?
            let attributes: [String: Any] = [kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                                             kCVPixelBufferPixelFormatTypeKey as String: format,
                                             kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
                                             kCVPixelBufferMetalCompatibilityKey as String: true]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &made)
            pool = made.map { (width, height, $0) }
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool.pool, &buffer)
        return buffer
    }
}

private extension MTLComputeCommandEncoder {
    /// A thread per point of a `width` x `height` grid, in whole 16x16 groups; each kernel returns early outside its
    /// texture. `dispatchThreads` would need non-uniform threadgroups, which the A8 and A10X in Apple TV HD and
    /// Apple TV 4K (1st generation) lack: there Metal throws "API is not supported" and the app quits.
    func dispatchGrid(width: Int, height: Int) {
        dispatchThreadgroups(MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1),
                             threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
    }
}

/// SDR frames made HLG HDR, so an HDR screen shows them with brighter highlights (#3494). One Metal pass per frame,
/// a thread per 2x2 block of pixels: 8-bit BT.709 (or 601) YCbCr in, decoded to display light with the SDR
/// reference display's 2.4 gamma, moved to BT.2020 primaries and lifted by an inverse tone map that keeps SDR
/// white near HDR reference white (BT.2408, 203 of 1,000 nits) and stretches only the brightest part of the picture
/// towards the peak, as far as the chosen `HDRStrength` says; then HLG encoded (BT.2100, with its 1.2 system gamma undone) into 10-bit BT.2020 YCbCr.
@available(macOS 26, iOS 26, tvOS 26, *)
final class HDRConverter: @unchecked Sendable {
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Params {
        float4 decode;      // luma offset, luma scale, chroma offset, chroma scale
        float4 matrix;      // Cr to R, Cb to G, Cr to G, Cb to B
        float4 row0, row1, row2;    // source primaries to BT.2020, in linear light
        float4 curve;       // knee, strength, reference white (of the HDR peak)
    };
    static float oetf(float e) {
        const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
        return e <= 1.0 / 12.0 ? sqrt(3.0 * e) : a * log(12.0 * e - b) + c;
    }
    kernel void convert(texture2d<float, access::read> lumaIn [[texture(0)]], texture2d<float, access::read> chromaIn [[texture(1)]],
                        texture2d<float, access::write> lumaOut [[texture(2)]], texture2d<float, access::write> chromaOut [[texture(3)]],
                        constant Params &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= chromaOut.get_width() || gid.y >= chromaOut.get_height()) return;
        float2 c = (chromaIn.read(gid).rg - p.decode.z) * p.decode.w;
        uint2 size = uint2(lumaOut.get_width(), lumaOut.get_height());
        float2 sum = float2(0.0);
        float count = 0.0;
        for (uint dy = 0; dy < 2; dy++) for (uint dx = 0; dx < 2; dx++) {
            uint2 pos = gid * 2 + uint2(dx, dy);
            if (pos.x >= size.x || pos.y >= size.y) continue;
            float y = (lumaIn.read(pos).r - p.decode.x) * p.decode.y;
            float3 rgb = clamp(float3(y + p.matrix.x * c.y, y - p.matrix.y * c.x - p.matrix.z * c.y, y + p.matrix.w * c.x), float3(0.0), float3(1.0));
            float3 light = pow(rgb, float3(2.4));
            light = max(float3(dot(p.row0.xyz, light), dot(p.row1.xyz, light), dot(p.row2.xyz, light)), float3(0.0));
            float lum = dot(float3(0.2627, 0.6780, 0.0593), light);
            float lift = max(0.0, (lum - p.curve.x) / (1.0 - p.curve.x));
            float target = p.curve.z * lum + (1.0 - p.curve.z) * p.curve.y * lift * lift;
            // Display light of that luminance, back to HLG scene light: the display applies Ys^0.2 on top.
            float3 scene = lum > 1e-5 ? light * (target / lum) * pow(max(target, 1e-5), -0.2 / 1.2) : float3(0.0);
            float peak = max(scene.r, max(scene.g, scene.b));
            if (peak > 1.0) scene /= peak;
            float3 e = float3(oetf(scene.r), oetf(scene.g), oetf(scene.b));
            float luma = dot(float3(0.2627, 0.6780, 0.0593), e);
            sum += float2((e.b - luma) / 1.8814, (e.r - luma) / 1.4746);
            count += 1.0;
            // 10-bit narrow range codes in the top bits of 16.
            lumaOut.write(float4(round(clamp(64.0 + 876.0 * luma, 64.0, 940.0)) * 64.0 / 65535.0), pos);
        }
        float2 chroma = sum / max(count, 1.0);
        chromaOut.write(float4(round(clamp(512.0 + 896.0 * chroma, 64.0, 960.0)) * 64.0 / 65535.0, 0.0, 1.0), gid);
    }
    """
    private struct Params {
        var decode: SIMD4<Float>
        var matrix: SIMD4<Float>
        var row0: SIMD4<Float>
        var row1: SIMD4<Float>
        var row2: SIMD4<Float>
        var curve: SIMD4<Float>
    }
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let cache: CVMetalTextureCache
    private var pool: (width: Int, height: Int, pool: CVPixelBufferPool)?

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shader, options: nil),
              let pipeline = library.makeFunction(name: "convert").flatMap({ try? device.makeComputePipelineState(function: $0) }) else { return nil }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess, let cache else { return nil }
        self.queue = queue; self.pipeline = pipeline; self.cache = cache
    }

    /// Every frame in one GPU submission; nil when any of it fails or a frame isn't 8-bit 4:2:0.
    func convert(_ buffers: [CVPixelBuffer], strength: HDRStrength = .standard) -> [CVPixelBuffer]? {
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(pipeline)
        var textures: [CVMetalTexture] = []   // kept until the GPU is done
        var outputs: [CVPixelBuffer] = []
        for buffer in buffers {
            let format = CVPixelBufferGetPixelFormatType(buffer)
            let transfer = CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) as? String
            guard transfer != kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String,
                  transfer != kCVImageBufferTransferFunction_ITU_R_2100_HLG as String,
                  CVPixelBufferGetPlaneCount(buffer) == 2,
                  format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                  let out = makeBuffer(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)),
                  let lumaIn = texture(buffer, 0, .r8Unorm, &textures), let chromaIn = texture(buffer, 1, .rg8Unorm, &textures),
                  let lumaOut = texture(out, 0, .r16Unorm, &textures), let chromaOut = texture(out, 1, .rg16Unorm, &textures)
            else { encoder.endEncoding(); return nil }
            var params = Self.params(for: buffer, fullRange: format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, curve: strength.curve)
            for (index, item) in [lumaIn, chromaIn, lumaOut, chromaOut].enumerated() { encoder.setTexture(item, index: index) }
            encoder.setBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
            encoder.dispatchGrid(width: chromaOut.width, height: chromaOut.height)
            CVBufferRemoveAllAttachments(out)
            CVBufferPropagateAttachments(buffer, out)
            CVBufferSetAttachment(out, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(out, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
            CVBufferSetAttachment(out, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            CVBufferRemoveAttachment(out, kCVImageBufferGammaLevelKey)
            CVBufferRemoveAttachment(out, kCVImageBufferICCProfileKey)
            outputs.append(out)
        }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        withExtendedLifetime(textures) {}
        return commands.status == .completed ? outputs : nil
    }

    /// How to read this frame: its range, its matrix (BT.601 for SD video tagged so, BT.709 otherwise) and its primaries.
    /// `curve` is where the highlight lift starts, how far it takes SDR peak white and reference white (`HDRStrength`).
    private static func params(for buffer: CVPixelBuffer, fullRange: Bool, curve: SIMD4<Float>) -> Params {
        let attachments = CVBufferCopyAttachments(buffer, .shouldPropagate) as? [String: Any]
        let matrix = attachments?[kCVImageBufferYCbCrMatrixKey as String] as? String
        let primaries = attachments?[kCVImageBufferColorPrimariesKey as String] as? String
        let decode = fullRange ? SIMD4<Float>(0, 1, 128 / 255, 1) : SIMD4<Float>(16 / 255, 255 / 219, 128 / 255, 255 / 224)
        let coefficients: SIMD4<Float>
        if matrix == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String {
            coefficients = [1.402, 0.344136, 0.714136, 1.772]
        } else if matrix == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String {
            coefficients = [1.4746, 0.164553, 0.571353, 1.8814]
        } else {
            coefficients = [1.5748, 0.187324, 0.468124, 1.8556]
        }
        if primaries == kCVImageBufferColorPrimaries_ITU_R_2020 as String {
            return Params(decode: decode, matrix: coefficients, row0: [1, 0, 0, 0], row1: [0, 1, 0, 0], row2: [0, 0, 1, 0], curve: curve)
        }
        return Params(decode: decode, matrix: coefficients, row0: [0.6274, 0.3293, 0.0433, 0], row1: [0.0691, 0.9195, 0.0114, 0],
                      row2: [0.0164, 0.0880, 0.8956, 0], curve: curve)
    }

    private func texture(_ buffer: CVPixelBuffer, _ plane: Int, _ format: MTLPixelFormat, _ keep: inout [CVMetalTexture]) -> MTLTexture? {
        var made: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, buffer, nil, format,
                                                  CVPixelBufferGetWidthOfPlane(buffer, plane), CVPixelBufferGetHeightOfPlane(buffer, plane), plane, &made)
        guard let made, let texture = CVMetalTextureGetTexture(made) else { return nil }
        keep.append(made)
        return texture
    }

    private func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if pool?.width != width || pool?.height != height {
            var made: CVPixelBufferPool?
            let attributes: [String: Any] = [kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                                             kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                                             kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
                                             kCVPixelBufferMetalCompatibilityKey as String: true]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &made)
            pool = made.map { (width, height, $0) }
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool.pool, &buffer)
        return buffer
    }
}

/// One running processor and the pool its output frames come from.
@available(macOS 26, iOS 26, tvOS 26, *)
private final class Stage: @unchecked Sendable {
    let key: String
    let kind: EnhancementHealth.Kind
    var failures = 0
    /// Requests that came back processed, and why the latest one didn't.
    private(set) var successes = 0
    private(set) var lastError: String?
    /// The size of the frames it takes.
    let source: (width: Int, height: Int)
    private let processor = VTFrameProcessor()
    private let pool: CVPixelBufferPool
    /// How the processor wants its source frames laid out, and copies made that way of frames that aren't.
    private let sourceAttributes: [String: Any]
    private let format: OSType
    private var sourcePool: CVPixelBufferPool?
    private var transfer: VTPixelTransferSession?

    init(key: String, kind: EnhancementHealth.Kind, configuration: any VTFrameProcessorConfiguration, destination: [String: Any],
         source: (width: Int, height: Int), width: Int, height: Int, format: OSType) throws {
        self.key = key
        self.kind = kind
        self.source = source
        self.format = format
        sourceAttributes = configuration.sourcePixelBufferAttributes
        var attributes = destination
        attributes[kCVPixelBufferWidthKey as String] = width
        attributes[kCVPixelBufferHeightKey as String] = height
        attributes[kCVPixelBufferPixelFormatTypeKey as String] = format
        var pool: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess, let pool else { throw StageError.pool }
        self.pool = pool
        try processor.startSession(configuration: configuration)
    }

    deinit { processor.endSession() }

    func accepts(_ buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferGetWidth(buffer) == source.width && CVPixelBufferGetHeight(buffer) == source.height
    }

    func makeBuffer() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
    }

    /// Whether a frame can go to the processor as it is: its size, and its rows padded as the processor asks. HEVC
    /// at 1254x720 decodes with 2 pixels of padding where both processors ask for 10; macOS 27 refuses such a
    /// frame (paramErr), and the Smooth Motion of macOS 26.2 crashed the app a few seconds into that video (#2781).
    func takes(_ buffer: CVPixelBuffer) -> Bool {
        guard accepts(buffer) else { return false }
        var left = 0, right = 0, top = 0, bottom = 0
        CVPixelBufferGetExtendedPixels(buffer, &left, &right, &top, &bottom)
        func wanted(_ key: CFString) -> Int { (sourceAttributes[key as String] as? NSNumber)?.intValue ?? 0 }
        return left == wanted(kCVPixelBufferExtendedPixelsLeftKey) && right == wanted(kCVPixelBufferExtendedPixelsRightKey)
            && top == wanted(kCVPixelBufferExtendedPixelsTopKey) && bottom == wanted(kCVPixelBufferExtendedPixelsBottomKey)
    }

    /// A copy of a frame at the processor's size, laid out as it asks (scaled down when the frame is bigger).
    func copy(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
        if sourcePool == nil {
            var attributes = sourceAttributes
            attributes[kCVPixelBufferWidthKey as String] = source.width
            attributes[kCVPixelBufferHeightKey as String] = source.height
            attributes[kCVPixelBufferPixelFormatTypeKey as String] = format
            attributes[kCVPixelBufferIOSurfacePropertiesKey as String] = attributes[kCVPixelBufferIOSurfacePropertiesKey as String] ?? [String: String]()
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &sourcePool)
        }
        if transfer == nil { VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &transfer) }
        var copy: CVPixelBuffer?
        if let sourcePool { CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, sourcePool, &copy) }
        guard let transfer, let copy, VTPixelTransferSessionTransferImage(transfer, from: buffer, to: copy) == noErr else { return nil }
        CVBufferPropagateAttachments(buffer, copy)
        return copy
    }

    /// Runs one request and waits for it: this queue does nothing else meanwhile.
    func run(_ parameters: any VTFrameProcessorParameters) -> Bool {
        let done = DispatchSemaphore(value: 0)
        let outcome = Outcome()
        processor.process(parameters: parameters) { _, error in
            outcome.error = error
            done.signal()
        }
        guard done.wait(timeout: .now() + 0.5) == .success else { lastError = "timed out"; return false }
        if let error = outcome.error { lastError = Diagnostics.describe(error); return false }
        successes += 1
        // Some seconds of frames through: this kind works here.
        if successes == 120 { VideoEnhancement.worked(kind) }
        return true
    }

    private final class Outcome: @unchecked Sendable { var error: Error? }
}

/// Anime4K or Waifu2x on frames of one size (`AIUpscaleEngine`), into BGRA frames twice as big. Loading the models,
/// compiling the shader and allocating the feature maps happen at start, on a first frame of black, not on a real one.
@available(macOS 26, iOS 26, tvOS 26, *)
private final class AIScaler: @unchecked Sendable {
    let key: String
    var failures = 0
    private(set) var successes = 0
    private(set) var lastError: String?
    private let models: [URL]
    private let engine: AIUpscaleEngine
    private let pool: CVPixelBufferPool
    private let source: (width: Int, height: Int)

    /// Waifu2x is the Core ML network; Anime4K's are weights files run as Metal passes.
    var kind: VideoUpscaler { models.contains { $0.pathExtension == "mlmodelc" } ? .waifu2x : .anime4k }

    init(key: String, models: [URL], width: Int, height: Int) throws {
        self.key = key
        self.models = models
        source = (width, height)
        engine = try AIUpscaleEngine()
        let scale = try engine.scale(of: models)
        guard let pool = AIUpscaleEngine.pool(width: width * scale, height: height * scale) else { throw StageError.pool }
        self.pool = pool
        var blank: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](), kCVPixelBufferMetalCompatibilityKey as String: true] as CFDictionary,
                            &blank)
        guard let blank else { throw StageError.pool }
        _ = try engine.upscale(blank, models: models, pool: pool)
    }

    func accepts(_ buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferGetWidth(buffer) == source.width && CVPixelBufferGetHeight(buffer) == source.height
    }

    func scale(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
        do {
            let made = try engine.upscale(buffer, models: models, pool: pool)
            successes += 1
            return made
        } catch {
            lastError = Diagnostics.describe(error)
            return nil
        }
    }
}
#endif

// MARK: - SDR to HDR strength (#3882)

/// The player's SDR to HDR control: Off or a strength, the same two settings as Settings › Picture. The pipeline is
/// told when the settings change, so a choice applies to the video playing.
enum PlayerHDR {
    /// The strength in use; nil while SDR to HDR is off.
    static var current: HDRStrength? {
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: VideoEnhancement.hdrKey) ? HDRStrength.stored(defaults.string(forKey: HDRStrength.key)) : nil
    }

    static func choose(_ strength: HDRStrength?) {
        if let strength { UserDefaults.standard.set(strength.rawValue, forKey: HDRStrength.key) }
        UserDefaults.standard.set(strength != nil, forKey: VideoEnhancement.hdrKey)
    }

    #if canImport(UIKit)
    /// The UIKit players' Picture menu item (Apple TV): a submenu of Off and the strengths.
    @MainActor static func menuElement() -> UIMenuElement {
        let chosen = current
        let off = UIAction(title: L10n.text("Off"), state: chosen == nil ? .on : .off) { _ in choose(nil) }
        let choices = HDRStrength.allCases.map { strength in
            UIAction(title: strength.title, state: chosen == strength ? .on : .off) { _ in choose(strength) }
        }
        return UIMenu(title: L10n.text("SDR to HDR"), subtitle: chosen?.title ?? L10n.text("Off"), image: MenuIcon.uiImage("sun.max"),
                      options: .singleSelection, children: [off] + choices)
    }
    #endif
}

#if os(tvOS)
/// Apple TV Settings › Picture, under SDR to HDR while it is on: each press moves to the next strength.
struct TVHDRStrengthRow: View {
    @AppStorage(HDRStrength.key) private var stored = HDRStrength.standard.rawValue

    var body: some View {
        let current = HDRStrength.stored(stored)
        TVSettingsAction(title: L10n.text("HDR Strength"), value: current.title) {
            let all = HDRStrength.allCases
            stored = all[((all.firstIndex(of: current) ?? 0) + 1) % all.count].rawValue
        }
    }
}
#else
/// The SwiftUI players' SDR to HDR item (iPhone and iPad menu, Mac options menu): Off and the strengths.
struct PlayerHDRMenu: View {
    @AppStorage(VideoEnhancement.hdrKey) private var converts = false
    @AppStorage(HDRStrength.key) private var stored = HDRStrength.standard.rawValue
    /// The choices alone, as a list on the player panel's page (`PlayerPanel`).
    var inline = false

    var body: some View {
        let chosen: HDRStrength? = converts ? HDRStrength.stored(stored) : nil
        let picker = Picker(L10n.text("SDR to HDR"), selection: Binding(get: { chosen }, set: { PlayerHDR.choose($0) })) {
            Text(L10n.text("Off")).tag(HDRStrength?.none)
            ForEach(HDRStrength.allCases) { Text($0.title).tag(Optional($0)) }
        }
        .pickerStyle(.inline)
        if inline { picker.accessibilityIdentifier("player.sdrToHDR") } else { menu(picker, chosen: chosen) }
    }

    private func menu(_ picker: some View, chosen: HDRStrength?) -> some View {
        Menu {
            picker
        } label: {
            Label {
                Text(L10n.text("SDR to HDR"))
                Text(chosen?.title ?? L10n.text("Off"))
            } icon: { MenuIcon.image("sun.max") }
        }
        .accessibilityIdentifier("player.sdrToHDR")
    }
}

/// Settings › Picture, under SDR to HDR while it is on: how much the highlights are lifted.
struct HDRStrengthPicker: View {
    @AppStorage(HDRStrength.key) private var stored = HDRStrength.standard.rawValue
    /// The row's own note, where the form has no footer for it (Mac).
    var note: String? = nil

    var body: some View {
        Picker(selection: Binding(get: { HDRStrength.stored(stored) }, set: { stored = $0.rawValue })) {
            ForEach(HDRStrength.allCases) { Text($0.title).tag($0) }
        } label: {
            FormLabel(symbol: "dial.medium", tint: .orange, title: L10n.text("HDR Strength"), subtitle: note)
        }
        .accessibilityIdentifier("settings.hdrStrength")
    }
}
#endif
