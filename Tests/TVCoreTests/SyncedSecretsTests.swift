import Foundation
import Security
import Testing
@testable import TVCore

/// The iCloud Sync switch, as `SyncingSecretStore` reads it.
private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ on: Bool) { value = on }
    var on: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// One device: its own Keychain items, the iCloud Keychain ones every device shares, and its switch.
private struct Device {
    let local = MemorySecretStore()
    let toggle: Switch
    let store: SyncingSecretStore
    init(cloud: MemorySecretStore, on: Bool = true) {
        let toggle = Switch(on)
        self.toggle = toggle
        store = SyncingSecretStore(local: local, synced: cloud, defaults: UserDefaults(suiteName: "secrets-\(UUID().uuidString)")!,
                                   isOn: { toggle.on })
    }
}

private func json(_ text: String) -> Data { Data(text.utf8) }
private func object(_ data: Data?) -> NSDictionary? {
    data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
}

/// A drive signed in on the iPhone is signed in on the Apple TV, which keeps its own other drive (cloud-drive-accounts
/// holds each drive under its own key), and a sign-out on one signs out the other.
@Test func signInsSyncBetweenDevicesAndJoinWhatEachHad() throws {
    let cloud = MemorySecretStore()
    let phone = Device(cloud: cloud, on: false), tv = Device(cloud: cloud, on: false)
    try phone.store.set(json(#"{"quarkCookie":"__pus=1","ucCookie":""}"#), "cloud-drive-accounts")
    try tv.store.set(json(#"{"quarkCookie":"","ucCookie":"uc=2"}"#), "cloud-drive-accounts")
    #expect(try cloud.accounts().isEmpty)

    // Turned on: each device's sign-ins move up and join.
    phone.toggle.on = true
    #expect(try phone.store.data("cloud-drive-accounts") == json(#"{"quarkCookie":"__pus=1","ucCookie":""}"#))
    tv.toggle.on = true
    let joined = try tv.store.data("cloud-drive-accounts")
    #expect(object(joined) == ["quarkCookie": "__pus=1", "ucCookie": "uc=2"])
    #expect(try phone.store.data("cloud-drive-accounts") == joined)
    #expect(try phone.local.accounts().isEmpty && tv.local.accounts().isEmpty)

    // Signed out on the Apple TV: gone from the iPhone too, and nothing left on either to come back.
    try tv.store.set(nil, "cloud-drive-accounts")
    #expect(try phone.store.data("cloud-drive-accounts") == nil)
}

/// Turned off, each device keeps a copy of what was synced, and the other devices keep theirs.
@Test func turningSyncOffLeavesEachDeviceItsSignIns() throws {
    let cloud = MemorySecretStore()
    let phone = Device(cloud: cloud), tv = Device(cloud: cloud)
    try phone.store.set(json(#"{"cookie":"SESSDATA=1"}"#), "bilibili-account")
    #expect(try tv.store.data("bilibili-account") == json(#"{"cookie":"SESSDATA=1"}"#))
    tv.toggle.on = false
    #expect(try tv.store.data("bilibili-account") == json(#"{"cookie":"SESSDATA=1"}"#))
    // Signed out on the Apple TV alone: the iPhone stays signed in.
    try tv.store.set(nil, "bilibili-account")
    #expect(try tv.store.data("bilibili-account") == nil)
    #expect(try phone.store.data("bilibili-account") == json(#"{"cookie":"SESSDATA=1"}"#))
}

/// A build that may not use the shared group (Debug, another team's signing) keeps sign-ins on the device and works on.
@Test func signInsStayOnTheDeviceWithoutTheKeychainGroup() throws {
    let cloud = MemorySecretStore()
    cloud.failure = errSecMissingEntitlement
    let device = Device(cloud: cloud)
    try device.store.set(json(#"{"cookie":"a=1"}"#), "douyin-account")
    #expect(try device.store.data("douyin-account") == json(#"{"cookie":"a=1"}"#))
    #expect(try device.local.data("douyin-account") == json(#"{"cookie":"a=1"}"#))
    #expect(!device.store.isShared)
}

/// The Apple TV read its drives at launch; the iPhone signed in to UC since. A token refresh saved on the Apple TV
/// keeps the iPhone's sign-in, and coming back on screen shows it.
@Test func aSaveOnOneDeviceKeepsWhatAnotherSavedMeanwhile() throws {
    let cloud = MemorySecretStore()
    let phone = Device(cloud: cloud), tv = Device(cloud: cloud)
    try phone.store.set(json(#"{"quarkCookie":"q=1","ucCookie":""}"#), "cloud-drive-accounts")
    let tvVault = SecretVault(store: tv.store, account: "cloud-drive-accounts", legacyFile: nil)
    #expect(object(try tvVault.read()) == ["quarkCookie": "q=1", "ucCookie": ""])

    let phoneVault = SecretVault(store: phone.store, account: "cloud-drive-accounts", legacyFile: nil)
    try phoneVault.write(json(#"{"quarkCookie":"q=1","ucCookie":"uc=1"}"#))
    // Still the launch's copy in memory until the app comes back on screen.
    #expect(object(try tvVault.read()) == ["quarkCookie": "q=1", "ucCookie": ""])

    try tvVault.write(json(#"{"quarkCookie":"q=2","ucCookie":""}"#))
    #expect(object(try cloud.data("cloud-drive-accounts")) == ["quarkCookie": "q=2", "ucCookie": "uc=1"])
    #expect(object(try tvVault.read()) == ["quarkCookie": "q=2", "ucCookie": "uc=1"])

    try tv.store.set(json(#"{"quarkCookie":"q=3","ucCookie":"uc=1"}"#), "cloud-drive-accounts")
    phone.store.refresh()
    #expect(object(try phoneVault.read()) == ["quarkCookie": "q=3", "ucCookie": "uc=1"])
}

/// Lists and other documents that aren't JSON objects are taken whole: the later save wins.
@Test func documentsThatAreNotObjectsAreTakenWhole() {
    let theirs = json(#"[{"domain":"a.com"}]"#), mine = json(#"[{"domain":"b.com"}]"#)
    #expect(SecretMerge.union(theirs, mine) == theirs)
    #expect(SecretMerge.rebase(mine, from: nil, onto: theirs) == mine)
    // Removing every key of an object removes the document, unless another device added one meanwhile.
    #expect(SecretMerge.rebase(nil, from: json(#"{"a":"1"}"#), onto: json(#"{"a":"1"}"#)) == nil)
    #expect(object(SecretMerge.rebase(nil, from: json(#"{"a":"1"}"#), onto: json(#"{"a":"1","b":"2"}"#))) == ["b": "2"])
}
