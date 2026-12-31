import SwiftUI
import AVKit
import TVCore
#if os(macOS)
import IOKit.pwr_mgt
import CoreAudio
#endif

/// The player's platform helpers, moved out of `PlaybackView.swift` unchanged: holding the Mac's display awake
/// and pausing when headphones are unplugged, where the sound goes, reading a player item's access log off the
/// main thread, and the Apple TV display-mode and HDR asking. First step of splitting the largest files; no
/// code changed in the move.

#if os(macOS)
/// Our own hold on the Mac's display while a video plays. AVPlayer's `preventsDisplaySleepDuringVideoPlayback`
/// leaves it to Core Media, which holds the display only while it counts the picture as on screen, so a Mac
/// could still dim, start the screen saver and lock mid-film (#565). IINA and VLC hold one of their own too.
final class DisplayAwake {
    private var assertion: IOPMAssertionID?

    func hold(_ on: Bool) {
        if on, assertion == nil {
            var id = IOPMAssertionID(0)
            let made = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                   IOPMAssertionLevel(kIOPMAssertionLevelOn), "Yingxia is playing a video" as CFString, &id)
            if made == kIOReturnSuccess { assertion = id }
        } else if !on, let id = assertion {
            IOPMAssertionRelease(id)
            assertion = nil
        }
    }

    deinit { if let assertion { IOPMAssertionRelease(assertion) } }
}

/// Pauses playback when the headphones come out, as iOS does on its own (#3053). macOS has no AVAudioSession, so this
/// watches CoreAudio: wired headphones are a data source of the built-in output, not a device of their own, so a
/// device change alone would miss them. It listens for the default output device changing and for that device's data
/// source changing, and fires when the source leaves the headphones ('hdpn') for anything else. Bluetooth headphones
/// are a device of their own (Bluetooth transport), so the default output moving from them to any other device counts
/// too. 'hdpn' is the data source CoreAudio reports for headphones in the Mac's own jack.
final class HeadphoneUnplugPause: @unchecked Sendable {
    /// The built-in output's headphones data source ('hdpn').
    private static let headphonesSource: UInt32 = 0x6864706e
    private var listening = false
    private var listenedDevice = AudioDeviceID(kAudioDeviceUnknown)
    private var wasHeadphones = false
    var onUnplug: (() -> Void)?

    private static let deviceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    private static let sourceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDataSource,
        mScope: kAudioObjectPropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)

    init() {
        wasHeadphones = Self.isHeadphones()
        start()
    }

    deinit {
        let context = Unmanaged.passUnretained(self).toOpaque()
        var deviceAddress = Self.deviceAddress
        AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &deviceAddress, Self.listener, context)
        if listenedDevice != kAudioDeviceUnknown {
            var address = Self.sourceAddress
            AudioObjectRemovePropertyListener(listenedDevice, &address, Self.listener, context)
        }
    }

    private static func defaultDevice() -> AudioDeviceID {
        var deviceAddress = Self.deviceAddress
        var device = AudioDeviceID(kAudioDeviceUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &deviceAddress, 0, nil, &size, &device) == noErr else {
            return AudioDeviceID(kAudioDeviceUnknown)
        }
        return device
    }

    /// The default output's model (`HeadphoneSurround.isAppleBluetooth`).
    static func modelUID() -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyModelUID, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var model: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(defaultDevice(), &address, 0, nil, &size, &model) == noErr else { return nil }
        return model?.takeRetainedValue() as String?
    }

    /// Whether the Mac's sound goes to headphones: its own jack, USB with a headphone terminal, or anything Bluetooth.
    static func isHeadphones() -> Bool {
        let device = defaultDevice()
        guard device != kAudioDeviceUnknown else { return false }
        var transport = UInt32(0)
        var transportSize = UInt32(MemoryLayout<UInt32>.size)
        var transportAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                          mScope: kAudioObjectPropertyScopeGlobal,
                                                          mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(device, &transportAddress, 0, nil, &transportSize, &transport) == noErr,
           transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE {
            return true
        }
        // USB EarPods report a headphone terminal on their output stream, not the built-in jack's data source.
        if transport == kAudioDeviceTransportTypeUSB, hasHeadphoneOutput(device) { return true }
        var source = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = Self.sourceAddress
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &source) == noErr else { return false }
        return source == headphonesSource
    }

    private static func hasHeadphoneOutput(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { return false }
        let stride = MemoryLayout<AudioStreamID>.stride
        guard size > 0, Int(size).isMultiple(of: stride) else { return false }
        var streams = [AudioStreamID](repeating: 0, count: Int(size) / stride)
        let status = streams.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr else { return false }
        var terminal = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyTerminalType, mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        return streams.prefix(Int(size) / stride).contains { stream in
            var type: UInt32 = 0
            var bytes = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(stream, &terminal, 0, nil, &bytes, &type) == noErr && type == kAudioStreamTerminalTypeHeadphones
        }
    }

    private func start() {
        guard !listening else { return }
        listening = true
        let context = Unmanaged.passUnretained(self).toOpaque()
        var deviceAddress = Self.deviceAddress
        AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &deviceAddress, Self.listener, context)
        listenOnDefaultDevice()
    }

    private func listenOnDefaultDevice() {
        let device = Self.defaultDevice()
        if device != listenedDevice {
            if listenedDevice != kAudioDeviceUnknown {
                var address = Self.sourceAddress
                AudioObjectRemovePropertyListener(listenedDevice, &address, Self.listener, Unmanaged.passUnretained(self).toOpaque())
            }
            listenedDevice = device
            if device != kAudioDeviceUnknown {
                var address = Self.sourceAddress
                AudioObjectAddPropertyListener(device, &address, Self.listener, Unmanaged.passUnretained(self).toOpaque())
            }
        }
    }

    private static let listener: AudioObjectPropertyListenerProc = { _, _, _, context in
        guard let context else { return noErr }
        Unmanaged<HeadphoneUnplugPause>.fromOpaque(context).takeUnretainedValue().deviceChanged()
        return noErr
    }

    private func deviceChanged() {
        // The default device may have changed: re-listen on the new device's data source.
        listenOnDefaultDevice()
        let headphones = Self.isHeadphones()
        defer { wasHeadphones = headphones }
        // Every change: from AirPods to other headphones both are headphones, but only one gets binaural sound.
        NotificationCenter.default.post(name: AudioOutput.changed, object: nil)
        guard wasHeadphones, !headphones else { return }
        onUnplug?()
    }
}
#endif

