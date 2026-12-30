import Foundation
import Testing
@testable import TVCore

/// Show Store (#10968): on until switched off, so the entry stays for everyone who never touches the switch.
struct StoreEntryTests {
    @Test func onByDefaultAndFollowsTheSwitch() {
        let defaults = UserDefaults(suiteName: "storeEntry." + UUID().uuidString)!
        #expect(StoreEntry.isOn(defaults))
        defaults.set(false, forKey: StoreEntry.key)
        #expect(!StoreEntry.isOn(defaults))
        defaults.set(true, forKey: StoreEntry.key)
        #expect(StoreEntry.isOn(defaults))
    }
}
