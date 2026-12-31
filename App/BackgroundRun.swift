#if os(iOS)
import AVFoundation
import TVCore
import UIKit

/// Keeps the app running after the viewer leaves it, for whoever reaches it over the network: a TV that fetches a cast
/// video through this device (`CastRelay`, #5770) and an agent at work (`AssistantServer`). iOS suspends an app in the
/// background unless it plays sound: while there is a need, and only in the background, a silent sound loops, mixed with
/// other apps' sound (never interrupting it). It ends the moment the app returns or the need does. iOS can still end
/// the app for memory, and a phone call can suspend it.
@MainActor final class BackgroundRun {
    enum Need { case cast, agents }
    static let shared = BackgroundRun()

    private var reasons: Set<Need> = []
    private var player: AVAudioPlayer?
    private var before: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?
    /// Told by the notifications, not read from `applicationState`: that still says background while the app comes
    /// back (`willEnterForeground`), and the sound kept looping in the foreground.
    private(set) var background = UIApplication.shared.applicationState == .background
    /// The app ran all the time it was last away, so its listening sockets are still good.
    private(set) var ranThroughout = false
    private var watch: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        for (name, background) in [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.willEnterForegroundNotification, false)] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.background = background
                    if background { self.ranThroughout = true }
                    else if self.player?.isPlaying != true { self.ranThroughout = false }
                    self.update()
                }
            })
        }
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) == .ended
            MainActor.assumeIsolated { if ended { self?.lookAgain() } }
        })
    }

    func needs(_ need: Need, _ on: Bool) {
        guard reasons.contains(need) != on else { return }
        if on { reasons.insert(need) } else { reasons.remove(need) }
        update()
    }

    private func update() {
        guard background, !reasons.isEmpty else { return stop() }
        guard watch == nil else { return }
        start()
        // The app's own players stop the sound with the session, and a call or another app interrupts it: iOS leaves a
        // few seconds to start it again.
        watch = Task { [weak self] in
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                if Date().timeIntervalSince(last) > 10 { self.ranThroughout = false }
                last = Date()
                self.lookAgain()
            }
        }
    }

    private func lookAgain() {
        guard background, !reasons.isEmpty, player?.isPlaying != true else { return }
        player = nil
        start()
    }

    /// Music, a video or a novel read aloud here. A video on the TV doesn't sound here.
    private var soundsItself: Bool {
        if NovelReadAloud.shared.isPlaying { return true }
        guard let store = AppLinkBridge.store else { return false }
        if store.music.isPlaying { return true }
        guard store.playing != nil || store.videoFloats, CastController.shared.device == nil, let video = store.videoSession else { return false }
        return !video.paused
    }

    private func start() {
        guard player == nil else { return }
        do {
            // The app's own sound keeps its session: one that mixes would take its Lock Screen controls away.
            if !soundsItself {
                let session = AVAudioSession.sharedInstance()
                if before == nil { before = (session.category, session.mode, session.categoryOptions) }
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
            }
            let player = try AVAudioPlayer(data: Self.silence)
            player.numberOfLoops = -1
            player.volume = 0
            guard player.play() else { throw TVError.unsupported("silent loop didn't start") }
            self.player = player
            failed = false
            Diagnostics.shared.record(.info, "background", "kept running for \(reasons.map { "\($0)" }.sorted().joined(separator: ","))")
        } catch {
            // Tried again every two seconds, during a phone call for one: written down once.
            if !failed { Diagnostics.shared.failure("background", "keep running", error) }
            failed = true
        }
    }
    private var failed = false

    private func stop() {
        watch?.cancel(); watch = nil
        failed = false
        guard player != nil || before != nil else { return }
        player?.stop()
        player = nil
        restore()
        Diagnostics.shared.record(.info, "background", "silent sound stopped")
    }

    /// Made inactive first, so going back to a category that doesn't mix stops nobody else's sound; a player here starts
    /// the session again when it plays. One that plays now has set the session up for itself.
    private func restore() {
        guard let before else { return }
        self.before = nil
        guard !soundsItself else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(before.category, mode: before.mode, options: before.options)
    }

    /// Ten seconds of silence: 16-bit mono PCM at 8 kHz, the smallest format that loops without work.
    private static let silence: Data = {
        let samples = 80_000, bytes = UInt32(samples * 2)
        var wav = Data("RIFF".utf8)
        func put32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        func put16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        put32(36 + bytes); wav.append(Data("WAVEfmt ".utf8))
        put32(16); put16(1); put16(1); put32(8000); put32(16000); put16(2); put16(16)
        wav.append(Data("data".utf8)); put32(bytes)
        wav.append(Data(count: Int(bytes)))
        return wav
    }()
}
#endif
