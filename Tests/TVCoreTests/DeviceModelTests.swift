import Foundation
import Testing
@testable import TVCore

struct DeviceModelTests {
    /// Issue #4222: the numbers in an identifier run ahead of the name, so "iPhone18,2" reads as an
    /// iPhone 18 that does not exist. The sold name goes beside the identifier, never in place of it.
    @Test func showsTheSoldNameBesideTheIdentifier() {
        #expect(DeviceModel.marketingName(for: "iPhone18,2") == "iPhone 17 Pro Max")
        #expect(DeviceModel.displayName(for: "iPhone18,2") == "iPhone 17 Pro Max (iPhone18,2)")
        // The identifier that caused the report is kept, so the report can still be matched by it.
        #expect(DeviceModel.marketingName(for: "iPhone19,2") == "iPhone 18 Pro")
        #expect(DeviceModel.displayName(for: "iPhone19,2") == "iPhone 18 Pro (iPhone19,2)")
    }

    @Test func anUnknownIdentifierIsShownAsItIs() {
        #expect(DeviceModel.marketingName(for: "iPhone99,9") == nil)
        #expect(DeviceModel.displayName(for: "iPhone99,9") == "iPhone99,9")
    }

    @Test func theReportedDevicesHaveNames() {
        // The device from the report (#4222), and the one from the sound report (#4216).
        #expect(DeviceModel.marketingName(for: "iPhone18,2") != nil)
        #expect(DeviceModel.displayName(for: "iPad16,2") == "iPad mini (A17 Pro) (iPad16,2)")
        #expect(DeviceModel.displayName(for: "AppleTV14,1") == "Apple TV 4K (3rd gen) (AppleTV14,1)")
    }
}
