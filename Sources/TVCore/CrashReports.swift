import CrashSignal
import Foundation
#if canImport(MetricKit) && !os(tvOS)
import MetricKit
#endif

/// Crashes and hangs on iPhone, iPad and Mac, from MetricKit, which hands them over on a later launch; on iPhone and
/// iPad also how often the system ended the app, on screen and in the background (`exits`), and the processor time it
/// used (`usage`).
/// (tvOS has no MetricKit: `CrashSignal` keeps where a crash was there, and ErrorReports notices an exit while on screen,
/// which is all a stack overflow leaves.) Each becomes one
/// error for ErrorReports: what happened, then the crashed thread's frames as binary+offset, which
/// `atos` turns into code lines with that release's dSYM (build/release-*/<version>/dSYMs).
/// An uncaught Objective-C exception reaches MetricKit only as the run loop rethrowing it, with no reason,
/// so on every platform its name, reason and the frames that threw it are also kept for the next launch.
public final class CrashReports: NSObject, @unchecked Sendable {
    public static let shared = CrashReports()
    private var started = false
    /// On a Mac, the last exception the previous run threw on the main thread, when it didn't quit normally.
    var previousRunException: String?

    func start() {
        guard !started else { return }
        started = true
        if let message = try? String(contentsOf: Self.exceptionFile, encoding: .utf8) {
            try? FileManager.default.removeItem(at: Self.exceptionFile)
            Diagnostics.shared.record(.error, "crash", message)
            // The abort that followed says nothing more.
            try? FileManager.default.removeItem(at: Self.signalFile)
        }
        #if os(tvOS)
        if let text = try? String(contentsOf: Self.signalFile, encoding: .utf8) {
            try? FileManager.default.removeItem(at: Self.signalFile)
            if let message = Self.signalled(text) { Diagnostics.shared.record(.error, "crash", message) }
        }
        try? FileManager.default.createDirectory(at: Diagnostics.shared.directory, withIntermediateDirectories: true)
        crash_signal_install(Self.signalFile.path, Self.ownOrigin)
        #endif
        reportJavaRuntimeErrors()
        Self.exceptionPath = Self.exceptionFile.path
        Self.previousHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            CrashReports.keep(exception)
            CrashReports.previousHandler?(exception)
        }
        #if os(macOS)
        watchMainThreadExceptions()
        #endif
        #if canImport(MetricKit) && !os(tvOS)
        MXMetricManager.shared.add(self)
        #endif
    }

    private static var exceptionFile: URL { Diagnostics.shared.directory.appendingPathComponent("uncaught-exception.txt") }
    private static var signalFile: URL { Diagnostics.shared.directory.appendingPathComponent("crash-signal.txt") }
    private static var ownOrigin: String { "app=\(ErrorReports.bundleValue("CFBundleShortVersionString")) (\(ErrorReports.bundleValue("CFBundleVersion")))" }
    // Set once in start(), before the handler that reads them.
    nonisolated(unsafe) private static var exceptionPath: String?
    nonisolated(unsafe) private static var previousHandler: (@convention(c) (NSException) -> Void)?

    /// Runs just before the app aborts, so it only writes a file; the next launch reports it.
    private static func keep(_ exception: NSException) {
        guard let exceptionPath else { return }
        let message = uncaught(name: exception.name.rawValue, reason: exception.reason,
                               frames: frames(exception.callStackReturnAddresses.map(\.uintValue)),
                               executable: Bundle.main.infoDictionary?["CFBundleExecutable"] as? String ?? "",
                               origin: ownOrigin)
        let file = URL(fileURLWithPath: exceptionPath)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(message.utf8).write(to: file, options: .atomic)
    }

    /// An uncaught exception, in the shape of a MetricKit crash: named by where the app's code threw it.
    static func uncaught(name: String, reason: String?, frames: [String], executable: String, origin: String) -> String {
        var lines = ["crash uncaught \(name) in \(place(frames, executable: executable))"]
        if let reason { lines.append("reason: " + String(reason.prefix(reasonLimit))) }
        lines.append(origin)
        lines.append(contentsOf: kept(frames, executable: executable, room: room(after: lines)))
        return lines.joined(separator: "\n")
    }

    /// What `CrashSignal` kept of a crash, in the shape of a MetricKit crash; nil for a file cut off before the signal.
    static func signalled(_ text: String, executable: String = Bundle.main.infoDictionary?["CFBundleExecutable"] as? String ?? "") -> String? {
        let all = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard all.count >= 4, all[1].hasPrefix("signal 0x"), let number = Int(all[1].dropFirst(9), radix: 16),
              all[2].hasPrefix("address "), all[3].hasPrefix("thread ") else { return nil }
        let frames = all.dropFirst(4).filter { $0.contains("+0x") }
        var lines = ["crash \(signal(number)) in \(place(frames, executable: executable))", "\(all[2]) \(all[3])", all[0]]
        lines.append(contentsOf: kept(frames, executable: executable, room: room(after: lines)))
        return lines.joined(separator: "\n")
    }

    /// Return addresses as "binary+0xoffset" from the binary's load address, like MetricKit's frames.
    static func frames(_ addresses: [UInt]) -> [String] {
        addresses.map { address in
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0, let base = info.dli_fbase, let path = info.dli_fname else {
                return "?+0x\(String(address, radix: 16))"
            }
            return "\(URL(fileURLWithPath: String(cString: path)).lastPathComponent)+0x\(String(address - UInt(bitPattern: base), radix: 16))"
        }
    }

    /// One (category, message) per crash or hang in a MetricKit diagnostic payload's JSON.
    /// `lastException`: on a Mac, the last exception the previous run threw on the main thread, for a trap AppKit
    /// made of one (see `watchMainThreadExceptions`).
    static func summaries(_ json: Data, executable: String = Bundle.main.infoDictionary?["CFBundleExecutable"] as? String ?? "",
                          lastException: String? = nil) -> [(category: String, message: String)] {
        guard let payload = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return [] }
        var found: [(String, String)] = []
        for crash in payload["crashDiagnostics"] as? [[String: Any]] ?? [] {
            let meta = crash["diagnosticMetaData"] as? [String: Any] ?? [:]
            let frames = Self.frames(crash["callStackTree"])
            let reason = meta["exceptionReason"] as? [String: Any]
            let kind = (reason?["exceptionName"] as? String) ?? Self.exception((meta["exceptionType"] as? NSNumber)?.intValue)
            var lines = ["crash \(kind) \(Self.signal((meta["signal"] as? NSNumber)?.intValue)) in \(Self.place(frames, executable: executable))"]
            if let message = reason?["composedMessage"] as? String { lines.append("reason: " + String(message.prefix(Self.reasonLimit))) }
            if let termination = meta["terminationReason"] as? String { lines.append("termination: " + Self.termination(termination)) }
            lines.append(Self.origin(meta))
            var after: [String] = []
            if reason == nil, let lastException, frames.first?.hasPrefix("AppKit+") == true {
                after.append("last main-thread exception before it: " + lastException)
            }
            lines.append(contentsOf: Self.kept(frames, executable: executable, room: Self.room(after: lines + after)))
            found.append(("crash", (lines + after).joined(separator: "\n")))
        }
        for hang in payload["hangDiagnostics"] as? [[String: Any]] ?? [] {
            let meta = hang["diagnosticMetaData"] as? [String: Any] ?? [:]
            // A hang's stack comes outermost first (the thread's start, then `main`...), a crash's innermost first. The
            // group stays named by the app frame nearest the start, as before (for the main thread, `main`), so hang groups
            // keep their signatures; the frames below are turned innermost first, where the main thread was waiting.
            let outermostFirst = Self.frames(hang["callStackTree"])
            var lines = ["hang in \(Self.place(outermostFirst, executable: executable))"]
            lines.append("duration \(meta["hangDuration"] as? String ?? "-") " + Self.origin(meta))
            lines.append(contentsOf: Self.kept(Array(outermostFirst.reversed()), executable: executable, room: Self.room(after: lines)))
            found.append(("hang", lines.joined(separator: "\n")))
        }
        return found
    }

    /// How iOS ended the app over a day (MetricKit's exit counts), one message for each way other than a normal exit.
    /// A kill for memory and an `exit()` leave no crash diagnostic, so these counts are what tell them apart behind
    /// "Quit unexpectedly while on screen" (issue #159); in the background (music playing on, a download finishing),
    /// a kill by the watchdog, for CPU or memory, or for a file lock held while suspended leaves nothing else at all.
    /// The first line names the group (one per way and place, whatever the count or version); the second has the count
    /// and the build MetricKit says it was measured on. Only counts and the app's version: nothing about the person.
    static func exits(_ counts: [(kind: String, count: Int)], origin: String, background: Bool = false) -> [String] {
        let place = background ? "Ended in the background" : "Ended on screen"
        return counts.filter { $0.count > 0 }.map { "\(place): \($0.kind) (MetricKit)\ncount=\($0.count) \(origin)" }
    }

    /// One MetricKit metric payload's exit counts (a day, usually), on screen and in the background, by way.
    struct ExitCounts {
        var origin: String
        var onScreen: [(kind: String, count: Int)]
        var background: [(kind: String, count: Int)]
    }

    /// The exit messages for one delivery of payloads. A delivery can hold several days; the same way on the same build
    /// is summed into one message, as the reports keep only the last message of a group they count again.
    static func exits(_ days: [ExitCounts]) -> [String] {
        var origins: [String] = []
        var summed: [String: ExitCounts] = [:]
        func add(_ counts: [(kind: String, count: Int)], to total: [(kind: String, count: Int)]) -> [(kind: String, count: Int)] {
            var total = total
            for (kind, count) in counts {
                if let index = total.firstIndex(where: { $0.kind == kind }) { total[index].count += count } else { total.append((kind, count)) }
            }
            return total
        }
        for day in days {
            guard var total = summed[day.origin] else { origins.append(day.origin); summed[day.origin] = day; continue }
            total.onScreen = add(day.onScreen, to: total.onScreen)
            total.background = add(day.background, to: total.background)
            summed[day.origin] = total
        }
        return origins.compactMap { summed[$0] }.flatMap {
            exits($0.onScreen, origin: $0.origin) + exits($0.background, origin: $0.origin, background: true)
        }
    }

    /// One MetricKit metric payload's processor time and time of use (a day, usually), in seconds.
    struct Usage {
        var origin: String
        var cpu: Double
        var gpu: Double
        var screen: Double
        /// Playing sound in the background: music, podcasts, read aloud.
        var audio: Double
    }

    /// How much processor time the app took for how long it was used, so builds can be compared for battery on people's
    /// own devices (`Scripts/error-reports.py --battery`). Not an error; it travels with them, as the exit counts do.
    /// Days of one build are summed. Under ten minutes of use says nothing, as opening the app outweighs the rest.
    static func usage(_ days: [Usage]) -> [String] {
        var origins: [String] = []
        var summed: [String: Usage] = [:]
        for day in days {
            guard var total = summed[day.origin] else { origins.append(day.origin); summed[day.origin] = day; continue }
            total.cpu += day.cpu; total.gpu += day.gpu; total.screen += day.screen; total.audio += day.audio
            summed[day.origin] = total
        }
        return origins.compactMap { summed[$0] }.filter { $0.cpu > 0 && $0.screen + $0.audio >= 600 }.map {
            "Processor time (MetricKit)\ncpu=\(Int($0.cpu)) gpu=\(Int($0.gpu)) screen=\(Int($0.screen)) audio=\(Int($0.audio)) \($0.origin)"
        }
    }

    /// The version that crashed: payloads arrive on a later launch, maybe after an update.
    private static func origin(_ meta: [String: Any]) -> String {
        "app=\(meta["appVersion"] as? String ?? "-") (\(meta["appBuildVersion"] as? String ?? "-")) \(meta["platformArchitecture"] as? String ?? "")"
    }

    /// The first frame in the app's own binary: where a crash is usually fixed. It names the group.
    private static func place(_ frames: [String], executable: String) -> String {
        frames.first { !executable.isEmpty && $0.hasPrefix(executable + "+") } ?? frames.first ?? "-"
    }

    /// The most the server keeps of a message (Services/error-reports), as `ErrorReports.scrub` does.
    static let messageLimit = 1000
    /// An exception's reason, or the system's, is cut to this so frames still fit.
    static let reasonLimit = 400

    /// Characters left for frames below `lines`, with a little to spare.
    static func room(after lines: [String]) -> Int {
        max(0, messageLimit - 16 - lines.reduce(0) { $0 + $1.count + 1 })
    }

    /// The frames that fit in `room` characters (one line each), innermost first, in stack order with "…" where some
    /// are left out: first the 12 innermost, then each frame in the app's own binary with the two frames it called,
    /// then more of the innermost. A trap inside SwiftUI or AppKit is often far above the app's code that set it off
    /// (97aa0c0fd29c and beca6c862a9a in 1.7.7 (77)), and the 16 frames kept before, after a long termination
    /// reason, were cut off at 1000 characters with no app frame left (33aa354b296e, ad4b5caf792f in 1.7.7 (89)).
    static func kept(_ frames: [String], executable: String, room: Int = messageLimit) -> [String] {
        let own = executable.isEmpty ? [] : frames.indices.filter { frames[$0].hasPrefix(executable + "+") }
        let order = Array(frames.indices.prefix(12)) + own.flatMap { [$0 - 2, $0 - 1, $0] } + Array(frames.indices.dropFirst(12))
        var chosen = Set<Int>()
        var used = 0
        for index in order where frames.indices.contains(index) && !chosen.contains(index) {
            // Each line, and the "…" that may come before it.
            let cost = frames[index].count + 3
            guard used + cost <= room else { continue }
            chosen.insert(index); used += cost
        }
        var lines: [String] = []
        var previous = -1
        for index in chosen.sorted() {
            if index != previous + 1 { lines.append("…") }
            lines.append(frames[index]); previous = index
        }
        return lines
    }

    /// RunningBoard's termination reason on one line: what it ended the app for, the watchdog's event and visibility,
    /// CPU use and thermal state, without the app's identifier and process number. It ran to 600 characters over
    /// a dozen lines, which left a watchdog report no room for frames (33aa354b296e).
    static func termination(_ text: String) -> String {
        let rules: [(String, String)] = [
            (#"^\s*<RBSTerminateContext\|\s*"#, ""),
            (#"\s*reportType:[^>]*>\s*$"#, ""),
            (#"\[?app<[^>]*>(?::\d+)?\]?"#, "app"),
            (#"WatchdogCPUStatistics:\s*\(\s*"Elapsed total CPU time \(seconds\): [\d.]+ \(user [\d.]+, system [\d.]+\), (\d+)% CPU",\s*"Elapsed application CPU time \(seconds\): [\d.]+, (\d+)% CPU"\s*\)"#,
             "cpu=$1% app-cpu=$2%"),
            (#"ThermalInfo:\s*\(\s*"Thermal Level:\s*\d+",\s*"Thermal State:\s*(\w+)"\s*\)"#, "thermal=$1"),
            (#"\s+"#, " "),
        ]
        let line = rules.reduce(text) { result, rule in
            result.replacingOccurrences(of: rule.0, with: rule.1, options: .regularExpression)
        }
        return String(line.trimmingCharacters(in: .whitespaces).prefix(reasonLimit))
    }

    /// The attributed thread's frames, innermost first, as "binary+0xoffset".
    private static func frames(_ tree: Any?) -> [String] {
        let stacks = (tree as? [String: Any])?["callStacks"] as? [[String: Any]] ?? []
        let stack = stacks.first { $0["threadAttributed"] as? Bool == true } ?? stacks.first
        // A crash has one frame at each level; a hang's sampled stack may branch: follow the most sampled.
        func heaviest(_ frames: Any?) -> [String: Any]? {
            (frames as? [[String: Any]])?.max { ($0["sampleCount"] as? NSNumber)?.intValue ?? 0 < ($1["sampleCount"] as? NSNumber)?.intValue ?? 0 }
        }
        var frame = heaviest(stack?["callStackRootFrames"])
        var result: [String] = []
        while let current = frame, result.count < 256 {
            let offset = (current["offsetIntoBinaryTextSegment"] as? NSNumber)?.uint64Value ?? 0
            result.append("\(current["binaryName"] as? String ?? "?")+0x\(String(offset, radix: 16))")
            frame = heaviest(current["subFrames"])
        }
        return result
    }

    private static func exception(_ type: Int?) -> String {
        switch type {
        case 1: "EXC_BAD_ACCESS"
        case 2: "EXC_BAD_INSTRUCTION"
        case 3: "EXC_ARITHMETIC"
        case 5: "EXC_SOFTWARE"
        case 6: "EXC_BREAKPOINT"
        case 10: "EXC_CRASH"
        case 11: "EXC_RESOURCE"
        case 12: "EXC_GUARD"
        case let type?: "exception \(type)"
        case nil: "exception"
        }
    }

    private static func signal(_ number: Int?) -> String {
        switch number {
        case 4: "SIGILL"
        case 5: "SIGTRAP"
        case 6: "SIGABRT"
        case 9: "SIGKILL"
        case 10: "SIGBUS"
        case 11: "SIGSEGV"
        case let number?: "signal \(number)"
        case nil: ""
        }
    }
}

/// A fatal error inside the embedded Java runtime (iPhone, iPad, Apple TV) ends the app through its abort hook, so every
/// one of them was the same crash, named by that hook (ce435f5f1cfd), and what went wrong was only in the runtime's own
/// log on the device. The runtime now writes its error report to Caches (`-XX:ErrorFile`, AppleRuntime.m); the next launch
/// reports what it says went wrong and the frames it was in (Java methods and runtime functions), and deletes it.
extension CrashReports {
    /// Matches `-XX:ErrorFile` in AppleRuntime.m: "embedded-jvm-fatal-<version>_<build>-<pid>.log".
    static let javaErrorPrefix = "embedded-jvm-fatal-"

    func reportJavaRuntimeErrors() {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let names = try? FileManager.default.contentsOfDirectory(atPath: caches.path) else { return }
        for name in names where name.hasPrefix(Self.javaErrorPrefix) && name.hasSuffix(".log") {
            let file = caches.appendingPathComponent(name)
            // The report runs to hundreds of kilobytes (every thread, the memory map); what matters is at the top.
            let head = (try? FileHandle(forReadingFrom: file)).flatMap { handle in
                defer { try? handle.close() }
                return try? handle.read(upToCount: 64 * 1024)
            }
            try? FileManager.default.removeItem(at: file)
            guard let head, let message = Self.javaError(String(decoding: head, as: UTF8.self), file: name) else { continue }
            Diagnostics.shared.record(.error, "crash", message)
        }
    }

    /// The crash report for a Java runtime error report (hs_err): the error, the frame it names, then the thread's frames.
    static func javaError(_ text: String, file: String) -> String? {
        let all = text.components(separatedBy: "\n")
        let header = all.prefix { $0.hasPrefix("#") }
        var errors: [String] = []
        var problematic: String?
        for (index, line) in header.enumerated() {
            if line.hasPrefix("# Problematic frame:"), index + 1 < header.count {
                problematic = String(header[header.startIndex + index + 1].dropFirst(2)).trimmingCharacters(in: .whitespaces)
            } else if (line.hasPrefix("#  ") && !line.contains("://")) || line.hasPrefix("# Native memory allocation") {
                errors.append(String(line.dropFirst(2).trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: #",? pid=\d+, tid=\d+"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #" at pc=0x[0-9a-fA-F]+"#, with: "", options: .regularExpression)
                    // A source path from the machine the runtime was built on: its file name is enough.
                    .replacingOccurrences(of: #"\((?:[^()\s]*/)([^/()\s]+:\d+)\)"#, with: "($1)", options: .regularExpression)
                    .prefix(200)))
            }
        }
        guard let error = errors.first else { return nil }
        // "V  [TVBox-iOS+0x2f76a30]  VMError::report_and_die(...)+0x7c" names it by its function, as builds move offsets.
        let function = problematic.map {
            $0.replacingOccurrences(of: #"^\S+\s+\[[^\]]*\]\s*"#, with: "", options: .regularExpression)
              .replacingOccurrences(of: #"\+0x[0-9a-f]+$"#, with: "", options: .regularExpression)
        }
        var lines = ["crash java runtime \(error)" + (function.map { $0.isEmpty ? "" : " in " + String($0.prefix(120)) } ?? "")]
        lines.append(contentsOf: errors.dropFirst().prefix(3))
        if let problematic { lines.append("frame: " + String(problematic.prefix(200))) }
        // "embedded-jvm-fatal-1.8.52_91-1234.log": the version that wrote it, which may be older than this one.
        if let version = file.firstMatch(of: /fatal-([^_]+)_([^-]+)-/) { lines.append("app=\(version.1) (\(version.2))") }
        // The native frames, Java frames included; else the Java frames alone.
        func section(_ title: String) -> [String] {
            guard let start = all.firstIndex(where: { $0.hasPrefix(title) }) else { return [] }
            return all[(start + 1)...].prefix { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .filter { $0.range(of: #"^[jJAvVC] "#, options: .regularExpression) != nil }
                .map { String($0.prefix(160)) }
        }
        let native = section("Native frames:")
        let frames = native.count >= 2 ? native : section("Java frames:")
        var room = Self.room(after: lines)
        for frame in frames {
            guard frame.count + 1 <= room else { break }
            lines.append(frame); room -= frame.count + 1
        }
        return lines.joined(separator: "\n")
    }
}

#if os(macOS)
/// AppKit catches an exception thrown while it lays out a window (the display cycle's Update Constraints pass) and ends
/// the app with a trap of its own, `+[NSApplication _crashOnException:]`: the uncaught-exception handler never runs, and
/// MetricKit's report has only AppKit frames under `main`, no reason. That is the most common Mac crash (ten Macs on
/// builds 66 to 77). So the last exception thrown on the main thread is written down as it is thrown, the file goes at
/// a normal quit, and a launch that finds it adds it to the trap MetricKit then reports.
extension CrashReports {
    private static var lastExceptionFile: URL { Diagnostics.shared.directory.appendingPathComponent("last-main-exception.txt") }
    // Set once in watchMainThreadExceptions(), before the preprocessor that reads them; written on the main thread only.
    nonisolated(unsafe) private static var lastExceptionPath: String?
    nonisolated(unsafe) private static var lastExceptionNoted: String?
    nonisolated(unsafe) private static var previousPreprocessor: objc_exception_preprocessor?

    func watchMainThreadExceptions() {
        let file = Self.lastExceptionFile
        previousRunException = try? String(contentsOf: file, encoding: .utf8)
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        Self.lastExceptionPath = file.path
        Self.previousPreprocessor = objc_setExceptionPreprocessor { object in
            if Thread.isMainThread, let exception = object as? NSException { CrashReports.note(exception) }
            return CrashReports.previousPreprocessor?(object) ?? object
        }
        // NSApplication.willTerminateNotification, by name: TVCore doesn't link AppKit.
        NotificationCenter.default.addObserver(forName: .init("NSApplicationWillTerminateNotification"), object: nil, queue: nil) { _ in
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Name, reason and the app's own frames where it was thrown; most exceptions are caught, so it stays a file
    /// write, and the same one again writes nothing.
    private static func note(_ exception: NSException) {
        guard let path = lastExceptionPath else { return }
        let executable = Bundle.main.infoDictionary?["CFBundleExecutable"] as? String ?? ""
        let own = frames(Thread.callStackReturnAddresses.map(\.uintValue)).filter { $0.hasPrefix(executable + "+") }.prefix(12)
        let message = (["\(exception.name.rawValue): \(exception.reason.map { String($0.prefix(500)) } ?? "-")"] + own)
            .joined(separator: "\n")
        guard message != lastExceptionNoted else { return }
        lastExceptionNoted = message
        try? Data(message.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
#endif

#if canImport(MetricKit) && !os(tvOS)
extension CrashReports: MXMetricManagerSubscriber {
    public func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let lastException = previousRunException
        previousRunException = nil
        for payload in payloads {
            for summary in Self.summaries(payload.jsonRepresentation(), lastException: lastException) {
                Diagnostics.shared.record(.error, summary.category, summary.message)
            }
        }
    }

    #if os(iOS)
    public func didReceive(_ payloads: [MXMetricPayload]) {
        let days = payloads.compactMap { payload -> ExitCounts? in
            guard let exits = payload.applicationExitMetrics else { return nil }
            let screen = exits.foregroundExitData, back = exits.backgroundExitData
            return ExitCounts(
                // The day's latest build: after an update that day, the exits may be the older build's (the crash of 101
                // on iOS 18 was counted under 102 to 104).
                origin: "app=\(payload.latestApplicationVersion) (\(payload.metaData?.applicationBuildVersion ?? "-"))"
                    + (payload.includesMultipleApplicationVersions ? " updated that day" : ""),
                onScreen: [
                    ("memory limit", screen.cumulativeMemoryResourceLimitExitCount), ("abnormal exit", screen.cumulativeAbnormalExitCount),
                    ("watchdog", screen.cumulativeAppWatchdogExitCount), ("bad access", screen.cumulativeBadAccessExitCount),
                    ("illegal instruction", screen.cumulativeIllegalInstructionExitCount)],
                // Memory pressure: the system reclaimed the app in the background, as it does suspended apps. Kept, as one
                // playing music isn't suspended, and a larger footprint makes it come sooner.
                background: [
                    ("memory limit", back.cumulativeMemoryResourceLimitExitCount), ("memory pressure", back.cumulativeMemoryPressureExitCount),
                    ("CPU limit", back.cumulativeCPUResourceLimitExitCount), ("watchdog", back.cumulativeAppWatchdogExitCount),
                    ("abnormal exit", back.cumulativeAbnormalExitCount), ("bad access", back.cumulativeBadAccessExitCount),
                    ("illegal instruction", back.cumulativeIllegalInstructionExitCount),
                    ("suspended with locked file", back.cumulativeSuspendedWithLockedFileExitCount),
                    ("background task timeout", back.cumulativeBackgroundTaskAssertionTimeoutExitCount)])
        }
        // A day with an update in it can't be told apart by build.
        let usage = payloads.filter { !$0.includesMultipleApplicationVersions }.compactMap { payload -> Usage? in
            guard let cpu = payload.cpuMetrics, let time = payload.applicationTimeMetrics else { return nil }
            func seconds(_ duration: Measurement<UnitDuration>?) -> Double { duration?.converted(to: .seconds).value ?? 0 }
            return Usage(origin: "app=\(payload.latestApplicationVersion) (\(payload.metaData?.applicationBuildVersion ?? "-"))",
                         cpu: seconds(cpu.cumulativeCPUTime), gpu: seconds(payload.gpuMetrics?.cumulativeGPUTime),
                         screen: seconds(time.cumulativeForegroundTime), audio: seconds(time.cumulativeBackgroundAudioTime))
        }
        for message in Self.exits(days) + Self.usage(usage) {
            Diagnostics.shared.record(.error, "app", message)
        }
    }
    #endif
}
#endif
