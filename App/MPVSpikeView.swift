#if DEBUG
import AVFoundation
import SwiftUI
import TVCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Phase 0 of `Docs/mpv-player-plan.md`: with `-qaEngine mpv`, every video opens in libmpv instead of AVPlayer
/// (usually with `-qaPlayURL <file or loopback address>`), with a stats line on screen and the numbers the plan
/// asks for in the log (category `mpv`): time to the first frame, dropped and late frames, seek waits, memory,
/// CPU, heat. `-qaMPVSeeks 60,300,-120` runs those relative seeks one after another once playback has settled,
/// so the Apple TV needs no remote. Debug builds only; nothing here is wired into the real player yet.
enum MPVSpike {
    static var enabled: Bool { UserDefaults.standard.string(forKey: "qaEngine") == "mpv" }
}

@MainActor @Observable
final class MPVSpikeModel {
    let layer = AVSampleBufferDisplayLayer()
    private(set) var hud = "mpv: starting"
    private var player: MPVPlayer?
    private var timer: Timer?
    private var started = Date()
    private var seekStarted: Date?
    private var firstFrame = false
    private var cpu = (seconds: 0.0, at: Date())
    private var ticks = 0
    private var seeks: [Double] = []

    func start(url: URL, resume: Double?) {
        guard player == nil else { return }
        #if os(iOS) || os(tvOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        let player = MPVPlayer(layer: layer)
        player.onEvent = { [weak self] event in Task { @MainActor in self?.handle(event) } }
        do {
            try player.start()
        } catch {
            hud = "mpv failed: \(error)"
            Diagnostics.shared.record(.error, "mpv", "start failed \(error)")
            return
        }
        self.player = player
        seeks = (UserDefaults.standard.string(forKey: "qaMPVSeeks") ?? "").split(separator: ",").compactMap { Double($0) }
        started = Date()
        cpu = (Self.cpuSeconds(), Date())
        Diagnostics.shared.record(.info, "mpv", "load api=\(MPVPlayer.clientAPI) url=\(url.isFileURL ? url.lastPathComponent : url.absoluteString)")
        player.load(url, start: resume)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let player { Diagnostics.shared.record(.info, "mpv", "stop at=\(Int(player.double("time-pos") ?? 0))s " + counters(player)) }
        player?.stop()
        player = nil
    }

    func togglePause() {
        guard let player else { return }
        player.paused.toggle()
    }

    func seek(by seconds: Double) {
        guard let player else { return }
        seekStarted = Date()
        Diagnostics.shared.record(.info, "mpv", "seek by=\(Int(seconds)) from=\(Int(player.double("time-pos") ?? 0))")
        player.seek(seconds, relative: true)
    }

    private func handle(_ event: MPVPlayer.Event) {
        switch event {
        case .fileLoaded:
            Diagnostics.shared.record(.info, "mpv", "file loaded ms=\(Self.ms(since: started))")
        case .playbackRestart:
            if !firstFrame {
                firstFrame = true
                Diagnostics.shared.record(.info, "mpv", "first frame ms=\(Self.ms(since: started)) " + videoLine())
            } else if let since = seekStarted {
                seekStarted = nil
                Diagnostics.shared.record(.info, "mpv", "seek done ms=\(Self.ms(since: since)) at=\(Int(player?.double("time-pos") ?? 0))")
            }
        case .endFile(let reason, let error):
            Diagnostics.shared.record(error == nil ? .info : .error, "mpv", "end reason=\(reason) error=\(error ?? "-")")
            if let error { hud = "mpv: \(error)" }
        case .log(let level, let prefix, let text):
            let important = level == "error" || level == "fatal" || level == "warn"
            if important || prefix == "vo/avfoundation" || prefix == "vd" || prefix == "ao" || prefix == "cplayer" {
                Diagnostics.shared.record(important ? .warning : .debug, "mpv.log", "[\(prefix)] \(text)")
            }
        case .shutdown:
            break
        }
    }

