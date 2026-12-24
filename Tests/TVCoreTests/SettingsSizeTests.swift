import Foundation
import Testing
@testable import TVCore

@Test func largeSettingsNameTheirKindsOnly() {
    var settings: [String: Any] = ["subscriptions": Data(count: 300 * 1024), "on": true, "names": ["a", "b"]]
    #expect(SettingsSize.report(settings) == nil)
    settings["playback.quality.Some Source"] = String(repeating: "x", count: 200 * 1024)
    settings["playback.quality.另一个"] = Data(count: 200 * 1024)
    let report = SettingsSize.report(settings)
    #expect(report?.hasPrefix("settings are large\nplayback.quality=400KB subscriptions=300KB") == true)
    #expect(report?.contains("Some") == false)
}
