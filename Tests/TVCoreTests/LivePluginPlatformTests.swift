import Foundation
import Testing
@testable import TVCore

struct LivePluginPlatformTests {
    private func installed(_ id: String) -> LivePlugins.Installed {
        LivePlugins.Installed(pluginId: id, version: "1", name: id, summary: "", sha256: "", zipURLs: [], source: nil, icon: nil, tint: nil,
                              requiresLogin: false, installedAt: Date(timeIntervalSince1970: 0))
    }

    @Test func pluginCategoriesPreserveTheirParentChildStructure() throws {
        let reply = try #require(JSONValue.parse(#"""
        [
            {"id":"1","title":"游戏","subList":[
                {"id":"11","title":"全部"},
                {"id":"12","title":"英雄联盟"},
                {"id":"13","title":"王者荣耀"}
            ]},
            {"id":"2","name":"户外","children":[
                {"id":"21","name":"户外直播"}
            ]},
            {"id":"3","title":"颜值"}
        ]
        """#))
        let groups = LivePluginCatalog.parseAreaGroups(reply)
        #expect(groups.count == 3)
        #expect(groups[0].name == "游戏")
        #expect(groups[0].isHierarchical)
        #expect(groups[0].areas.map(\.name) == ["全部", "英雄联盟", "王者荣耀"])
        #expect(groups[0].areas.map(\.id) == ["1\u{1F}11", "1\u{1F}12", "1\u{1F}13"])
        #expect(groups[1].name == "户外")
        #expect(groups[1].areas.map(\.id) == ["2\u{1F}21"])
        #expect(!groups[2].isHierarchical)
        #expect(groups[2].areas == [LiveArea(id: "3", name: "颜值")])
    }

    @Test func pluginCategoryParserKeepsFlatCompatibilityAndHomeFeed() throws {
        let reply = try #require(JSONValue.parse(#"""
        {"categories":[
            {"id":"1","title":"全部"},
            {"id":"2","name":"游戏"},
            {"id":"3","title":"户外","subList":[]},
            {"id":"4","title":"broken","children":[{"id":"","title":""}]}
        ]}
        """#))
        let groups = LivePluginCatalog.parseAreaGroups(reply, includesHome: true)
        #expect(groups.count == 4)
        #expect(groups[0].areas.first?.id == LivePluginCatalog.homeArea)
        #expect(groups[1].areas == [LiveArea(id: "1", name: "全部")])
        #expect(groups[2].areas == [LiveArea(id: "2", name: "游戏")])
        #expect(groups[3].areas == [LiveArea(id: "3", name: "户外")])
    }

    @Test func pluginFlatCategoryLabelsRemainCompatibleAndDeduplicated() throws {
        let reply = try #require(JSONValue.parse(#"""
        [
            {"id":"1","title":"游戏","subList":[
                {"id":"11","title":"全部"},
                {"id":"12","title":"英雄联盟"},
                {"id":"12","title":"重复项目"}
            ]},
            {"id":"2","title":"体育","subList":[
                {"id":"21","title":"全部"}
            ]},
            {"id":"3","title":"颜值"}
        ]
        """#))
        let areas = LivePluginCatalog.parseAreas(reply)
        #expect(areas.map(\.name) == ["游戏 · 全部", "英雄联盟", "体育", "颜值"])
        #expect(areas.map(\.id) == ["1\u{1F}11", "1\u{1F}12", "2\u{1F}21", "3"])
    }

    /// Plugin IDs may start with a digit, "-" or ".", which a URL scheme can't (report fcf1a90b1cfb: a launch crash).
    @Test func everyValidPluginIDMakesAUsableScheme() throws {
        for id in ["douyu", "9xiu", "17live", "-live", ".live", "_live", "___", "a_b.c-d"] {
            #expect(LivePlugins.validID(id))
            let platform = LivePlatform(plugin: installed(id))
            #expect(platform.scheme.first?.isLetter == true, "\(id) -> \(platform.scheme)")
            let rooms = try #require(URL(string: "\(platform.scheme)://rooms"), "\(id) -> \(platform.scheme)")
            #expect(platform.source.url == rooms)
            #expect(URL(string: "\(platform.scheme)://room/123") != nil)
            let shown = Subscription(origin: URL(string: "https://example.org/tv.json")!, importedAt: Date(), sites: [], lives: [], raw: [:]).withLivePlugins([platform])
            #expect(shown.lives.map(\.url) == [rooms])
        }
        // IDs that already started with a letter keep their address, so saved channels still open.
        #expect(LivePlatform(plugin: installed("Douyu")).scheme == "douyu-plugin-live")
        #expect(LivePlatform(plugin: installed("9xiu")).scheme == "p9xiu-plugin-live")
    }

    /// A platform's sign-in page can give every visitor the cookie its plugin names as the sign-in's (#9221): the page is
    /// told from a real sign-in by that cookie changing, not by the others it keeps setting.
    @Test func aGuestCookieReadsTheSameUntilSomeoneSignsIn() throws {
        let flow = try #require(LivePluginLoginFlow(["loginURL": .string("https://login.example.com/"),
                                                     "cookieDomains": .array([.string("example.com")]),
                                                     "authSignalCookies": .array([.string("Ticket")])]))
        func cookie(_ name: String, _ value: String, _ domain: String = ".example.com") throws -> HTTPCookie {
            try #require(HTTPCookie(properties: [.name: name, .value: value, .domain: domain, .path: "/"]))
        }
        #expect(flow.header(from: [try cookie("visit", "1")]) == nil)
        let guest = [try cookie("Ticket", "guest"), try cookie("visit", "1")]
        #expect(flow.header(from: guest) != nil)
        #expect(flow.signature(of: guest) == flow.signature(of: [try cookie("visit", "2"), try cookie("Ticket", "guest"),
                                                                 try cookie("Ticket", "x", ".elsewhere.com")]))
        #expect(flow.signature(of: guest) != flow.signature(of: [try cookie("Ticket", "member"), try cookie("visit", "1")]))
    }

    /// Douyu's plugin says it needs no account (`auth.required: false`) yet signs in on the web or by QR code for
    /// better picture; its page must still offer that. Huya has no sign-in at all.
    @Test func pluginsThatCanSignInOfferItEvenWhenNotRequired() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "live-plugins-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let plugins = LivePlugins(defaults: UserDefaults(suiteName: UUID().uuidString)!, folder: folder)
        let manifests = [
            "douyu": #"{"pluginId":"douyu","auth":{"required":false,"credentialKinds":["cookie"]},"loginFlow":{"kind":"webview","loginURL":"https://www.douyu.com/member/login","cookieDomains":["douyu.com"]},"loginChallenge":{"kind":"qrcode","minLoginChallengeProtocol":1,"functions":{"create":"createLoginChallenge","poll":"pollLoginChallenge"}}}"#,
            "qronly": #"{"pluginId":"qronly","loginChallenge":{"kind":"qrcode","functions":{"create":"createLoginChallenge","poll":"pollLoginChallenge"}}}"#,
            "huya": #"{"pluginId":"huya","auth":{"required":false}}"#,
        ]
        for (id, manifest) in manifests {
            let directory = plugins.directory(id)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(manifest.utf8).write(to: directory.appending(path: "manifest.json"))
        }
        #expect(await plugins.offersSignIn("douyu"))
        #expect(await plugins.offersSignIn("qronly"))
        #expect(await !plugins.offersSignIn("huya"))
    }

    /// A room's FLV stream goes on only from the same quality, still FLV: another one can't join the same playlist.
    @Test func aRoomsStreamGoesOnFromTheSameQuality() throws {
        let options = LivePluginCatalog.options(try #require(JSONValue.parse(#"""
        [{"cdn":"a","qualitys":[
            {"title":"HD","url":"https://example.com/hd.flv?sign=2","liveCodeType":"flv","headers":{"Referer":"https://example.com/"}},
            {"title":"SD","url":"https://example.com/sd.m3u8","liveCodeType":"m3u8"}
        ]}]
        """#)))
        try #require(options.map(\.flv) == [true, false])
        let fresh = LivePluginCatalog.renewed(options[0], option: 0)
        #expect(fresh?.url.absoluteString == "https://example.com/hd.flv?sign=2")
        #expect(fresh?.headers["Referer"] == "https://example.com/")
        #expect(LivePluginCatalog.renewed(options[0], option: 1) == nil)
        #expect(LivePluginCatalog.renewed(options[1], option: 1) == nil)
    }

    /// A plugin keeping a whole channel list in `Host.storage` (an M3U of over 1 MB) stopped the Apple TV app, whose
    /// preferences may not pass about 1 MB (#8059, #8064): long values go to files, short ones stay in the preferences.
    @Test func longPluginStorageValuesStayOutOfThePreferences() throws {
        let suite = "LivePluginStorageTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = LivePluginStorage(id: "big", defaults: defaults, folder: folder)

        let list = String(repeating: "#EXTINF:-1,CCTV\nhttp://example.com/1.m3u8\n", count: 40_000)
        storage.set("cache", list)
        storage.set("token", "abc")
        #expect(storage.get("cache") == list)
        #expect(storage.get("token") == "abc")
        let kept = try #require(defaults.dictionary(forKey: storage.key))
        #expect(kept.keys.sorted() == ["token"])

        // A short value replacing a long one goes back to the preferences, and its file goes.
        storage.set("cache", "small")
        #expect(storage.get("cache") == "small")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        storage.set("cache", nil)
        storage.set("token", nil)
        #expect(storage.get("cache") == nil)
        #expect(defaults.dictionary(forKey: storage.key) == nil)

        // Many short values together stay under the plugin's share of the preferences.
        for index in 0..<100 { storage.set("key\(index)", String(repeating: "x", count: 1_000)) }
        let size = (defaults.dictionary(forKey: storage.key) ?? [:]).reduce(0) { $0 + $1.key.utf8.count + (($1.value as? String)?.utf8.count ?? 0) }
        #expect(size <= LivePluginStorage.totalLimit)
        #expect((0..<100).allSatisfy { storage.get("key\($0)") == String(repeating: "x", count: 1_000) })
    }

    /// Long values an earlier version saved in the preferences move to their files at launch, every plugin's at once.
    @Test func longPluginStorageValuesSavedEarlierMoveToFilesAtLaunch() throws {
        let suite = "LivePluginStorageTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = { (id: String) in root.appending(path: id, directoryHint: .isDirectory) }
        let first = LivePluginStorage(id: "first", defaults: defaults, folder: folder("first"))
        let second = LivePluginStorage(id: "second", defaults: defaults, folder: folder("second"))
        let small = LivePluginStorage(id: "small", defaults: defaults, folder: folder("small"))
        let list = String(repeating: "y", count: 300_000)
        defaults.set(["cache": list, "token": "abc"], forKey: first.key)
        defaults.set(["cache": list], forKey: second.key)
        defaults.set(["token": "def"], forKey: small.key)

        LivePluginStorage.moveLongValues(in: defaults, folder: folder)
        #expect(defaults.dictionary(forKey: first.key)?.keys.sorted() == ["token"])
        #expect(defaults.object(forKey: second.key) == nil)
        #expect(defaults.dictionary(forKey: small.key)?.keys.sorted() == ["token"])
        #expect(first.get("cache") == list && first.get("token") == "abc")
        #expect(second.get("cache") == list)
        #expect(small.get("token") == "def")
    }

    /// The diagnostic log names the biggest preferences once they near what tvOS allows, and never a value.
    @Test func largePreferencesAreNamedWithoutTheirValues() throws {
        #expect(LivePluginStorage.largePreferences(["small": "secret", "n": 1], over: 1_000) == nil)
        let note = try #require(LivePluginStorage.largePreferences(["list": Data(count: 2_000), "small": "secret", "other": ["a", "b"]], over: 1_000))
        #expect(note.contains("in all; list=2"))
        #expect(note.contains("small=") && !note.contains("secret"))
    }
}


@Test func pluginSignInEvidenceRequiresAnExplicitAnswer() {
    #expect(LivePluginSignInEvidence.interpret(["valid": .bool(true)]) == .valid)
    #expect(LivePluginSignInEvidence.interpret(["loggedIn": .bool(false)]) == .expired)
    #expect(LivePluginSignInEvidence.interpret(["state": .string("valid")]) == .valid)
    #expect(LivePluginSignInEvidence.interpret(["status": .string("expired")]) == .expired)
    #expect(LivePluginSignInEvidence.interpret(["status": .string("timeout")]) == .unknown)
    #expect(LivePluginSignInEvidence.interpret(["status": .string("future_status")]) == .unknown)
    #expect(LivePluginSignInEvidence.interpret(["status": .string("ok"), "ok": .bool(true)]) == .unknown)
    #expect(LivePluginSignInEvidence.interpret(["valid": .bool(true), "state": .string("invalid")]) == .unknown)
    #expect(LivePluginSignInEvidence.interpret([:]) == .unknown)
}

@Test func pluginSignInEvidenceRevisionInvalidatesOnlyItsPlugin() {
    let first = UUID().uuidString, second = UUID().uuidString
    let old = LivePluginAccounts.revision(first)
    let other = LivePluginAccounts.revision(second)
    LivePluginAccounts.invalidate(first)
    #expect(LivePluginAccounts.revision(first) != old)
    #expect(LivePluginAccounts.revision(second) == other)
    let changed = LivePluginAccounts.revision(first)
    LivePluginAccounts.invalidate(first)
    #expect(LivePluginAccounts.revision(first) != changed)
    #expect(LivePluginAccounts.revision(first) != old)
}
