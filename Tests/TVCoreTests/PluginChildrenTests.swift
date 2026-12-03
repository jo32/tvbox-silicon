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
    PluginChildren.started(process)
    defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
    // What the app's quit does to it by itself: closing its stdin, which the loop never reads.
    try input.fileHandleForWriting.close()
    try await Task.sleep(for: .milliseconds(300))
    #expect(process.isRunning)
    NotificationCenter.default.post(name: .init("NSApplicationWillTerminateNotification"), object: nil)
    for _ in 0..<50 where process.isRunning { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!process.isRunning)
    #expect(process.terminationReason == .uncaughtSignal)
}

@Test func aHostThatEndedIsNotStoppedOnQuit() throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    process.terminationHandler = { PluginChildren.ended($0.processIdentifier) }
    try process.run()
    process.waitUntilExit()
    PluginChildren.started(process)
    #expect(!PluginChildren.isKept(process.processIdentifier))
}
#endif
