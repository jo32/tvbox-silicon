import Foundation
import Testing
@testable import TVCore

/// Favorites backups exported by AngelLive come over to the plugins of the same platforms (#7421).
struct AngelLiveFavoritesTests {
    private func target(_ id: String, _ manifest: String = "{}") throws -> AngelLiveFavorites.Target {
        let record = LivePlugins.Installed(pluginId: id, version: "1", name: id, summary: "", sha256: "", zipURLs: [], source: nil, icon: nil, tint: nil,
                                           requiresLogin: false, installedAt: Date(timeIntervalSince1970: 0))
        let object = try #require(JSONValue.parse(manifest)?.object)
        return AngelLiveFavorites.Target(id: id, platform: LivePlatform(plugin: record), manifest: object)
    }

    private func read(_ text: String) throws -> (backup: AngelLiveFavorites.Backup, unreadable: Int) {
        try AngelLiveFavorites.read(Data(text.utf8))
    }

    @Test func readsBothExportFormats() throws {
        let own = try read("""
        {"app":"AngelLive","version":1,"favorites":[
            {"liveType":"alpha","roomId":"12","userId":"u1","userName":"Host","roomTitle":"Title","roomCover":"","userHeadImg":"https://example.com/a.jpg"},
            {"liveType":"alpha"}
        ]}
        """)
        #expect(!own.backup.byPluginID && own.unreadable == 1)
        #expect(own.backup.entries == [AngelLiveFavorites.Entry(site: "alpha", roomID: "12", userID: "u1", host: "Host", title: "Title", cover: "https://example.com/a.jpg")])
        let simple = try read(#"[{"siteId":"alpha","roomId":"34","userName":"Host","face":"https://example.com/b.jpg"}]"#)
        #expect(simple.backup.byPluginID)
        #expect(simple.backup.entries == [AngelLiveFavorites.Entry(site: "alpha", roomID: "34", host: "Host", cover: "https://example.com/b.jpg")])
        for other in [#"{"sites":[]}"#, #"[{"name":"other"}]"#, "not json"] {
            #expect((try? read(other)) == nil)
        }
    }

    @Test func matchesPluginsByTheFormatTheyWereExportedIn() throws {
        let targets = [try target("first", #"{"liveTypes":["second"],"sessionMigration":{"legacyPluginIds":["old"]}}"#), try target("second")]
        #expect(AngelLiveFavorites.target("second", in: targets, byPluginID: false)?.plugin == "first")
        #expect(AngelLiveFavorites.target("second", in: targets, byPluginID: true)?.plugin == "second")
        #expect(AngelLiveFavorites.target("old", in: targets, byPluginID: false)?.plugin == "first")
        #expect(AngelLiveFavorites.target("none", in: targets, byPluginID: false) == nil)
    }

    @MainActor @Test func addsEachRoomOnceAndReportsWhatIsLeft() throws {
        let suite = "favorites.angellive." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let favorites = Favorites(defaults: defaults)
        let alpha = try target("alpha")
        favorites.toggle(.live(LiveRoom(platform: alpha.platform, roomID: "1", title: "", host: "Saved", cover: nil, online: 0, area: "").channel))

        let backup = AngelLiveFavorites.Backup(entries: [
            .init(site: "alpha", roomID: "1", userID: "u"),
            .init(site: "alpha", roomID: "2", userID: "u2", cover: "file:///tmp/a.jpg"),
            .init(site: "beta", roomID: "3"),
            .init(site: "beta", roomID: "4")
        ], byPluginID: true)
        let found = AngelLiveFavorites.channels(backup, targets: [alpha])
        let report = AngelLiveFavorites.add(found, unreadable: 1, to: favorites)
        #expect(report == AngelLiveFavorites.Report(added: 1, existing: 1, missing: 2, missingPlatforms: ["beta"], skipped: 1))
        let added = try #require(Favorites(defaults: defaults).liveChannels.last)
        #expect(added.url.absoluteString == "alpha-plugin-live://room/2?u=u2")
        #expect(added.name == "2" && added.logo == nil && added.sourceID == alpha.platform.source.id)
        #expect(AngelLiveFavorites.add(found, unreadable: 0, to: favorites).existing == 2)
    }

    @MainActor @Test func importingAgainContinuesPastTheLimit() throws {
        let suite = "favorites.angellive." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let favorites = Favorites(defaults: defaults)
        let entries = (0...AngelLiveFavorites.most).map { AngelLiveFavorites.Entry(site: "alpha", roomID: String($0)) }
        let alpha = try target("alpha")
        let found = AngelLiveFavorites.channels(.init(entries: entries, byPluginID: true), targets: [alpha])
        let first = AngelLiveFavorites.add(found, unreadable: 0, to: favorites)
        #expect(first.added == AngelLiveFavorites.most && first.skipped == 1)
        let second = AngelLiveFavorites.add(found, unreadable: 0, to: favorites)
        #expect(second == AngelLiveFavorites.Report(added: 1, existing: AngelLiveFavorites.most))
    }
}
