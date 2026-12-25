import Foundation
import Testing
@testable import TVCore

@Test func turntableRotationUsesOriginalClockwiseSpeedAndSlowerOptions() {
    let original: Float = -2 * .pi * (100.0 / 3.0) / 60
    #expect(TurntableRotation.standard.radiansPerSecond == original)
    #expect(abs(TurntableRotation.gentle.radiansPerSecond) < abs(original))
    #expect(abs(TurntableRotation.slow.radiansPerSecond) < abs(TurntableRotation.gentle.radiansPerSecond))
    for rotation in TurntableRotation.allCases {
        #expect(rotation.radiansPerSecond < 0)
        #expect(abs(rotation.radiansPerSecond) > 0)
    }
}

@Test func turntableRotationDefaultsAndPersistsWithoutRequiringMigration() {
    let suite = "TurntableRotationTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(TurntableRotation.load(defaults) == .standard)
    for rotation in TurntableRotation.allCases {
        defaults.set(rotation.rawValue, forKey: TurntableRotation.key)
        #expect(TurntableRotation.load(defaults) == rotation)
    }
    defaults.set("unknown", forKey: TurntableRotation.key)
    #expect(TurntableRotation.load(defaults) == .standard)
}
