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
}
