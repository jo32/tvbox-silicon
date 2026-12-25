import Testing
@testable import TVCore

@Test func seekFeedbackAccumulatesWithinBurst() {
    var feedback = SeekFeedback()
    #expect(feedback.record(from: 20, to: 30, duration: 100, at: 1)?.delta == 10)
    let next = feedback.record(from: 30, to: 40, duration: 100, at: 1.2)
    #expect(next?.delta == 20)
    #expect(next?.target == 40)
    #expect(feedback.record(from: 40.5, to: 30.5, duration: 100, at: 1.4)?.delta == 10)
    #expect(feedback.record(from: 70, to: 60, duration: 100, at: 1.5)?.delta == -10)
}

@Test func seekFeedbackOnlyCountsRequestedLandingPoints() {
    var feedback = SeekFeedback()
    #expect(feedback.record(from: 20, to: 30, duration: 100, at: 1)?.delta == 10)
    #expect(feedback.record(from: 20, to: 30, duration: 100, at: 1.2)?.delta == 10)
    #expect(feedback.record(from: 30, to: 40, duration: 100, at: 1.4)?.delta == 20)
}

@Test func seekFeedbackClampsAndResets() {
    var feedback = SeekFeedback()
    let edge = feedback.record(from: 95, to: 110, duration: 100, at: 1)
    #expect(edge?.target == 100)
    #expect(edge?.delta == 5)
    #expect(feedback.record(from: 100, to: 90, duration: 100, at: 3)?.delta == -10)
    #expect(feedback.record(from: 2, to: -8, duration: 100, at: 3.1)?.delta == -2)
    #expect(feedback.record(from: 2, to: 12, duration: .infinity, at: 4) == nil)
    #expect(feedback.record(from: 2, to: 12, duration: 100, at: 4.1)?.delta == 10)
    feedback.reset()
    #expect(feedback.record(from: 12, to: 22, duration: 100, at: 4.2)?.delta == 10)
}