/// Where the sound goes, for Surround on Headphones (`HeadphoneSurround`).
enum AudioOutput {
    #if os(macOS)
    /// Posted by the player's CoreAudio watch (`HeadphoneUnplugPause`) when the output changes.
    static let changed = Notification.Name("AudioOutput.changed")
    static let changes = [changed]
    /// macOS doesn't say which headphones it plays Spatial Audio on: Apple's own Bluetooth ones count as those.
    static var isPlainHeadphones: Bool {
        HeadphoneUnplugPause.isHeadphones() && !HeadphoneSurround.isAppleBluetooth(modelUID: HeadphoneUnplugPause.modelUID())
    }
    #else
    /// Spatial Audio turned on or off in Control Center changes no route: it has its own notification.
    static let changes = [AVAudioSession.routeChangeNotification, AVAudioSession.spatialPlaybackCapabilitiesChangedNotification]
    static var isPlainHeadphones: Bool {
        HeadphoneSurround.fits(AVAudioSession.sharedInstance().currentRoute.outputs.map {
            .init(port: $0.portType.rawValue, spatial: $0.isSpatialAudioEnabled)
        })
    }
    #endif
}

/// An `AVPlayerItem`'s access and error logs, read on a background queue. Both calls wait on the item's own queue, and
/// while that queue was busy (a large file opening through a local stream) the once-a-second sample held the main
/// thread there until the system ended the app: "scene-update watchdog transgression", 0x8BADF00D, with the main
/// thread in `accessLog()` (#6517). The sample now takes the last reading and asks for the next; one read at a time
/// per item, so a read that waits doesn't pile up others behind it. `checkSegmentedPicture` reads the same way:
/// it asked `accessLog()` on the main actor at entry and then twice a second, in the slow-open window when the
/// item's queue is busiest.
final class ItemLogReader: @unchecked Sendable {
    struct Reading: Sendable {
        struct Event: Sendable {
            let averageVideoBitrate: Double
            let averageAudioBitrate: Double
            let indicatedBitrate: Double
            let uri: String?
            /// "VOD"/"LIVE" for a playlist, as `checkSegmentedPicture` tells one.
            let playbackType: String?
        }
        struct Failure: Sendable {
            let date: Date?
            let errorDomain: String
            let errorStatusCode: Int
            let errorComment: String?
        }
        /// The bytes of every access log event together.
        var received: Int64 = 0
        var last: Event?
        var error: Failure?
    }

    private let lock = NSLock()
    private var item: ObjectIdentifier?
    private var reading: Reading?
    private var pending: Set<ObjectIdentifier> = []

    /// `item`'s last reading (nil before its first), and the next one asked for unless one is under way.
    func latest(_ item: AVPlayerItem) -> Reading? {
        let id = ObjectIdentifier(item)
        lock.lock()
        if self.item != id { self.item = id; reading = nil }
        let last = reading
        let starts = pending.insert(id).inserted
        lock.unlock()
        guard starts else { return last }
        nonisolated(unsafe) let item = item
        DispatchQueue.global(qos: .utility).async { [self] in
            let next = Self.read(item)
            lock.lock()
            if self.item == id { reading = next }
            pending.remove(id)
            lock.unlock()
        }
        return last
    }

