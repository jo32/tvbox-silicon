import AVFoundation

/// The episode player. AVKit (Picture in Picture) adds and removes its observers of `currentItem.status` and the like on
/// a thread of its own. One removed just while the main thread changed the item ended the app: "Cannot remove an observer
/// ... the value for the key currentItem has changed without an appropriate KVO notification" (#9951, on the next episode).
/// Every way of changing the item has that moment, so observers wait for a change to finish, and a change for them.
public final class SwapSafePlayer: AVQueuePlayer, @unchecked Sendable {
    private let swapping = NSRecursiveLock()

    /// Waits half a second at most: an observer that waits for the other thread itself must not freeze the app.
    private nonisolated func hold() -> Bool { swapping.lock(before: Date(timeIntervalSinceNow: 0.5)) }
    private nonisolated func release(_ held: Bool) { if held { swapping.unlock() } }

    public override func replaceCurrentItem(with item: AVPlayerItem?) { let held = hold(); defer { release(held) }; super.replaceCurrentItem(with: item) }
    public override func removeAllItems() { let held = hold(); defer { release(held) }; super.removeAllItems() }
    public override func insert(_ item: AVPlayerItem, after afterItem: AVPlayerItem?) { let held = hold(); defer { release(held) }; super.insert(item, after: afterItem) }
    public override func advanceToNextItem() { let held = hold(); defer { release(held) }; super.advanceToNextItem() }

    public override func addObserver(_ observer: NSObject, forKeyPath keyPath: String, options: NSKeyValueObservingOptions = [], context: UnsafeMutableRawPointer?) {
        let held = hold(); defer { release(held) }
        super.addObserver(observer, forKeyPath: keyPath, options: options, context: context)
    }
    public override func removeObserver(_ observer: NSObject, forKeyPath keyPath: String) {
        let held = hold(); defer { release(held) }
        super.removeObserver(observer, forKeyPath: keyPath)
    }
    public override func removeObserver(_ observer: NSObject, forKeyPath keyPath: String, context: UnsafeMutableRawPointer?) {
        let held = hold(); defer { release(held) }
        super.removeObserver(observer, forKeyPath: keyPath, context: context)
    }
}
