import Foundation
import Testing
@testable import TVCore

@MainActor @Test func leavingThePageKeepsSearchingOnlyWhenChosen() {
    let defaults = UserDefaults.standard
    let before = defaults.bool(forKey: SearchModel.keepsSearchingKey)
    defer { defaults.set(before, forKey: SearchModel.keepsSearchingKey) }
    let model = SearchModel()
    model.busy = true
    defaults.set(true, forKey: SearchModel.keepsSearchingKey)
    model.suspend()
    #expect(model.busy)
    #expect(!model.suspended)
    model.leave()
    #expect(model.busy)
    // Leaving the app itself still pauses, chosen or not (#9088).
    model.suspend(appBackground: true)
    #expect(!model.busy)
    #expect(model.suspended)
}
