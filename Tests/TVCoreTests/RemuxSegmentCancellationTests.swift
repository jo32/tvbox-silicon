import Foundation
import Testing
@testable import TVCore

@Test func segmentCancellationBetweenCheckAndWaitDoesNotLoseWake() async {
    let segment = RemuxSegment()
    let flag = SegmentCancellationFlag()
    // An old implementation would wait forever; finish as a fallback so the test reports a failure instead.
    let fallback = Task {
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        segment.finish()
    }
    defer { fallback.cancel() }
    await #expect(throws: CancellationError.self) {
        try await segment.next(after: 0, cancelled: {
            if flag.readPreviousAndClose() { return true }
            // The connection closes and pokes just after the first read of its flag returned false.
            // There are no registered waiters yet and no bytes to make one ready.
            segment.poke()
            return false
        })
    }
    #expect(segment.state == .waiting)
}

private final class SegmentCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false

    func readPreviousAndClose() -> Bool {
        lock.withLock {
            defer { closed = true }
            return closed
        }
    }
}