    private func tick() {
        guard let player else { return }
        ticks += 1
        let position = player.double("time-pos") ?? 0
        let duration = player.double("duration") ?? 0
        let fps = player.double("estimated-vf-fps") ?? 0
        hud = String(format: "mpv %@  %.0f/%.0fs  %.1f fps  %@  %@  %.0f MB",
                     player.string("hwdec-current") ?? "-", position, duration, fps,
                     player.string("video-params/colormatrix").map { "\($0) " + (player.string("video-params/gamma") ?? "") } ?? "",
                     counters(player), Self.footprintMB())
        if ticks % 5 == 0 {
            let now = Date(), seconds = Self.cpuSeconds()
            let load = (seconds - cpu.seconds) / max(0.001, now.timeIntervalSince(cpu.at)) * 100
            cpu = (seconds, now)
            Diagnostics.shared.record(.info, "mpv", String(format: "stats at=%.0fs fps=%.2f cpu=%.0f%% mem=%.0fMB thermal=%d cache=%.1fs ", position, fps, load,
                                                           Self.footprintMB(), ProcessInfo.processInfo.thermalState.rawValue,
                                                           player.double("demuxer-cache-duration") ?? -1) + counters(player))
        }
        // The scripted seeks: the first 12 s after the first frame, then one every 12 s.
        if firstFrame, !seeks.isEmpty, seekStarted == nil, ticks % 12 == 0 {
            seek(by: seeks.removeFirst())
        }
    }

    private func counters(_ player: MPVPlayer) -> String {
        "dropped=\(player.int("frame-drop-count") ?? -1) decoder-dropped=\(player.int("decoder-frame-drop-count") ?? -1) "
            + "delayed=\(player.int("vo-delayed-frame-count") ?? -1) mistimed=\(player.int("mistimed-frame-count") ?? -1)"
    }

    private func videoLine() -> String {
        guard let player else { return "" }
        let keys = ["video-codec", "hwdec-current", "video-params/w", "video-params/h", "video-params/pixelformat",
                    "video-params/colormatrix", "video-params/primaries", "video-params/gamma", "container-fps", "audio-codec-name", "current-ao"]
        return keys.map { "\($0.replacingOccurrences(of: "video-params/", with: ""))=\(player.string($0) ?? "-")" }.joined(separator: " ")
    }

    private static func ms(since date: Date) -> Int { Int(Date().timeIntervalSince(date) * 1000) }

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6 + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    }
}

struct MPVSpikeView: View {
    let url: URL
    var resume: Double?
    @Environment(\.dismiss) private var dismiss
    @State private var model = MPVSpikeModel()

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black.ignoresSafeArea()
            MPVLayerHost(layer: model.layer).ignoresSafeArea()
            Text(model.hud)
                .font(.system(size: 18, design: .monospaced)).foregroundStyle(.white)
                .padding(8).background(.black.opacity(0.55), in: .rect(cornerRadius: 6)).padding(40)
            #if os(iOS) || os(macOS)
            HStack(spacing: 24) {
                Button("−10s") { model.seek(by: -10) }
                Button("Play/Pause") { model.togglePause() }
                Button("+60s") { model.seek(by: 60) }
                Button("Close") { dismiss() }
            }
            .buttonStyle(.borderedProminent).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(40)
            #endif
        }
        #if os(tvOS)
        .focusable()
        .onPlayPauseCommand { model.togglePause() }
        .onMoveCommand { direction in
            switch direction {
            case .left: model.seek(by: -10)
            case .right: model.seek(by: 10)
            case .up: model.seek(by: 60)
            case .down: model.seek(by: -60)
            default: break
            }
        }
        .onExitCommand { dismiss() }
        #endif
        .onAppear { model.start(url: url, resume: resume) }
        .onDisappear { model.stop() }
    }
}

#if canImport(UIKit)
private final class MPVLayerView: UIView {
    let displayLayer: AVSampleBufferDisplayLayer
    init(layer: AVSampleBufferDisplayLayer) {
        displayLayer = layer
        super.init(frame: .zero)
        backgroundColor = .black
        self.layer.addSublayer(layer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }
}

private struct MPVLayerHost: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    func makeUIView(context: Context) -> MPVLayerView { MPVLayerView(layer: layer) }
    func updateUIView(_ view: MPVLayerView, context: Context) {}
}
#else
private final class MPVLayerView: NSView {
    let displayLayer: AVSampleBufferDisplayLayer
    init(layer: AVSampleBufferDisplayLayer) {
        displayLayer = layer
        super.init(frame: .zero)
        wantsLayer = true
        self.layer?.backgroundColor = .black
        self.layer?.addSublayer(layer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }
}

private struct MPVLayerHost: NSViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    func makeNSView(context: Context) -> MPVLayerView { MPVLayerView(layer: layer) }
    func updateNSView(_ view: MPVLayerView, context: Context) {}
}
#endif
#endif
