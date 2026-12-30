import TVCore
import XCTest
@testable import PlaybackHistoryQA

@MainActor final class DiscoverBackupTests: XCTestCase {
    func testDiscoverLayoutSurvivesBackupAndRestore() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("popular,following,favorites", forKey: "discover.sectionOrder")
        defaults.set("hero,people", forKey: "discover.hiddenSections")
        defaults.set(false, forKey: "discover.doubanShown")
        let keys = Store.backupSettings
        let data = try JSONEncoder().encode(BackupSettings.read(defaults, keys: keys))
        let saved = try JSONDecoder().decode([String: BackupValue].self, from: data)
        let (values, refused) = Store.restorableSettings(saved)
        XCTAssertTrue(refused.isEmpty)
        defaults.removePersistentDomain(forName: suite)
        defaults.set("genres", forKey: "discover.hiddenSections")
        BackupSettings.write(values, to: defaults, keys: keys, mode: .merge)
        XCTAssertEqual(defaults.string(forKey: "discover.hiddenSections"), "genres")
        XCTAssertEqual(defaults.string(forKey: "discover.sectionOrder"), "popular,following,favorites")
        XCTAssertEqual(defaults.object(forKey: "discover.doubanShown") as? Bool, false)
        BackupSettings.write(values, to: defaults, keys: keys, mode: .replace)
        XCTAssertEqual(defaults.string(forKey: "discover.hiddenSections"), "hero,people")
        BackupSettings.write([:], to: defaults, keys: keys, mode: .replace, covered: Store.legacyBackupSettings)
        XCTAssertEqual(defaults.string(forKey: "discover.hiddenSections"), "hero,people")
    }

    func testDiscoverLayoutRejectsInvalidBackupValues() {
        let damaged: [String: BackupValue] = [
            "discover.sectionOrder": .string("popular,popular"),
            "discover.hiddenSections": .string("unknown"),
            "discover.doubanShown": .string("false"),
        ]
        XCTAssertEqual(Store.restorableSettings(damaged).refused, Set(damaged.keys))
        let empty: [String: BackupValue] = ["discover.hiddenSections": .string("")]
        XCTAssertEqual(Store.restorableSettings(empty).accepted, empty)
    }

    /// Edit Layout's newer switches (#6905, #6742, #6854) go into a backup and come back from it, and only as on or off.
    func testEditLayoutSwitchesSurviveBackupAndRestore() throws {
        let switches = ["discover.tiltSnow": true, "discover.autoplayTrailers": false, "discover.autoSearchSources": false, "favorites.discoverMovies": true]
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (key, on) in switches { defaults.set(on, forKey: key) }
        let keys = Store.backupSettings
        let data = try JSONEncoder().encode(BackupSettings.read(defaults, keys: keys))
        let saved = try JSONDecoder().decode([String: BackupValue].self, from: data)
        for key in switches.keys { XCTAssertNotNil(saved[key], key) }
        let (values, refused) = Store.restorableSettings(saved)
        XCTAssertTrue(refused.isEmpty)
        defaults.removePersistentDomain(forName: suite)
        for (key, on) in switches { defaults.set(!on, forKey: key) }
        BackupSettings.write(values, to: defaults, keys: keys, mode: .replace)
        for (key, on) in switches { XCTAssertEqual(defaults.object(forKey: key) as? Bool, on, key) }

        let damaged: [String: BackupValue] = [
            "discover.autoplayTrailers": .string("false"), "discover.autoSearchSources": .int(0), "favorites.discoverMovies": .double(1),
        ]
        XCTAssertEqual(Store.restorableSettings(damaged).refused, Set(damaged.keys))
    }

    func testDoubanCategoryVisibilityRespectsMasterAndEachChoice() {
        typealias Feed = DoubanCatalog.Feed
        XCTAssertEqual(Feed.visible(master: true, movies: true, series: true, variety: true), Feed.allCases)
        XCTAssertEqual(Feed.visible(master: true, movies: false, series: true, variety: true), [.television, .variety])
        XCTAssertEqual(Feed.visible(master: true, movies: true, series: false, variety: true), [.movies, .variety])
        XCTAssertEqual(Feed.visible(master: true, movies: true, series: true, variety: false), [.movies, .television])
        XCTAssertTrue(Feed.visible(master: true, movies: false, series: false, variety: false).isEmpty)
        XCTAssertTrue(Feed.visible(master: false, movies: true, series: true, variety: true).isEmpty)
    }

    func testDoubanCategoriesSurviveBackupIndependentlyOfMasterSwitch() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let choices = ["discover.doubanShown": false, "discover.doubanMoviesShown": false,
                       "discover.doubanSeriesShown": true, "discover.doubanVarietyShown": false]
        let keys = Store.backupSettings
        for (key, on) in choices { defaults.set(on, forKey: key) }
        let saved = BackupSettings.read(defaults, keys: keys)
        let (values, refused) = Store.restorableSettings(saved)
        XCTAssertTrue(refused.isEmpty)
        for (key, on) in choices { defaults.set(!on, forKey: key) }
        BackupSettings.write(values, to: defaults, keys: keys, mode: .replace)
        for (key, on) in choices { XCTAssertEqual(defaults.object(forKey: key) as? Bool, on, key) }

        // An older backup has only the master switch; it cannot overwrite the newer saved feed choices.
        let old = ["discover.doubanShown": BackupValue.bool(true)]
        BackupSettings.write(old, to: defaults, keys: keys, mode: .replace, covered: Set(old.keys))
        XCTAssertTrue(defaults.bool(forKey: "discover.doubanShown"))
        for (key, on) in choices where key != "discover.doubanShown" {
            XCTAssertEqual(defaults.object(forKey: key) as? Bool, on, key)
        }
        let damaged = ["discover.doubanMoviesShown": BackupValue.int(0)]
        XCTAssertEqual(Store.restorableSettings(damaged).refused, Set(damaged.keys))
    }

    func testReplaceKeepsSectionsOutsideTheBackupOrRefused() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("popular,following", forKey: "discover.sectionOrder")
        defaults.set("people", forKey: "discover.hiddenSections")
        defaults.set(true, forKey: "discover.doubanShown")
        let saved: [String: BackupValue] = ["discover.sectionOrder": .string("hero,popular"), "discover.hiddenSections": .string("douban")]
        let (values, refused) = Store.restorableSettings(saved)
        BackupSettings.write(values, to: defaults, keys: Store.backupSettings, mode: .replace,
                             covered: Set(saved.keys).subtracting(refused))
        XCTAssertEqual(defaults.string(forKey: "discover.sectionOrder"), "popular,following")
        XCTAssertEqual(defaults.string(forKey: "discover.hiddenSections"), "people")
        XCTAssertTrue(defaults.bool(forKey: "discover.doubanShown"))
    }

    func testMusicShelfOrderKeepsCurrentDefaultAndPersistsReordering() {
        let sections = ["charts", "playlists", "albums", "moreCharts"].map {
            MusicBrowseSection(id: $0, title: $0, collections: [])
        }
        XCTAssertEqual(MusicBrowse.ordered(sections, saved: "").map(\.id), sections.map(\.id))

        let saved = MusicBrowse.storingShelfOrder(["albums", "charts", "playlists", "moreCharts"], preserving: "")
        XCTAssertEqual(MusicBrowse.ordered(sections, saved: saved).map(\.id),
                       ["albums", "charts", "playlists", "moreCharts"])
        XCTAssertEqual(MusicBrowse.shelfOrder(saved), ["albums", "charts", "playlists", "moreCharts"])
    }

    func testMusicShelfOrderRetainsUnavailableShelfIDs() {
        let old = MusicBrowse.storingShelfOrder(["charts", "hidden", "playlists"], preserving: "")
        let withUnavailable = MusicBrowse.storingShelfOrder(["albums", "charts", "playlists"], preserving: old)
        XCTAssertEqual(MusicBrowse.shelfOrder(withUnavailable), ["albums", "charts", "hidden", "playlists"])

        let offline = #"[ "charts", "offline", "playlists" ]"#
        let saved = MusicBrowse.storingShelfOrder(["albums", "charts", "playlists"], preserving: offline)
        XCTAssertEqual(MusicBrowse.shelfOrder(saved), ["albums", "charts", "offline", "playlists"])
    }

    func testMusicShelfStyleSwitchPersistsAndRejectsUnknownBackupValues() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(MusicBrowse.ShelfStyle.stored(defaults.string(forKey: MusicBrowse.shelfStyleKey)), .thumbnails)
        defaults.set(MusicBrowse.ShelfStyle.list.rawValue, forKey: MusicBrowse.shelfStyleKey)
        XCTAssertEqual(MusicBrowse.ShelfStyle.stored(defaults.string(forKey: MusicBrowse.shelfStyleKey)), .list)

        let valid: [String: BackupValue] = [MusicBrowse.shelfStyleKey: .string(MusicBrowse.ShelfStyle.list.rawValue)]
        XCTAssertEqual(Store.restorableSettings(valid).accepted, valid)
        let invalid: [String: BackupValue] = [MusicBrowse.shelfStyleKey: .string("cards")]
        XCTAssertEqual(Store.restorableSettings(invalid).refused, Set(invalid.keys))
    }
}

#if os(iOS)
import SwiftUI

@MainActor final class DiscoverBackdropTests: XCTestCase {
    func testCoverCanShrinkAfterFillingTheSafeArea() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }
        let paint = DiscoverPaint(image: try XCTUnwrap(image.cgImage), red: 0, green: 0, blue: 0)
        let width = window.bounds.width / 2
        let backdrop = DiscoverBackdrop(paint: paint, width: width, heroHeight: 200, scrollY: 0, trailer: nil, playsTrailer: false)
        let host = UIHostingController(rootView: backdrop)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        // Let SwiftUI deliver the initial geometry before proposing the narrower page after a turn.
        try await Task.sleep(for: .milliseconds(100))
        let size = host.sizeThatFits(in: CGSize(width: width, height: window.bounds.height))
        XCTAssertEqual(size.width, width, accuracy: 1)
    }
}
#endif
