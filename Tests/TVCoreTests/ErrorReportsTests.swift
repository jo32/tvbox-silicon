import Foundation
import Testing
@testable import TVCore

@Test func errorReportsKeepOnlyHostsAndDropPersonalPaths() {
    let scrubbed = ErrorReports.scrub("failed https://user:pw@cdn.example.com:8443/token/abc/movie.m3u8 and rtmp://live.example.org/app/key "
        + "at /Users/alice/Library/x.json, /var/mobile/Containers/Data/Application/0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0/tmp, "
        + "nas 192.168.1.20:5000, proxy 127.0.0.1")
    #expect(scrubbed == "failed https://cdn.example.com:8443 and rtmp://live.example.org at ~/Library/x.json, ~/tmp, nas <lan>:5000, proxy 127.0.0.1")
    #expect(ErrorReports.scrub(String(repeating: "x", count: 3000)).count == 1000)
}

@Test func errorReportsGroupOneBugAcrossVaryingDetails() {
    let a = ErrorReports.groupKey("cloud.stream", "chunk=12 status=503 bytes=0")
    let b = ErrorReports.groupKey("cloud.stream", "chunk=40 status=503 bytes=1024\nstack line")
    #expect(a == b)
    #expect(a != ErrorReports.groupKey("player", "chunk=12 status=503 bytes=0"))
    #expect(ErrorReports.groupKey("x", "id 9f86d081884c7d65 done") == ErrorReports.groupKey("x", "id 0a1b2c3d4e5f6a7b done"))
}

@Test func errorReportsCollectOnlyErrorsAfterStartAndForgetWhenOff() async throws {
    let suite = "error-reports-test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer { try? FileManager.default.removeItem(at: directory) }
    let reports = ErrorReports(defaults: defaults, directory: directory)
    let entry = { (level: LogLevel, message: String) in LogEntry(id: UUID(), date: Date(), level: level, category: "jar.timeout", message: message) }

    reports.collect([entry(.error, "before start")])
    await reports.start()  // no `qaErrorReports`, so a debug build never sends
    reports.collect([entry(.error, "timeout seconds=30"), entry(.error, "timeout seconds=45"), entry(.warning, "slow")])
    reports.save()
    let saved = try JSONDecoder().decode([String: ErrorReports.Group].self, from: Data(contentsOf: directory.appendingPathComponent("error-reports.json")))
    #expect(saved.count == 1)
    #expect(saved.values.first?.count == 2)
    #expect(saved.values.first?.message == "timeout seconds=45")

    defaults.set(false, forKey: ErrorReports.key)
    await reports.sendIfDue()
    #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("error-reports.json").path))
}

/// Clearing the diagnostic logs (#11644) forgets the unsent error groups summed from them, while
/// the play counters, which carry no log text, stay.
@Test func errorReportsDiscardErrorsOnLogClearAndKeepPlayCounters() async throws {
    let suite = "error-reports-clear-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer { try? FileManager.default.removeItem(at: directory) }
    let reports = ErrorReports(defaults: defaults, directory: directory)
    await reports.start()
    reports.collect([LogEntry(id: UUID(), date: Date(), level: .error, category: "jar.timeout", message: "timeout seconds=30")])
    reports.count("attempt live=0 via=direct format=mp4")
    reports.discardErrors()
    let saved = try JSONDecoder().decode([String: ErrorReports.Group].self,
                                         from: Data(contentsOf: directory.appendingPathComponent("error-reports.json")))
    #expect(saved.values.map(\.category) == ["player.stats"])
}

