import Foundation
import Testing
@testable import TVCore

struct StaleWindowFramesTests {
    private let typeName = "SwiftUI.WindowGroup<SwiftUI.ModifiedContent<SwiftUI.ModifiedContent<TVBox_macOS.RootView, "
        + "TVBox_macOS.(unknown context at $1138464b0).ThemeTint>, SwiftUI._TaskModifier2>>-1-AppWindow-1"

    @Test func onlyTheIdLessWindowsFramesAreStale() {
        let keys = ["NSWindow Frame " + typeName, "NSSplitView Subview Frames " + typeName + ", SidebarNavigationSplitView",
                    "NSWindow Frame main-AppWindow-1", "NSSplitView Subview Frames main-AppWindow-1, SidebarNavigationSplitView",
                    "NSWindow Frame music-mini-AppWindow-1", "musicPlaylists", "AppleShowScrollBars"]
        #expect(Set(StaleWindowFrames.stale(keys)) == Set(keys.prefix(2)))
    }

    @Test func theyAreRemovedAndTheRestStays() throws {
        let domain = "yingxia.tests.stale-window-frames.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        for launch in 0..<50 {
            let name = typeName.replacingOccurrences(of: "1138464b0", with: String(0x1138464b0 + launch * 0x10000, radix: 16))
            defaults.set("1140 295 1240 820 0 0 3440 1410 ", forKey: "NSWindow Frame " + name)
            defaults.set(["0, 0, 220, 820, NO, NO"], forKey: "NSSplitView Subview Frames " + name + ", SidebarNavigationSplitView")
        }
        defaults.set("1140 295 1240 820 0 0 3440 1410 ", forKey: "NSWindow Frame main-AppWindow-1")
        defaults.set("kept", forKey: "musicPlaylists")
        #expect(StaleWindowFrames.remove(from: defaults, domain: domain) == 100)
        let left = defaults.persistentDomain(forName: domain) ?? [:]
        #expect(Set(left.keys) == ["NSWindow Frame main-AppWindow-1", "musicPlaylists"])
        #expect(StaleWindowFrames.remove(from: defaults, domain: domain) == 0)
    }
}
