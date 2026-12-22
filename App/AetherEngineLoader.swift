import Foundation
import TVCore
#if canImport(UIKit)
import UIKit
#endif

/// AetherEngine, the third player engine (`Docs/aether-engine.md`, issue #6588): the YXAether framework, loaded the
/// first time a video plays in it. The app ships the framework but never links it (`AetherBridging`), so a device
/// below iOS / tvOS 17.4, a build without it (`AETHER=0`, which compiles this with `NO_AETHER`), or a framework that
/// wouldn't load simply doesn't offer the engine, and mpv plays its files (`PlayerEngine.applying(aetherRuns:)`),
/// except below tvOS 17.4, where a saved choice counts as Automatic (`mpvStandsInForAether`).
@MainActor enum AetherEngineLoader {
    /// The framework is in the app, the system is new enough for it, and it hasn't failed to load.
    static var isAvailable: Bool {
        #if NO_AETHER
        return false
        #else
        guard #available(iOS 17.4, tvOS 17.4, macOS 15, *) else { return false }
        return !loadFailed && frameworkURL != nil
        #endif
    }

    /// Whether mpv plays a saved AetherEngine choice where AetherEngine can't run. Not on Apple TVs below tvOS 17.4: mpv
    /// was never tried on a real one (it aborted at audio start on the tvOS 17.2 simulator), so there it stays Automatic.
    static var mpvStandsInForAether: Bool {
        #if os(tvOS)
        if #available(tvOS 17.4, *) { return true }
        return false
        #else
        return true
        #endif
    }

    /// YXAether couldn't be loaded (or `-qaAetherFail load`): it isn't offered again until the app starts again.
    private static var loadFailed = false

    /// A new player, or nil (logged) when the framework can't be loaded here.
    static func make() -> AetherBridging? {
        #if NO_AETHER
        Diagnostics.shared.record(.warning, "aether", "not in this build (AETHER=0)")
        return nil
        #else
        #if DEBUG
        // `-qaAetherFail load`: as if the framework couldn't be loaded, to check the fall back to mpv.
        if UserDefaults.standard.string(forKey: "qaAetherFail") == "load" {
            Diagnostics.shared.record(.warning, "aether", "qa: not loading the framework")
            loadFailed = true
            return nil
        }
        #endif
        if !attempted { attempted = true; bridgeType = load() as? NSObject.Type; loadFailed = bridgeType == nil }
        guard let bridgeType else { return nil }
        let object = bridgeType.init()
        guard let bridge = object as? AetherBridging else {
            Diagnostics.shared.record(.error, "aether", "YXAetherBridge is not an AetherBridging")
            loadFailed = true
            return nil
        }
        guard bridge.isReady else {
            Diagnostics.shared.record(.error, "aether", "the engine could not be made")
            return nil
        }
        return bridge
        #endif
    }

    #if !NO_AETHER
    private static var frameworkURL: URL? {
        guard let folder = Bundle.main.privateFrameworksURL else { return nil }
        let url = folder.appendingPathComponent("YXAether.framework")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private static var attempted = false
    private static var bridgeType: NSObject.Type?

    private static func load() -> AnyClass? {
        guard isAvailable, let url = frameworkURL else {
            Diagnostics.shared.record(.warning, "aether", "not available on this system")
            return nil
        }
        let began = Date()
        guard let bundle = Bundle(url: url) else {
            Diagnostics.shared.record(.error, "aether", "no bundle at \(url.lastPathComponent)")
            return nil
        }
        do { try bundle.loadAndReturnError() } catch {
            Diagnostics.shared.failure("aether", "load framework", error)
            return nil
        }
        let type: AnyClass? = NSClassFromString("YXAetherBridge")
        Diagnostics.shared.record(type == nil ? .error : .info, "aether", "framework loaded ms=\(Int(Date().timeIntervalSince(began) * 1000)) class=\(type != nil)")
        return type
    }
    #endif
}

extension PlayerEngine {
    /// The engines the Player Engine menu offers here: AetherEngine only where it can run.
    @MainActor static var offered: [PlayerEngine] { offered(aetherRuns: AetherEngineLoader.isAvailable) }

    /// The engine picked, as the menu shows it and it plays here: AetherEngine picked where it can't run is mpv
    /// (Automatic below tvOS 17.4).
    @MainActor static var chosen: PlayerEngine {
        current.applying(aetherRuns: AetherEngineLoader.isAvailable, mpvStandsIn: AetherEngineLoader.mpvStandsInForAether)
    }

