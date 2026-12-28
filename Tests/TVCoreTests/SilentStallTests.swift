import Foundation
import Testing
@testable import TVCore

struct SilentStallTests {
    /// The seconds in `range` at which `stall` says the wait has gone on too long.
    private func fired(_ stall: inout SilentStall, _ range: ClosedRange<Int>, waiting: Bool = true,
                       received: (Int) -> Int64) -> [Int] {
        range.filter { stall.update(waiting: waiting, received: received($0), now: Double($0)) }
    }

    /// Issue #2109: a drive file waited at 1,601,194,434 bytes from 17:04:52 until the viewer gave up a minute later.
    @Test func waitingWithNoBytesReopensOnce() {
        var stall = SilentStall()
        // Once after `limit` seconds, then the count starts again.
        #expect(fired(&stall, 0...60) { _ in 1_601_194_434 } == [25, 51])
    }

    @Test func bytesComingInOrNotWaitingKeepItQuiet() {
        var stall = SilentStall()
        // A slow drive still brings bytes: no stall.
        #expect(fired(&stall, 0...120) { Int64($0) * 100_000 }.isEmpty)
        // Paused (or playing): not waiting, so no count however long nothing arrives.
        #expect(fired(&stall, 121...240, waiting: false) { _ in 0 }.isEmpty)
        // The wait counts from when it began, not from the pause before it.
        #expect(fired(&stall, 241...266) { _ in 0 } == [266])
    }

    @Test func realProgressResetsTheCountAndATrickleDoesNot() {
        var stall = SilentStall()
        #expect(fired(&stall, 0...24) { _ in 10 }.isEmpty)
        // 64 KB more at 24 s: the 25 s count starts there.
        #expect(fired(&stall, 24...48) { _ in 10 + SilentStall.progress }.isEmpty)
        #expect(fired(&stall, 49...49) { _ in 10 + SilentStall.progress } == [49])
        // A byte every eight seconds keeps a connection from timing out, and is still a stall.
        var trickle = SilentStall()
        #expect(fired(&trickle, 0...30) { Int64($0 / 8) } == [25])
    }

    @Test func stallsCountWithDrops() {
        var recovery = PlaybackDropRecovery()
        var delays: [Duration?] = []
        delays.append(recovery.delayAfterStall(position: 600))
        delays.append(recovery.delay(after: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut), position: 600))
        delays.append(recovery.delayAfterStall(position: 600))
        delays.append(recovery.delayAfterStall(position: 600))
        // Playing on a minute or more past the last reopening starts the count again.
        delays.append(recovery.delayAfterStall(position: 700))
        delays.append(recovery.delayAfterStall(position: .nan))
        #expect(delays == [.seconds(1), .seconds(3), .seconds(8), nil, .seconds(1), nil])
    }

    @Test func watchesDrivesOtherLinesAndDirectServers() {
        let drive = URL(string: "\(CloudStreams.scheme)://quark/abc")!
        let direct = URL(string: "https://ykj-eos.example.cn/bac1123?sign=1")!
        #expect(SilentStall.watches(drive, lines: 0))
        // #6493: one line, straight from the server.
        #expect(SilentStall.watches(direct, lines: 0))
        #expect(SilentStall.watches(URL(string: "http://192.168.1.5:8080/a.mp4")!, lines: 1))
        // On this device: the plugin proxy, remuxer and local server recover on their own; only another line moves on.
        let loopback = URL(string: "http://127.0.0.1:51340/proxy/video.mp4")!
        #expect(!SilentStall.watches(loopback, lines: 0))
        #expect(!SilentStall.watches(URL(string: "http://localhost:9978/a.m3u8")!, lines: 1))
        #expect(SilentStall.watches(loopback, lines: 2))
        // #10466: a source's own relay on this device goes quiet like the server behind it.
        #expect(SilentStall.watches(loopback, lines: 0, relay: true))
        #expect(!SilentStall.watches(URL(fileURLWithPath: "/tmp/a.mp4"), lines: 0))
    }
}
