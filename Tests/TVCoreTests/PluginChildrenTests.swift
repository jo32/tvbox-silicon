#if os(macOS)
import Foundation
import Testing
@testable import TVCore

/// A plugin host busy in a loop never reads that its stdin closed, so it outlived the app at 100% CPU (#1588).
/// Quitting the app now stops it.
@Test func aBusyPluginHostStopsWhenTheAppQuits() async throws {
    let process = Process()
    let input = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "while :; do :; done"]
    process.standardInput = input
    try process.run()
    // Not the app's own center: the tests running beside this one have plugin hosts too, and lost them to this quit.
    let center = NotificationCenter(), children = PluginChildren(center: center)
    children.started(process)
    defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
    // What the app's quit does to it by itself: closing its stdin, which the loop never reads.
    try input.fileHandleForWriting.close()
    try await Task.sleep(for: .milliseconds(300))
    #expect(process.isRunning)
    center.post(name: .init("NSApplicationWillTerminateNotification"), object: nil)
    for _ in 0..<50 where process.isRunning { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!process.isRunning)
    #expect(process.terminationReason == .uncaughtSignal)
}

@Test func aHostThatEndedIsNotStoppedOnQuit() throws {
    let process = Process(), children = PluginChildren()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    process.terminationHandler = { children.ended($0.processIdentifier) }
    try process.run()
    process.waitUntilExit()
    children.started(process)
    #expect(!children.isKept(process.processIdentifier))
}

/// A host that ended after it was ready: the next call wrote to its closed stdin, and SIGPIPE ended the whole app
/// (here, the whole test run) instead of failing the call.
@Test(arguments: [false, true]) func aCallToAHostThatEndedFailsInsteadOfEndingTheApp(concurrent: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let job = root.appendingPathComponent("job")
    try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("node")
    try Data("#!/bin/sh\necho '{\"ready\":true}' > ready.json\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let process = try LocalJarProcess(host: root, job: job, request: job.appendingPathComponent("request.json"), cacheRoot: root,
                                      profile: root.appendingPathComponent("profile"), context: "test ended", timeout: 5,
                                      runtime: .javascript, concurrent: concurrent)
    for _ in 0..<250 where process.isRunning { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!process.isRunning)
    do {
        _ = try await process.request([:], trace: "ended")
        Issue.record("Expected plugin exit error")
    } catch {
        #expect(error.localizedDescription.contains("stopped unexpectedly"))
    }
}
#endif
