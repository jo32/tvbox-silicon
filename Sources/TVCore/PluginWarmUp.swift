import Foundation
import Network
import os

/// Opens the source the viewer watched last a few seconds after launch, before anyone asks for it (#3796). The first
/// request to a JAR source after launch starts the embedded JVM (about 1 s) and runs the spider's init (seconds more on
/// the interpreter: some hash a helper archive of several MB, then try to start it, which iOS refuses). Done ahead,
/// that request only waits for the source's own server.
///
/// Once per source and launch, on its own thread outside the request lanes, and only on a network that costs
/// nothing (an init may download its helper) with the device in a state for extra work. iOS and tvOS: the Mac's JVM
/// starts in a moment.
public enum PluginWarmUp {
    /// Lets launch and the first screen settle first.
    static let delay: Duration = .seconds(3)

    struct Conditions: Equatable {
        var lowPower: Bool
        var thermal: ProcessInfo.ThermalState
        /// Bytes the process may still allocate (`os_proc_available_memory`); the JVM reserves its heap.
        var availableMemory: Int
        /// Cellular, a personal hotspot, Low Data Mode, or no network at all.
        var metered: Bool

        var allowsWarmUp: Bool {
            !lowPower && thermal.rawValue < ProcessInfo.ThermalState.serious.rawValue && availableMemory >= 600 * 1024 * 1024 && !metered
        }
    }

    private static let opened = OSAllocatedUnfairLock(initialState: Set<String>())

    /// Sources whose requests run a JAR spider in the embedded JVM, as `PluginConversionAhead.archives` picks them.
    static func eligible(_ site: Site) -> Bool {
        site.runtime == .jar && !site.isBuiltIn && !site.native && !site.runsLitePort && site.api.hasPrefix("csp_")
    }

    /// Opens `client`'s source after `delay`, when it runs a JAR spider and the device allows it.
    public static func start(_ client: CatalogClient) {
        #if os(iOS) || os(tvOS)
        guard EmbeddedJarHost.available, eligible(client.site) else { return }
        let id = SourceHealth.key(client.site, origin: client.origin)
        guard opened.withLock({ $0.insert(id).inserted }) else { return }
        Task.detached(priority: .utility) {
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            let conditions = await current()
            guard conditions.allowsWarmUp else {
                Diagnostics.shared.record(.info, "jar.warm", "source=\(client.site.key) skipped lowPower=\(conditions.lowPower) metered=\(conditions.metered) thermal=\(conditions.thermal.rawValue)")
                opened.withLock { _ = $0.remove(id) }
                return
            }
            let began = ContinuousClock.now
            do {
                try await client.warmPlugin()
                Diagnostics.shared.record(.info, "jar.warm", String(format: "source=%@ opened in %.2fs", client.site.key, began.duration(to: .now).seconds))
            } catch {
                // The source reports its own failures when the viewer opens it.
                Diagnostics.shared.record(.info, "jar.warm", "source=\(client.site.key) failed: \(error.localizedDescription)")
            }
        }
        #endif
    }

    static func current() async -> Conditions {
        let info = ProcessInfo.processInfo
        #if os(iOS) || os(tvOS)
        // 0 when the system sets no limit (the simulator).
        let left = os_proc_available_memory()
        let available = left > 0 ? Int(left) : Int.max
        #else
        let available = Int.max
        #endif
        return Conditions(lowPower: info.isLowPowerModeEnabled, thermal: info.thermalState, availableMemory: available, metered: await metered())
    }

    /// The network path right now, from a monitor's first update. No update within two seconds counts as metered:
    /// this warm-up is skipped and `start` drops the source from `opened`, so a later start can retry, instead of
    /// the check (and the source's one warm-up) hanging for the rest of the launch.
    static func metered() async -> Bool {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let once = OSAllocatedUnfairLock(initialState: false)
            monitor.pathUpdateHandler = { path in
                guard once.withLock({ done in defer { done = true }; return !done }) else { return }
                monitor.cancel()
                continuation.resume(returning: path.status != .satisfied || path.isExpensive || path.isConstrained)
            }
            monitor.start(queue: DispatchQueue.global(qos: .utility))
            // Whichever of the first update and this timeout claims `once` resumes the continuation; the other
            // returns without resuming, so it is never resumed twice.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                guard once.withLock({ done in defer { done = true }; return !done }) else { return }
                monitor.cancel()
                continuation.resume(returning: true)
            }
        }
    }
}
