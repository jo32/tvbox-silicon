import Foundation
import Testing
@testable import TVCore

// Sources › Music › Recommended Channels (owner 12-16): the subscription's channels moved there from Music Settings.
// The kinds are App code, which a unit test can't run, so their order is read from the source (as KubaiRowIconTests does).

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func source(_ path: String) throws -> String { try String(contentsOf: root.appending(path: path), encoding: .utf8) }

struct MusicChannelsPageTests {
    @Test func playOrderThenRecommendedChannelsComeFirstOnEveryPlatform() throws {
        let text = try source("App/MusicOwnSettings.swift")
        #expect(text.contains("case order, channels, lx, extensions, spiders, radio, servers, local\n"))
        // Apple TV lists them too, first; it only leaves out Local Music.
        #expect(text.contains("#if os(tvOS)\n        [.order, .channels, .lx, .extensions, .spiders, .radio, .servers]\n        #else\n        allCases"))
    }

    @Test func playOrderAndRecommendedChannelsRowsHaveKubaiArtwork() throws {
        let text = try source("App/MusicOwnSettings.swift")
        for kind in ["order", "channels"] {
            let icon = try #require(text.firstMatch(of: try Regex("case \\.\(kind): \"(k-[a-z-]+)\""))?.output[1].substring)
            let asset = root.appending(path: "App/Assets.xcassets/Kubai/\(icon).imageset/Contents.json")
            #expect(FileManager.default.fileExists(atPath: asset.path()), "\(kind)")
        }
    }

    @Test func musicSettingsNoLongerListsTheChannels() throws {
        let text = try source("App/MusicPlayerViews.swift")
        #expect(!text.contains("ForEach(Self.channels)"))
    }

    /// The page's switches are Music Settings' old ones: the same key, so nothing moves and nothing is lost.
    @Test func channelSwitchesKeepTheirStorage() throws {
        let suite = "channels-page-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["vkeys"], forKey: "musicDisabledProviders")
        let vault = SecretVault(store: MemorySecretStore(), account: "music-channel-keys", legacyFile: nil)
        var preferences = MusicPreferences.load(defaults, keys: vault)
        #expect(preferences.disabled == [.vkeys])
        #expect(!preferences.enabled(.vkeys))
        preferences.disabled.remove(.vkeys)
        preferences.disabled.insert(.migu)
        preferences.save(defaults, keys: vault)
        #expect(defaults.stringArray(forKey: "musicDisabledProviders") == ["migu"])
    }
}