    private static func read(_ item: AVPlayerItem) -> Reading {
        let events = item.accessLog()?.events ?? []
        var reading = Reading(received: events.reduce(Int64(0)) { $0 + max(0, $1.numberOfBytesTransferred) })
        if let last = events.last {
            reading.last = .init(averageVideoBitrate: last.averageVideoBitrate, averageAudioBitrate: last.averageAudioBitrate,
                                 indicatedBitrate: last.indicatedBitrate, uri: last.uri, playbackType: last.playbackType)
        }
        if let error = item.errorLog()?.events.last {
            reading.error = .init(date: error.date, errorDomain: error.errorDomain, errorStatusCode: error.errorStatusCode,
                                  errorComment: error.errorComment)
        }
        return reading
    }
}

#if os(tvOS)
/// Every display mode the player asks for goes through here, so that closing it gives the TV its own mode back
/// (#2691). With Match Frame Rate on, the TV stayed at the video's 24 or 25 Hz after the player closed and the app's
/// pages stuttered: the player view took its mode back on the window it was in, which it had already left by then, so
/// on none. Now each manager asked on is remembered, and closing the player gives back every one of them and every
/// window's (AVKit's own matching asks on its window by itself).
@MainActor enum DisplayCriteria {
    private static var requests = DisplayModeRequests<AVDisplayManager>()

    /// `-qaDisplayCriteria 1`: the player applies the criteria itself (`DisplayCriteriaKeeper`) even where it can't
    /// smooth (the Simulator), and the log says what each window asks for once it closed.
    static var qa: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "qaDisplayCriteria")
        #else
        false
        #endif
    }

    /// `owner` asks for `criteria` (nil: the mode chosen in Settings) on `manager`.
    static func prefer(_ criteria: AVDisplayCriteria?, on manager: AVDisplayManager, by owner: AnyObject) {
        manager.preferredDisplayCriteria = criteria
        requests.record(manager, by: ObjectIdentifier(owner), asking: criteria != nil)
        if qa { Diagnostics.shared.record(.info, "player", "qa display criteria \(criteria == nil ? "withdrawn" : "asked") by=\(type(of: owner)) now=\(manager.preferredDisplayCriteria != nil)") }
    }

    /// `owner` goes away: its mode is taken back, unless someone asked for another on that manager since.
    static func withdraw(on manager: AVDisplayManager, by owner: AnyObject) {
        guard requests.owns(manager, ObjectIdentifier(owner)) else { return }
        prefer(nil, on: manager, by: owner)
    }

    /// Player views showing: one that opens before the last one's page has gone keeps its mode.
    private static var players = 0
    static func playerOpened() { players += 1 }
    /// A player view torn down: the last one gives every mode back, whichever way its page went.
    static func playerClosed() {
        players = max(0, players - 1)
        if players == 0 { release() }
    }
    /// The player's page went away: every mode back now, unless another player view opened over it meanwhile.
    static func playerPageClosed() { if players <= 1 { release() } }

    /// The Apple TV setting "Match Dynamic Range for HDR Only" (#3835), off unless chosen.
    static var hdrOnly: Bool { UserDefaults.standard.bool(forKey: DisplayModeRule.hdrOnlyKey) }

    /// Whether `asset` shows an HDR picture (`DisplayModeRule`): its tracks' tags, or for a stream, whose tracks only
    /// load as it plays, the VIDEO-RANGE its variants list.
    static func showsHDR(_ asset: AVAsset) async -> Bool {
        if (try? await VideoEnhancer.containsHDRVideo(asset)) == true { return true }
        guard let stream = asset as? AVURLAsset, let variants = try? await stream.load(.variants) else { return false }
        return DisplayModeRule.isHDR(videoRanges: variants.compactMap { $0.videoAttributes?.videoRange.rawValue })
    }

    /// Every manager a mode was asked on, and every window's, back to the mode chosen in Settings.
    private static func release() {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).map(\.avDisplayManager)
        var released = 0
        for manager in requests.release(showing: windows) where manager.preferredDisplayCriteria != nil {
            manager.preferredDisplayCriteria = nil
            released += 1
        }
        if released > 0 { Diagnostics.shared.record(.info, "player", "display mode given back managers=\(released)") }
        if qa {
            let left = windows.filter { $0.preferredDisplayCriteria != nil }.count
            Diagnostics.shared.record(.info, "player", "qa display criteria after close windows=\(windows.count) asking=\(left)")
        }
    }
}

