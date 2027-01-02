import AVFoundation
import Testing
@testable import TVCore

@Suite struct SwapSafePlayerTests {
    private final class Watcher: NSObject, @unchecked Sendable {
        override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {}
    }
    private struct Shared: @unchecked Sendable { let player: AVQueuePlayer }

    /// #9951: AVKit let go of its observers on another thread as the next episode replaced the item. With a plain
    /// `AVQueuePlayer` this ends the test process within a few changes.
    @MainActor @Test func observersComeAndGoWhileTheItemChanges() async throws {
        let shared = Shared(player: SwapSafePlayer())
        let watching = Task.detached {
            let keys = ["currentItem.seekableTimeRanges", "currentItem.loadedTimeRanges", "currentItem.status"]
            while !Task.isCancelled {
                autoreleasepool {
                    let watcher = Watcher()
                    for key in keys { shared.player.addObserver(watcher, forKeyPath: key, options: [], context: nil) }
                    for key in keys { shared.player.removeObserver(watcher, forKeyPath: key) }
                }
            }
        }
        let file = URL(fileURLWithPath: "/nonexistent/episode.mp4")
        for change in 0..<200 {
            let item = AVPlayerItem(url: file)
            switch change % 3 {
            case 0: shared.player.replaceCurrentItem(with: item)
            case 1: shared.player.insert(item, after: nil); shared.player.advanceToNextItem()
            default: shared.player.removeAllItems()
            }
            try await Task.sleep(for: .milliseconds(4))
        }
        watching.cancel()
        await watching.value
        #expect(shared.player.currentItem == nil || shared.player.items().count >= 1)
    }

    /// The player moves on by itself, past an item that failed or at an episode's end, and `remove(_:)` changes the item
    /// too (report 83d25030acf5). A plain `AVQueuePlayer` ends the test process here as well.
    @MainActor @Test func observersComeAndGoWhileThePlayerMovesOnByItself() async throws {
        let shared = Shared(player: SwapSafePlayer())
        let watching = Task.detached {
            let keys = ["currentItem.asset", "currentItem.status", "currentItem.seekableTimeRanges"]
            while !Task.isCancelled {
                autoreleasepool {
                    let watcher = Watcher()
                    for key in keys { shared.player.addObserver(watcher, forKeyPath: key, options: [], context: nil) }
                    for key in keys { shared.player.removeObserver(watcher, forKeyPath: key) }
                }
            }
        }
        let file = URL(fileURLWithPath: "/nonexistent/episode.mp4")
        shared.player.isMuted = true
        shared.player.actionAtItemEnd = .advance
        var movedOn = 0, first: AVPlayerItem?
        for change in 0..<200 {
            if let first, shared.player.items().first !== first { movedOn += 1 }
            if change % 4 == 0, let item = shared.player.items().first { shared.player.remove(item) }
            while shared.player.items().count < 4 { shared.player.insert(AVPlayerItem(url: file), after: nil) }
            shared.player.play()
            first = shared.player.items().first
            try await Task.sleep(for: .milliseconds(5))
        }
        watching.cancel()
        await watching.value
        #expect(movedOn > 0)
    }

    private final class SlowChange: NSObject {
        var seen = 0
        override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
            if change?[.notificationIsPriorKey] != nil { seen += 1; Thread.sleep(forTimeInterval: 0.7) }
        }
    }

    /// A busy device can take over half a second to change the item, and observers still wait for it (report
    /// 5ec1c6f3dfc3). With a shorter wait this ends the test process.
    @MainActor @Test func observersWaitForASlowChange() async throws {
        let shared = Shared(player: SwapSafePlayer()), slow = SlowChange()
        let watching = Task.detached {
            while !Task.isCancelled {
                autoreleasepool {
                    let watcher = Watcher()
                    shared.player.addObserver(watcher, forKeyPath: "currentItem.hasEnabledAudio", options: [], context: nil)
                    shared.player.removeObserver(watcher, forKeyPath: "currentItem.hasEnabledAudio")
                }
            }
        }
        shared.player.addObserver(slow, forKeyPath: "currentItem", options: [.prior], context: nil)
        let file = URL(fileURLWithPath: "/nonexistent/episode.mp4")
        for _ in 0..<4 {
            shared.player.replaceCurrentItem(with: AVPlayerItem(url: file))
            try await Task.sleep(for: .milliseconds(20))
        }
        shared.player.removeObserver(slow, forKeyPath: "currentItem")
        watching.cancel()
        await watching.value
        #expect(slow.seen >= 4)
    }
}
