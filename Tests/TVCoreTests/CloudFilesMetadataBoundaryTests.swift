import Testing
@testable import TVCore

@Test func cloudFileGoneMessageHandlesUnrepresentableSavedPosition() {
    let name = "fixture"
    let fallback = CloudFiles.goneMessage(name, stoppedAt: nil)
    for position in [Double.infinity, -.infinity, .nan, .greatestFiniteMagnitude, Double(Int.max), -1, 0, 0.9] {
        #expect(CloudFiles.goneMessage(name, stoppedAt: position) == fallback)
    }

    // Valid positions retain the existing whole-second truncation and minute/hour formatting.
    #expect(CloudFiles.goneMessage(name, stoppedAt: 60.9) == CloudFiles.goneMessage(name, stoppedAt: 60))
    #expect(CloudFiles.goneMessage(name, stoppedAt: 3601.9) == CloudFiles.goneMessage(name, stoppedAt: 3601))
    #expect(CloudFiles.goneMessage(name, stoppedAt: 60) != fallback)
    #expect(CloudFiles.goneMessage(name, stoppedAt: 3601) != fallback)
}