/// With Match Dynamic Range on, an Apple TV kept in SDR switches to HDR for an HDR video. AVKit asks for the switch
/// once the item has loaded, but AVPlayer refuses the HDR variant of a repackaged HLS stream (-11868/-17223) while the
/// display is still in SDR, before it loads. So the player asks for the switch itself first, and waits for it.
@MainActor enum HDRDisplay {
    /// The picture the display was last asked to show, until the player stops.
    private(set) static var requested: Remux.HDRPicture?
    /// The manager it was asked on, which `reset` gives back even when the key window has changed since.
    private static var requestedOn: AVDisplayManager?
    /// Who asks, for `DisplayCriteria`.
    private static let owner = NSObject()

    private static var manager: AVDisplayManager? {
        UIApplication.shared.connectedScenes.compactMap { scene -> UIWindow? in
            guard let scene = scene as? UIWindowScene else { return nil }
            return scene.keyWindow ?? scene.windows.first
        }.first?.avDisplayManager
    }

    /// Settings › Video and Audio › Match Content › Match Dynamic Range.
    static var matching: Bool { manager?.isDisplayCriteriaMatchingEnabled ?? false }

    /// Only with Match Dynamic Range on: otherwise tvOS keeps the mode, and waiting for a switch only costs a second.
    static func needsSwitch(to picture: Remux.HDRPicture) -> Bool { matching && requested != picture }

    /// Asks for `picture`'s dynamic range (and frame rate, with Match Frame Rate on) and returns once the TV has
    /// switched, or when it doesn't begin to (already in that mode).
    static func switchTo(_ picture: Remux.HDRPicture) async {
        guard let manager, manager.isDisplayCriteriaMatchingEnabled, let format = format(picture) else { return }
        requested = picture; requestedOn = manager
        let criteria = rangeCriteria(for: picture) ?? AVDisplayCriteria(refreshRate: Float(picture.frameRate), formatDescription: format)
        DisplayCriteria.prefer(criteria, on: manager, by: owner)
        let start = Date()
        var began = false
        while Date().timeIntervalSince(start) < 10 {
            if manager.isDisplayModeSwitchInProgress { began = true }
            else if began || Date().timeIntervalSince(start) > 1 { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        Diagnostics.shared.record(.info, "player", "display hdr matching=\(manager.isDisplayCriteriaMatchingEnabled) transfer=\(picture.transfer) dv=\(picture.dolbyVision) rate=\(picture.frameRate) switched=\(began) \(state(manager)) ms=\(Int(Date().timeIntervalSince(start) * 1000))")
    }

    /// The request tvOS honours for Dolby Vision: refresh rate and a dynamic range number (0 SDR, 2 HDR10, 3 HLG,
    /// 5 Dolby Vision), as KSPlayer asks. A format description built here has no Dolby Vision configuration record,
    /// and the TV left its mode alone for it (log: switched=false, then AVPlayer refused the HDR stream). The
    /// initializer isn't in the public header, so it is looked up at run time; nil where the system lacks it.
    private static func rangeCriteria(for picture: Remux.HDRPicture) -> AVDisplayCriteria? {
        let range: Int32 = picture.dolbyVision ? 5 : picture.transfer == 18 ? 3 : 2
        let make = NSSelectorFromString("initWithRefreshRate:videoDynamicRange:")
        guard AVDisplayCriteria.instancesRespond(to: make),
              let fresh = (AVDisplayCriteria.self as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let imp = fresh.method(for: make) else { return nil }
        typealias Make = @convention(c) (AnyObject, Selector, Float, Int32) -> Unmanaged<AnyObject>?
        let made = unsafeBitCast(imp, to: Make.self)(fresh, make, Float(picture.frameRate), range)
        return made?.takeRetainedValue() as? AVDisplayCriteria
    }

    private static func state(_ m: AVDisplayManager) -> String {
        "matching=\(m.isDisplayCriteriaMatchingEnabled) inProgress=\(m.isDisplayModeSwitchInProgress) asked=\(m.preferredDisplayCriteria != nil) eligible=\(AVPlayer.eligibleForHDRPlayback) hdrModes=\(AVPlayer.availableHDRModes.rawValue)"
    }

    /// Back to the mode chosen in Settings.
    static func reset() {
        guard requested != nil else { return }
        requested = nil
        if let asked = requestedOn ?? manager { DisplayCriteria.withdraw(on: asked, by: owner) }
        requestedOn = nil
    }

    private static func format(_ picture: Remux.HDRPicture) -> CMFormatDescription? {
        let extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
            kCMFormatDescriptionExtension_TransferFunction: picture.transfer == 18
                ? kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG : kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ,
            kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020,
        ]
        var format: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                       codecType: picture.dolbyVision ? kCMVideoCodecType_DolbyVisionHEVC : kCMVideoCodecType_HEVC,
                                       width: Int32(max(picture.width, 1)), height: Int32(max(picture.height, 1)),
                                       extensions: extensions as CFDictionary, formatDescriptionOut: &format)
        return format
    }
}
#endif
