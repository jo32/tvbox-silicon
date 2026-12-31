import CoreML
import Foundation
import Observation
import os

/// Settings › Local Cache › Enhance Low-Bitrate Songs (#10307), off by default. While it is on, songs of 128 kbps and less
/// in the song cache get an enhanced copy beside them, one at a time in the background, which plays from the next time on.
/// The original is never changed. Switching it off deletes the copies.
@MainActor @Observable public final class MusicEnhancer {
    public static let shared = MusicEnhancer()
    public nonisolated static let key = "musicEnhance"

    /// Only with a Neural Engine: without one the network takes longer than the song itself (measured on a Mac's processor).
    public nonisolated static let isAvailable: Bool = {
        #if DEBUG
        // `-qaMusicEnhance 1` shows its settings in the simulator, which has none.
        if UserDefaults.standard.bool(forKey: "qaMusicEnhance") { return true }
        #endif
        return MLComputeDevice.allComputeDevices.contains { if case .neuralEngine = $0 { true } else { false } }
    }()

    /// This device needed longer than the song lasts: it isn't tried again until switched on anew.
    public private(set) var isTooSlow = false
    /// Goes up when a copy is made or the copies go, for pages that count them.
    public private(set) var changes = 0

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var failed: Set<String> = []
    @ObservationIgnored private let conditions = Conditions()

    public nonisolated static var isOn: Bool { isAvailable && UserDefaults.standard.bool(forKey: key) }

    /// The switch was changed, here, by the assistant or by a restored backup.
    public func settingChanged() {
        isTooSlow = false
        failed = []
        guard Self.isOn else {
            task?.cancel()
            task = nil
            MusicSongCache.shared.removeEnhanced()
            changes += 1
            Task { await MusicEnhanceModel.shared.close() }
            return
        }
        Task {
            // Asked for by hand: a download that failed before is tried again.
            _ = try? await AIUpscaleModels.shared.prepare(MusicEnhanceModel.modelID, retry: true)
            wake()
        }
    }

    /// A song was kept, or played: works through the ones without a copy.
    func wake() {
        guard Self.isOn, !isTooSlow, task == nil else { return }
        let run = Task { [weak self] in
            while !Task.isCancelled, let self, Self.isOn, let song = MusicSongCache.shared.nextToEnhance(excluding: self.failed) {
                guard await self.enhance(song), !Task.isCancelled else { break }
            }
            guard !Task.isCancelled else { return }
            self?.task = nil
        }
        task = run
    }

    /// False when the rest should wait too.
    private func enhance(_ song: MusicSongCache.Enhanceable) async -> Bool {
        guard let model = try? await AIUpscaleModels.shared.prepare(MusicEnhanceModel.modelID) else { return false }
        let started = Date(), conditions = conditions
        do {
            try await MusicEnhanceModel.shared.enhance(song.file, bitrate: song.bitrate, to: song.target, model: model) { conditions.allow }
            guard !Task.isCancelled else { try? FileManager.default.removeItem(at: song.target); return false }
            MusicSongCache.shared.enhanced(song)
            changes += 1
            Diagnostics.shared.record(.info, "music", "enhanced a \(song.bitrate) kbps song in \(Int(Date().timeIntervalSince(started))) s")
            return true
        } catch is CancellationError {
            return false
        } catch is MusicEnhanceModel.TooSlow {
            isTooSlow = true
            Diagnostics.shared.record(.info, "music", "enhancing takes longer than the song on this device: stopped")
            return false
        } catch {
            failed.insert(song.id)
            Diagnostics.shared.record(.warning, "music", "song not enhanced: \(Diagnostics.describe(error))")
            return true
        }
    }

    /// Whether the device has power, coolness and memory to spare now.
    final class Conditions: Sendable {
        private let quietUntil = OSAllocatedUnfairLock(initialState: Date.distantPast)
        private let source: any DispatchSourceMemoryPressure

        init() {
            source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
            source.setEventHandler { [quietUntil] in quietUntil.withLock { $0 = Date().addingTimeInterval(120) } }
            source.activate()
        }

        deinit { source.cancel() }

        var allow: Bool {
            #if os(iOS) || os(tvOS)
            // 0 when the system sets no limit (the simulator). It takes about 300 MB while it works.
            let left = os_proc_available_memory()
            let memory = left > 0 ? Int(left) : Int.max
            #else
            let memory = Int.max
            #endif
            let info = ProcessInfo.processInfo
            return Self.allows(lowPower: info.isLowPowerModeEnabled, thermal: info.thermalState, memory: memory,
                               pressure: quietUntil.withLock { $0 } > Date())
        }

        static func allows(lowPower: Bool, thermal: ProcessInfo.ThermalState, memory: Int, pressure: Bool) -> Bool {
            !lowPower && thermal.rawValue < ProcessInfo.ThermalState.serious.rawValue && memory > 600 << 20 && !pressure
        }
    }
}
