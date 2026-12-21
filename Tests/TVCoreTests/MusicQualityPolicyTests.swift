import Foundation
import Testing
@testable import TVCore

// #8155: music audio quality per network (Wi‑Fi streaming, cellular streaming) and for downloads.

private func freshDefaults() throws -> (UserDefaults, String) {
    let suite = "batch6.musicQuality." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    return (defaults, suite)
}

private func memoryVault() -> SecretVault {
    SecretVault(store: MemorySecretStore(), account: "music-channel-keys", legacyFile: nil)
}

@Test func musicQualityPolicyKeepsTheSingleDefaultWhenNoOverrideIsSet() throws {
    let (defaults, suite) = try freshDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("high", forKey: "musicQuality")
    let preferences = MusicPreferences.load(defaults, keys: memoryVault())
    #expect(preferences.quality == .high)
    #expect(preferences.wifiQuality == nil && preferences.cellularQuality == nil && preferences.downloadQuality == nil)
    for kind in MusicNetworkKind.allCases { #expect(preferences.quality(for: kind) == .high) }
    #expect(preferences.downloadPreference == .high)
    #expect(preferences[.wifi] == nil && preferences[.cellular] == nil && preferences[.download] == nil)

    // Nothing stored at all reads as the historical default.
    let (empty, emptySuite) = try freshDefaults()
    defer { empty.removePersistentDomain(forName: emptySuite) }
    let fresh = MusicPreferences.load(empty, keys: memoryVault())
    #expect(fresh.quality == .losslessPreferred)
    for kind in MusicNetworkKind.allCases { #expect(fresh.quality(for: kind) == .losslessPreferred) }
    #expect(fresh.downloadPreference == .losslessPreferred)
}

@Test func musicQualityPolicyUsesEachOverrideAndFallsBackToTheDefault() throws {
    let (defaults, suite) = try freshDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    var preferences = MusicPreferences(quality: .losslessPreferred)
    preferences.wifiQuality = .standard
    preferences.cellularQuality = .high
    preferences.downloadQuality = .losslessOnly
    #expect(preferences.quality(for: .wifi) == .standard)
    #expect(preferences.quality(for: .cellular) == .high)
    // Other networks (wired, unknown) always follow the default.
    #expect(preferences.quality(for: .other) == .losslessPreferred)
    #expect(preferences.downloadPreference == .losslessOnly)
    #expect(preferences[.wifi] == .standard && preferences[.cellular] == .high && preferences[.download] == .losslessOnly)

    // Clearing an override restores the default just for that slot.
    preferences[.wifi] = nil
    #expect(preferences.wifiQuality == nil)
    #expect(preferences.quality(for: .wifi) == .losslessPreferred)
    #expect(preferences.quality(for: .cellular) == .high)

    // Changing the default moves every slot that has no override, never one that has.
    preferences.quality = .high
    #expect(preferences.quality(for: .wifi) == .high)
    #expect(preferences.quality(for: .other) == .high)
    #expect(preferences.quality(for: .cellular) == .high)
    preferences.cellularQuality = .standard
    #expect(preferences.quality(for: .cellular) == .standard)
    preferences.cellularQuality = nil
    #expect(preferences.quality(for: .cellular) == .high)
}

@Test func musicQualityPolicyRoundTripsThroughDefaults() throws {
    let (defaults, suite) = try freshDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let vault = memoryVault()
    var preferences = MusicPreferences(quality: .high)
    preferences.wifiQuality = .losslessOnly
    preferences.downloadQuality = .standard
    // cellularQuality stays nil: it must come back nil, not as a stored default.
    preferences.save(defaults, keys: vault)
    #expect(defaults.string(forKey: MusicQualityPolicy.wifiKey) == "losslessOnly")
    #expect(defaults.string(forKey: MusicQualityPolicy.cellularKey) == nil)
    #expect(defaults.string(forKey: MusicQualityPolicy.downloadKey) == "standard")

    let loaded = MusicPreferences.load(defaults, keys: vault)
    #expect(loaded.quality == .high)
    #expect(loaded.wifiQuality == .losslessOnly)
    #expect(loaded.cellularQuality == nil)
    #expect(loaded.downloadQuality == .standard)
    #expect(loaded == preferences)

    // Saving again after clearing all overrides removes the keys.
    preferences.wifiQuality = nil
    preferences.downloadQuality = nil
    preferences.save(defaults, keys: vault)
    #expect(defaults.string(forKey: MusicQualityPolicy.wifiKey) == nil)
    #expect(defaults.string(forKey: MusicQualityPolicy.downloadKey) == nil)
    let cleared = MusicPreferences.load(defaults, keys: vault)
    #expect(cleared.wifiQuality == nil && cleared.cellularQuality == nil && cleared.downloadQuality == nil)
    #expect(cleared.quality == .high)

    // The slot keys are the documented storage keys.
    #expect(MusicQualitySlot.wifi.key == "musicQualityWifi")
    #expect(MusicQualitySlot.cellular.key == "musicQualityCellular")
    #expect(MusicQualitySlot.download.key == "musicQualityDownload")
}

@Test func musicQualityPolicyIgnoresUnknownStoredValues() throws {
    let (defaults, suite) = try freshDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("high", forKey: "musicQuality")
    defaults.set("8k-ultra", forKey: MusicQualityPolicy.wifiKey)
    defaults.set("", forKey: MusicQualityPolicy.cellularKey)
    defaults.set("losslessPreferred", forKey: MusicQualityPolicy.downloadKey)
    let preferences = MusicPreferences.load(defaults, keys: memoryVault())
    #expect(preferences.wifiQuality == nil)
    #expect(preferences.cellularQuality == nil)
    #expect(preferences.downloadQuality == .losslessPreferred)
    #expect(preferences.quality(for: .wifi) == .high)
    #expect(preferences.quality(for: .cellular) == .high)
    #expect(preferences.downloadPreference == .losslessPreferred)
    #expect(MusicQualityPolicy.storedQuality(defaults, key: MusicQualityPolicy.wifiKey) == nil)
}

@Test func musicQualityPolicyMapsNetworkPaths() {
    #expect(MusicQualityPolicy.networkKind(usesWifi: true, usesCellular: false, isExpensive: false) == .wifi)
    // Wi‑Fi wins over the costly flag (a hotspot's Wi‑Fi, say), as the doc's mapping says.
    #expect(MusicQualityPolicy.networkKind(usesWifi: true, usesCellular: false, isExpensive: true) == .wifi)
    #expect(MusicQualityPolicy.networkKind(usesWifi: false, usesCellular: true, isExpensive: true) == .cellular)
    // Any other costly path (a personal hotspot) counts as cellular.
    #expect(MusicQualityPolicy.networkKind(usesWifi: false, usesCellular: false, isExpensive: true) == .cellular)
    // Wired or unknown paths follow the default quality.
    #expect(MusicQualityPolicy.networkKind(usesWifi: false, usesCellular: false, isExpensive: false) == .other)
    #expect(MusicNetworkKind.allCases == [.wifi, .cellular, .other])
    #expect(MusicQualitySlot.allCases == [.wifi, .cellular, .download])
    #expect(MusicQualitySlot.wifi.id == "wifi" && MusicQualitySlot.download.id == "download")
}
