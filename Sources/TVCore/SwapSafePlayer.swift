import AVFoundation

/// The episode player. AVKit (Picture in Picture) adds and removes its observers of `currentItem.status` and the like on
/// a thread of its own. One removed just while the main thread changed the item ended the app: "Cannot remove an observer
/// ... the value for the key currentItem has changed without an appropriate KVO notification" (#9951, on the next episode).
/// Every way of changing the item has that moment, so observers wait for a change to finish, and a change for them.
public final class SwapSafePlayer: AVQueuePlayer, @unchecked Sendable {
    private let swapping = NSRecursiveLock()
    /// Item changes holding `swapping`; read and written only while it is held.
    private nonisolated(unsafe) var changes = 0

    /// Never waits for good: an observer that waits for the other thread itself must not freeze the app. The main thread
    /// waits half a second at most. Another thread waits longer, as going ahead during a change ends the app, and a busy
    /// device can take over half a second to change the item (report 5ec1c6f3dfc3).
    private nonisolated func hold() -> Bool { swapping.lock(before: Date(timeIntervalSinceNow: Thread.isMainThread ? 0.5 : 3)) }
    private nonisolated func release(_ held: Bool) { if held { swapping.unlock() } }

    /// AVPlayer announces every change of its item with this pair. Holding from one to the other also covers the changes
    /// it makes by itself, moving on at an episode's end or past an item that failed, which no method called here
    /// begins (report 83d25030acf5).
    public override func willChangeValue(forKey key: String) {
        if key == "currentItem", hold() { changes += 1 }
        super.willChangeValue(forKey: key)
    }
    public override func didChangeValue(forKey key: String) {
        super.didChangeValue(forKey: key)
        // Fails when the wait above ran out and another thread still holds it: then there is nothing to give back.
        guard key == "currentItem", swapping.try() else { return }
        if changes > 0 { changes -= 1; swapping.unlock() }
        swapping.unlock()
    }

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
