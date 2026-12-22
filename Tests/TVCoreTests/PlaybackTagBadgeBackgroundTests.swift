import Foundation
import Testing
@testable import TVCore

// #6480: a switch on Settings › Playback › Video Tag Style takes the glass tile from behind each badge of a pack.
// On by default, so nobody's player changes until they turn it off; the other looks never draw a badge tile.

private func freshDefaults() throws -> UserDefaults {
    try #require(UserDefaults(suiteName: "tag-badge-background-\(UUID().uuidString)"))
}

@Test func badgeBackgroundIsOnUntilTurnedOff() throws {
    let defaults = try freshDefaults()
    // Nothing saved: the tiles the player always drew, and the standard style is unchanged.
    #expect(PlaybackTagStyle.load(defaults).badgeBackground)
    #expect(PlaybackTagStyle.load(defaults) == PlaybackTagStyle())
    #expect(PlaybackTagStyle().badgeTiles)

    defaults.set(false, forKey: PlaybackTagStyle.badgeBackgroundKey)
    #expect(!PlaybackTagStyle.load(defaults).badgeBackground)
    #expect(!PlaybackTagStyle.load(defaults).badgeTiles)
    defaults.set(true, forKey: PlaybackTagStyle.badgeBackgroundKey)
    #expect(PlaybackTagStyle.load(defaults).badgeBackground)

    // Settings saved before the switch existed (look, size, hidden kinds) keep the tiles.
    let older = try freshDefaults()
    older.set("badges", forKey: PlaybackTagStyle.lookKey); older.set("large", forKey: PlaybackTagStyle.sizeKey)
    older.set("fileSize", forKey: PlaybackTagStyle.hiddenKey)
    #expect(PlaybackTagStyle.load(older) == PlaybackTagStyle(look: .badges, size: .large, hidden: [.fileSize], badgeBackground: true))
}

@Test func badgeBackgroundIgnoresAValueNoSwitchHolds() throws {
    // A damaged or hand-edited backup can leave text or a list under the key: the tiles stay on rather than vanish.
    #expect(PlaybackTagStyle.badgeBackground(nil))
    #expect(PlaybackTagStyle.badgeBackground("off"))
    #expect(PlaybackTagStyle.badgeBackground("false"))
    #expect(PlaybackTagStyle.badgeBackground(["no"]))
    #expect(PlaybackTagStyle.badgeBackground(true))
    #expect(!PlaybackTagStyle.badgeBackground(false))

    let defaults = try freshDefaults()
    defaults.set("off", forKey: PlaybackTagStyle.badgeBackgroundKey)
    #expect(PlaybackTagStyle.load(defaults).badgeBackground)
    defaults.set(["no"], forKey: PlaybackTagStyle.badgeBackgroundKey)
    #expect(PlaybackTagStyle.load(defaults).badgeBackground)
}

@Test func badgeBackgroundRoundTripsWithTheRestOfTheStyle() throws {
    let defaults = try freshDefaults()
    defaults.set("badges", forKey: PlaybackTagStyle.lookKey); defaults.set("small", forKey: PlaybackTagStyle.sizeKey)
    defaults.set("bitrate", forKey: PlaybackTagStyle.hiddenKey); defaults.set(false, forKey: PlaybackTagStyle.badgeBackgroundKey)
    let style = PlaybackTagStyle(look: .badges, size: .small, hidden: [.bitrate], badgeBackground: false)
    #expect(PlaybackTagStyle.load(defaults) == style)
    // The switch only ever changes the badges' tiles: two styles apart in it alone differ, nothing else does.
    #expect(style != PlaybackTagStyle(look: .badges, size: .small, hidden: [.bitrate]))
    #expect(style.shown(PlaybackTagStyle.samples) == PlaybackTagStyle(look: .badges, size: .small, hidden: [.bitrate]).shown(PlaybackTagStyle.samples))

    // Two stores keep their own switch.
    let other = try freshDefaults()
    #expect(PlaybackTagStyle.load(other).badgeBackground)
    other.set(false, forKey: PlaybackTagStyle.badgeBackgroundKey)
    defaults.set(true, forKey: PlaybackTagStyle.badgeBackgroundKey)
    #expect(PlaybackTagStyle.load(defaults).badgeBackground && !PlaybackTagStyle.load(other).badgeBackground)
}

@Test func badgeTilesBelongToTheBadgesLookAlone() {
    // Plain, capsules and colors draw tags, not badge pictures: the switch has nothing to take away there,
    // whichever way it is set, and their own capsules are left as they are.
    for look in PlaybackTagStyle.Look.allCases where look != .badges {
        #expect(!PlaybackTagStyle(look: look, badgeBackground: true).badgeTiles)
        #expect(!PlaybackTagStyle(look: look, badgeBackground: false).badgeTiles)
    }
    #expect(PlaybackTagStyle(look: .badges, badgeBackground: true).badgeTiles)
    #expect(!PlaybackTagStyle(look: .badges, badgeBackground: false).badgeTiles)
}

/// The views can't run in a unit test, so this reads their source: the badge row draws each tile from the style it
/// is handed, the player and Settings' preview both hand it the style with the switch read through
/// `PlaybackTagStyle.badgeBackground`, and a backup carries it.
@Test func badgeBackgroundReachesThePlayerSettingsAndBackups() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) throws -> String { try String(contentsOf: root.appending(path: path), encoding: .utf8) }
    let player = try source("App/PlayerView.swift")
    #expect(player.contains("tile: style.badgeTiles"))
    #expect(player.contains("PlaybackBadgeRow(badges: pictures, tags: shown, style: style"))
    #expect(player.contains("PlaybackTagStyle.badgeBackground(UserDefaults.standard.object(forKey: PlaybackTagStyle.badgeBackgroundKey))"))
    let page = try source("App/PlaybackTagStyleView.swift")
    #expect(page.contains("PlaybackBadgeRow(badges: badges, tags: tags, style: style)"))
    #expect(page.contains("PlaybackTagStyle.badgeBackground(UserDefaults.standard.object(forKey: PlaybackTagStyle.badgeBackgroundKey))"))
    // The switch is on the page for iPhone, iPad and Mac, and on Apple TV.
    #expect(page.components(separatedBy: "isOn: badgeBackgroundBinding").count == 3)
    let store = try source("App/Store.swift")
    #expect(store.contains("PlaybackTagStyle.badgeBackgroundKey: .bool"))
}
