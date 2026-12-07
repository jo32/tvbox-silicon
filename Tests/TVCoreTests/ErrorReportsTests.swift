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

/// The context sampled every 30 seconds stays out of the app's settings, whose every write re-renders views with an
/// @AppStorage (#3699); one an earlier build left there is still read, once.
@Test func quitContextLivesOutsideTheAppsSettings() throws {
    let suite = "error-reports-test-\(UUID().uuidString)", contextSuite = suite + "-context"
    let defaults = UserDefaults(suiteName: suite)!, store = UserDefaults(suiteName: contextSuite)!
    defer { defaults.removePersistentDomain(forName: suite); store.removePersistentDomain(forName: contextSuite) }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let old = QuitContext(launch: "old", started: 1, saved: 2)
    defaults.set(try JSONEncoder().encode(old), forKey: ErrorReports.contextKey)

    let first = ErrorReports(defaults: defaults, contextStore: store, directory: directory)
    #expect(first.previousContext == old)
    first.settle()
    #expect(defaults.object(forKey: ErrorReports.contextKey) == nil)

    let new = QuitContext(launch: "new", started: 3, saved: 4)
    store.set(try JSONEncoder().encode(new), forKey: ErrorReports.contextKey)
    let second = ErrorReports(defaults: defaults, contextStore: store, directory: directory)
    #expect(second.previousContext == new)
    second.settle()
    #expect(defaults.object(forKey: ErrorReports.contextKey) == nil)
}

/// Making the reporter writes nothing to the app's settings on the calling thread: `shared` is first made on a background
/// queue while the main thread waits for it, and such a write waits on SwiftUI's update on the main thread (740a3745efff).
@Test func makingTheReporterLeavesTheAppsSettingsToTheWriter() throws {
    final class Recording: UserDefaults {
        let caller = Thread.current
        var removedOnCaller = false
        override func removeObject(forKey key: String) {
            if Thread.current === caller { removedOnCaller = true }
            super.removeObject(forKey: key)
        }
    }
    let suite = "error-reports-test-\(UUID().uuidString)", contextSuite = suite + "-context"
    let defaults = try #require(Recording(suiteName: suite)), store = UserDefaults(suiteName: contextSuite)!
    defer { defaults.removePersistentDomain(forName: suite); store.removePersistentDomain(forName: contextSuite) }
    defaults.set(try JSONEncoder().encode(QuitContext(launch: "old", started: 1, saved: 2)), forKey: ErrorReports.contextKey)

    let reports = ErrorReports(defaults: defaults, contextStore: store, directory: FileManager.default.temporaryDirectory.appendingPathComponent(suite))
    #expect(!defaults.removedOnCaller)
    reports.settle()
    #expect(defaults.object(forKey: ErrorReports.contextKey) == nil)
    #expect(reports.previousContext?.launch == "old")
}