    /// `chosen`, with the QA override.
    @MainActor static var effective: PlayerEngine {
        var engine = current
        #if DEBUG
        // `-qaEngine aether`: as if AetherEngine were picked, for QA.
        if UserDefaults.standard.string(forKey: "qaEngine") == "aether" { engine = .aether }
        #endif
        return engine.applying(aetherRuns: AetherEngineLoader.isAvailable, mpvStandsIn: AetherEngineLoader.mpvStandsInForAether)
    }
}

/// The repackager's source (`RemuxSource`) as AetherEngine's bytes: each read is a task the engine's reader waits for.
final class AetherRemuxSource: NSObject, AetherByteSource, @unchecked Sendable {
    #if DEBUG
    private static let qaFailsReads = UserDefaults.standard.string(forKey: "qaAetherFail") == "read"
    #endif
    let source: RemuxSource
    private let lock = NSLock()
    private var reads: [Int: Task<Void, Never>] = [:]
    private var next = 0
    private var closed = false
    /// The most one read asks the source for: the engine asks for its buffer size, a cloud stream reads ahead on its own.
    private static let largestRead = 1 << 20

    init(_ source: RemuxSource) { self.source = source }

    var length: Int64 { source.length }

    func read(at offset: Int64, count: Int, done: @escaping @Sendable (Data?) -> Void) -> Int {
        let ticket = lock.withLock { () -> Int in next += 1; return next }
        let wanted = max(1, min(count, Self.largestRead))
        #if DEBUG
        // `-qaAetherFail read`: every read fails, so the engine fails to open the file (the fall back to AVPlayer).
        if Self.qaFailsReads { done(nil); return ticket }
        #endif
        // Create and register while holding the lock: an immediately-completing read can start now, but its
        // cleanup cannot pass this lock until the handle is in `reads`. Never call `done` while holding it.
        let registered = lock.withLock { () -> Bool in
            guard !closed else { return false }
            let task = Task { [source, weak self] in
                var data: Data?
                do {
                    try Task.checkCancellation()
                    data = try await source.read(at: offset, count: wanted)
                } catch {
                    if !(error is CancellationError), !Task.isCancelled { Diagnostics.shared.failure("aether", "source read at=\(offset)", error) }
                }
                if let self { self.finishRead(ticket, data: data, done: done) } else { done(nil) }
            }
            reads[ticket] = task
            return true
        }
        if !registered { done(nil) }
        return ticket
    }

    func cancelRead(_ ticket: Int) {
        // Cancellation may race task completion. Removing first determines the winner; cancel outside the lock.
        lock.withLock { reads.removeValue(forKey: ticket) }?.cancel()
    }

    private func finishRead(_ ticket: Int, data: Data?, done: @escaping @Sendable (Data?) -> Void) {
        let result = lock.withLock { () -> Data? in
            guard reads.removeValue(forKey: ticket) != nil, !closed, !Task.isCancelled else { return nil }
            return data
        }
        done(result)
    }

    /// Ends every read still running, rejects later reads, and closes the source once (the player stopped).
    func close() {
        let (running, shouldClose) = lock.withLock { () -> ([Task<Void, Never>], Bool) in
            guard !closed else { return ([], false) }
            closed = true
            let running = Array(reads.values)
            reads = [:]
            return (running, true)
        }
        running.forEach { $0.cancel() }
        guard shouldClose else { return }
        Task { [source] in await source.close() }
    }
}

extension SubtitleStyle {
    /// The saved style for the subtitles AetherEngine's view draws (`AetherBridging.setSubtitleStyle`): the letters'
    /// height as a share of the picture's, their place, colour, background, bold and italic.
    var aetherStyle: [String: Any] {
        let style = effectiveTextStyle
        func rgba(_ value: RGBA, alpha: Double) -> [Double] {
            let value = value.clamped
            return [value.red, value.green, value.blue, min(max(alpha, 0), 1)]
        }
        let text = style.foregroundRGBA, box = style.backgroundRGBA
        // The lines' foot, as for mpv (`mpvProperties`): where the viewer put it, or a margin above the bottom.
        let foot = style.y + (1 - style.y) * style.size / 100 * 1.25
        return [
            "height": style.size / 100,
            "lift": followsSourcePosition ? 0.06 : min(max(1 - foot, 0), 0.9),
            "color": rgba(text, alpha: text.alpha * style.opacity),
            "background": rgba(box, alpha: box.alpha * style.opacity),
            "bold": style.bold, "italic": style.italic,
        ]
    }
}
