import Testing
@testable import TVCore

@Suite struct CloudDeviceTests {
    private let gb: UInt64 = 1 << 30
    private let mb = 1 << 20

    @Test func theBudgetFollowsWhatTheAppMayStillUse() {
        let tv = CloudDevice.profile(identifier: "AppleTV14,1", memory: 4 * gb)
        // 1/10 of 1 GB left is 100 MB; of 3 GB, more than the cap allows.
        #expect(CloudDevice.budget(for: tv, available: 1 * gb, constrained: false) == Int(gb) / 10)
        #expect(CloudDevice.budget(for: tv, available: 3 * gb, constrained: false) == tv.cap)
        #expect(CloudDevice.budget(for: tv, available: 100 * UInt64(mb), constrained: false) == tv.floor)
    }

}