@Test func errorReportsKeepCodesApartAndVaryingNumbersTogether() {
    let key = { ErrorReports.groupKey("player", $0) }
    #expect(key("failed error=NSURLErrorDomain -1001: timed out") != key("failed error=NSURLErrorDomain -1009: offline"))
    #expect(key("chunk=3 status=403 bytes=0") != key("chunk=3 status=500 bytes=0"))
    #expect(key("source=a complete duration=1.25 seconds bytes=88123") == key("source=a complete duration=12.5 seconds bytes=7"))
    #expect(key("interrupted at=1834s log=-12938 CoreMediaErrorDomain") == key("interrupted at=7s log=-12938 CoreMediaErrorDomain"))
    #expect(key("rooms page=2 at 1760000000") == key("rooms page=9 at 1760500000"))
    #expect(key("crash EXC_BAD_ACCESS SIGSEGV in Yingxia+0x1a2b3c") != key("crash EXC_BAD_ACCESS SIGSEGV in Yingxia+0x1a2b40"))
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

/// A trap deep in SwiftUI keeps the app's frames below the top 16, so the report still finds the code (97aa0c0fd29c).
@Test func crashReportsKeepTheAppsFramesBelowTheTop16() {
    let deep = (0..<20).map { "SwiftUICore+0x\(String($0, radix: 16))" } + ["Yingxia+0x40", "UIKitCore+0x1", "Yingxia+0x80"]
    let kept = CrashReports.kept(deep, executable: "Yingxia")
    #expect(kept.count == 19)
    #expect(Array(kept.prefix(16)) == Array(deep.prefix(16)))
    #expect(Array(kept.suffix(3)) == ["…", "Yingxia+0x40", "Yingxia+0x80"])
    // Short stacks, or none of the app's frames further down, stay as they were.
    #expect(CrashReports.kept(Array(deep.prefix(5)), executable: "Yingxia") == Array(deep.prefix(5)))
    #expect(CrashReports.kept(Array(deep.prefix(20)), executable: "Yingxia") == Array(deep.prefix(16)))
    #expect(CrashReports.kept(deep, executable: "") == Array(deep.prefix(16)))
}

/// AppKit ends the app with a trap of its own for an exception thrown in a window's layout pass; the report carries the
/// last exception the run threw on the main thread, and only on such a trap.
@Test func appKitTrapsCarryTheLastMainThreadException() throws {
    func payload(top: String) -> Data {
        Data("""
        {"crashDiagnostics": [{"callStackTree": {"callStacks": [{"threadAttributed": true, "callStackRootFrames": [
            {"binaryName": "\(top)", "offsetIntoBinaryTextSegment": 16, "subFrames": [{"binaryName": "Yingxia", "offsetIntoBinaryTextSegment": 32}]}]}]},
          "diagnosticMetaData": {"appVersion": "1.8.38", "appBuildVersion": "77", "exceptionType": 6, "signal": 5}}]}
        """.utf8)
    }
    let exception = "NSGenericException: more Update Constraints in Window passes than there are views\nYingxia+0x99"
    let trap = try #require(CrashReports.summaries(payload(top: "AppKit"), executable: "Yingxia", lastException: exception).first)
    #expect(trap.message.hasSuffix("Yingxia+0x20\nlast main-thread exception before it: " + exception))
    #expect(ErrorReports.groupKey("crash", trap.message) == "crash\ncrash EXC_BREAKPOINT SIGTRAP in Yingxia+0x20")
    let other = try #require(CrashReports.summaries(payload(top: "libswiftCore.dylib"), executable: "Yingxia", lastException: exception).first)
    #expect(!other.message.contains("exception before it"))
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

@Test func quitReportsSayWhyALaunchEndedOnScreen() throws {
    let playback = QuitContext.Playback(live: false, format: "m3u8", source: "csp_Test", since: 1_000, danmaku: true, sharper: false)
    let squeezed = QuitContext(launch: "a", started: 0, saved: 3_040, footprint: 812, available: 300, pressure: 3_020, pressureLevel: "critical", playback: playback)
    let report = try #require(QuitContext.report(squeezed, bootTime: 0))
    #expect(report == """
        Quit unexpectedly while on screen (low on memory, during playback)
        memory: footprint=812MB available=300MB pressure=critical 20s before the last sample
        playing: vod format=m3u8 source=csp_Test for=34min danmaku=on sharper=off
        launched 50min before the last sample (taken every 30s on screen)
        """)

    // Little memory left counts too; pressure long before the end does not.
    var nearlyOut = squeezed; nearlyOut.pressure = nil; nearlyOut.available = 40
    #expect(QuitContext.report(nearlyOut, bootTime: 0)?.hasPrefix("Quit unexpectedly while on screen (low on memory, during playback)\n") == true)
    var browsing = squeezed; browsing.pressure = 2_000; browsing.playback = nil
    #expect(QuitContext.report(browsing, bootTime: 0)?.hasPrefix("Quit unexpectedly while on screen (not low on memory, browsing)\n") == true)

    // The device started up after the last sample: a restart, not a crash.
    #expect(QuitContext.report(squeezed, bootTime: 3_041) == nil)
    #expect(QuitContext.report(nil, bootTime: 3_041) == QuitContext.unknown)

    // One group per cause, whatever the numbers.
    var other = squeezed; other.footprint = 1_500; other.pressure = 9_990; other.saved = 9_999
    #expect(ErrorReports.groupKey("app", report) == ErrorReports.groupKey("app", QuitContext.report(other, bootTime: 0)!))
    #expect(ErrorReports.groupKey("app", report) != ErrorReports.groupKey("app", QuitContext.report(browsing, bootTime: 0)!))
}

@Test func exitCountsReportEachWayTheAppEndedOnScreen() {
    let found = CrashReports.exits([("memory limit", 2), ("abnormal exit", 0), ("watchdog", 1)], origin: "app=1.7.7 (38)")
    #expect(found == ["Ended on screen: memory limit (MetricKit)\ncount=2 app=1.7.7 (38)", "Ended on screen: watchdog (MetricKit)\ncount=1 app=1.7.7 (38)"])
    #expect(CrashReports.exits([("memory limit", 0)], origin: "app=1.7.7 (38)").isEmpty)
    // One group per way, whatever the count or version.
    let later = CrashReports.exits([("memory limit", 9)], origin: "app=1.8.0 (40)")[0]
    #expect(ErrorReports.groupKey("app", found[0]) == ErrorReports.groupKey("app", later))
    #expect(ErrorReports.groupKey("app", found[0]) != ErrorReports.groupKey("app", found[1]))
}

@Test func quitContextReadsThisDevice() {
    let now = Int(Date().timeIntervalSince1970)
    #expect(ErrorReports.bootTime > 0 && ErrorReports.bootTime < now)
    #expect((ErrorReports.memory().footprint ?? 0) > 0)
}

@Test func liquidGlassSkipsTheOldAppleTVs() {
    #expect(!LiquidGlassSupport.drawsGlass(model: "AppleTV5,3"))
    #expect(!LiquidGlassSupport.drawsGlass(model: "AppleTV6,2"))
    #expect(LiquidGlassSupport.drawsGlass(model: "AppleTV11,1"))
    #expect(LiquidGlassSupport.drawsGlass(model: "AppleTV14,1"))
    #expect(LiquidGlassSupport.drawsGlass(model: "iPhone12,1"))
    #expect(LiquidGlassSupport.drawsGlass(model: "Mac15,6"))
}

/// Takes the reports uploaded to `reports-by-build.test`, answering 200.
private final class ReportsByBuildProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var bodies: [Data] = []
    static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "reports-by-build.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable { let read = stream.read(&buffer, maxLength: buffer.count); if read <= 0 { break }; body.append(buffer, count: read) }
            stream.close()
        }
        Self.lock.withLock { Self.bodies.append(body) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Errors wait on the device until an upload goes through, often past an update. They go out under the build that
/// recorded them: build 79's Top Shelf errors arrived as builds 80 and 81's after 80 had fixed them.
@Test func errorReportsGoOutUnderTheBuildThatRecordedThem() async throws {
    let suite = "error-reports-build-\(UUID().uuidString)"
    // Each build its own settings here: the old build's instance, still in memory, must not send its copy too.
    let oldDefaults = UserDefaults(suiteName: suite + "-79")!, defaults = UserDefaults(suiteName: suite)!
    defer { oldDefaults.removePersistentDomain(forName: suite + "-79"); defaults.removePersistentDomain(forName: suite) }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer { try? FileManager.default.removeItem(at: directory) }
    let entry = { (message: String) in LogEntry(id: UUID(), date: Date(), level: .error, category: "topshelf", message: message) }

    // Build 79 records an error and quits before it is sent (no address: nothing goes out).
    let old = ErrorReports(defaults: oldDefaults, directory: directory, interval: 0, appVersion: "1.7.7", buildNumber: "79")
    await old.start()
    old.collect([entry("write error=513")])
    old.save()

    URLProtocol.registerClass(ReportsByBuildProtocol.self)
    defer { URLProtocol.unregisterClass(ReportsByBuildProtocol.self) }
    // Build 81 sends it as 79's, and its own errors, the same message too, as 81's.
    let new = ErrorReports(defaults: defaults, directory: directory, interval: 0, appVersion: "1.7.7", buildNumber: "81")
    await new.start()
    defaults.set("https://reports-by-build.test/v1/reports", forKey: "qaErrorReports")
    new.collect([entry("write error=513"), entry("other")])
    await new.sendIfDue()

    struct Upload: Decodable {
        struct Item: Decodable { let message: String; let count: Int }
        let build: String
        let items: [Item]
    }
    let uploads = try ReportsByBuildProtocol.lock.withLock { try ReportsByBuildProtocol.bodies.map { try JSONDecoder().decode(Upload.self, from: $0) } }
    var sent: [String: [String]] = [:]
    for upload in uploads { sent[upload.build, default: []] += upload.items.map { "\($0.message) x\($0.count)" } }
    #expect(sent["79"] == ["write error=513 x1"])
    #expect(sent["81"]?.sorted() == ["other x1", "write error=513 x1"])
    #expect(uploads.allSatisfy { upload in Set(upload.items.map(\.message)).count == upload.items.count })
}