@Test func crashReportsSummarizeTheCrashedThread() throws {
    let json = """
    {"crashDiagnostics": [{"callStackTree": {"callStackPerThread": true, "callStacks": [
        {"threadAttributed": false, "callStackRootFrames": [{"binaryName": "libsystem_kernel.dylib", "offsetIntoBinaryTextSegment": 4096}]},
        {"threadAttributed": true, "callStackRootFrames": [{"binaryName": "libswiftCore.dylib", "offsetIntoBinaryTextSegment": 255,
            "subFrames": [{"binaryName": "Yingxia", "offsetIntoBinaryTextSegment": 1715004,
                "subFrames": [{"binaryName": "SwiftUI", "offsetIntoBinaryTextSegment": 16}]}]}]}]},
      "diagnosticMetaData": {"appVersion": "1.6.5", "appBuildVersion": "16", "exceptionType": 6, "signal": 5,
        "platformArchitecture": "arm64e", "terminationReason": "Namespace SIGNAL, Code 5"}}],
     "hangDiagnostics": [{"callStackTree": {"callStacks": [{"threadAttributed": true, "callStackRootFrames": [
        {"binaryName": "libsystem_kernel.dylib", "offsetIntoBinaryTextSegment": 1, "subFrames": [{"binaryName": "Yingxia", "offsetIntoBinaryTextSegment": 32}]}]}]},
      "diagnosticMetaData": {"hangDuration": "3.5 sec", "appVersion": "1.6.5", "appBuildVersion": "16"}}]}
    """
    let found = CrashReports.summaries(Data(json.utf8), executable: "Yingxia")
    try #require(found.count == 2)
    #expect(found[0].category == "crash")
    #expect(found[0].message == """
        crash EXC_BREAKPOINT SIGTRAP in Yingxia+0x1a2b3c
        termination: Namespace SIGNAL, Code 5
        app=1.6.5 (16) arm64e
        libswiftCore.dylib+0xff
        Yingxia+0x1a2b3c
        SwiftUI+0x10
        """)
    #expect(found[1].category == "hang")
    #expect(found[1].message.hasPrefix("hang in Yingxia+0x20\nduration 3.5 sec app=1.6.5 (16) "))
    #expect(CrashReports.summaries(Data("{}".utf8)).isEmpty)
}

/// MetricKit only sees the run loop rethrow an uncaught exception, so the app keeps where it was thrown.
@Test func uncaughtExceptionsReportWhereTheyWereThrown() {
    let message = CrashReports.uncaught(name: "NSInternalInconsistencyException", reason: "Invalid update",
                                        frames: ["CoreFoundation+0x10", "libobjc.A.dylib+0x20", "UIKitCore+0x30", "Yingxia+0x40"],
                                        executable: "Yingxia", origin: "app=1.7.6 (23)")
    #expect(message == """
        crash uncaught NSInternalInconsistencyException in Yingxia+0x40
        reason: Invalid update
        app=1.7.6 (23)
        CoreFoundation+0x10
        libobjc.A.dylib+0x20
        UIKitCore+0x30
        Yingxia+0x40
        """)
    #expect(ErrorReports.groupKey("crash", message) == "crash\ncrash uncaught NSInternalInconsistencyException in Yingxia+0x40")

    let frames = CrashReports.frames(Thread.callStackReturnAddresses.map(\.uintValue))
    #expect(!frames.isEmpty)
    #expect(frames.allSatisfy { $0.wholeMatch(of: /[^?+\s][^+\s]*\+0x[0-9a-f]+/) != nil })
}

/// The server's `normalize` (Services/error-reports/src/index.ts) gives these same lines: it groups
/// reports from every install by them.
@Test func errorReportsGroupLikeTheServer() {
    let expected = [
        "source=a complete duration=1.25 seconds bytes=88123": "source=a complete duration=# seconds bytes=#",
        "interrupted at=1834s log=-12938 CoreMediaErrorDomain": "interrupted at=#s log=-12938 CoreMediaErrorDomain",
        "rooms page=2 at 1760000000": "rooms page=# at #",
        "id 0a1b2c3d4e5f6a7b done 0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0": "id <id> done <id>",
        "hang in X\nmore": "hang in X",
        "timeout seconds=60 stage=startup": "timeout seconds=# stage=startup",
        "Quit unexpectedly while on screen (low on memory, during playback)\nmemory: footprint=812MB available=40MB":
            "Quit unexpectedly while on screen (low on memory, during playback)",
        "request=32D4352F source=a failed duration=0.05 seconds error=x": "request=# source=a failed duration=# seconds error=x",
    ]
    for (message, line) in expected { #expect(ErrorReports.groupKey("c", message) == "c\n" + line) }
}
