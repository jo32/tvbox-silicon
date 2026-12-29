import Foundation
import Testing
@testable import TVCore

@Test func aLonePythonSpiderImportsAsOneSource() throws {
    let script = """
    # coding=utf-8
    import sys
    sys.path.append('..')
    from base.spider import Spider

    class Spider(Spider):
        def getName(self):
            return "蝴蝶影视"
    """
    let origin = URL(string: "https://example.com/py/%E8%9D%B4%E8%9D%B6.py")!
    let config = try Subscription.parse(Data(script.utf8), origin: origin)
    #expect(config.sites.count == 1 && config.lives.isEmpty)
    let site = try #require(config.sites.first)
    #expect(site.key == "蝴蝶" && site.name == "蝴蝶影视" && site.type == 3)
    #expect(site.api == origin.absoluteString && site.runtime == .python && site.detectedRuntime == nil)
    #expect(try site.scriptURL(origin: config.origin) == origin)
    #expect(config.isSingleSpider)
    let listing = try Subscription.parse(Data(#"{"sites":[{"key":"a","name":"A","type":3,"api":"https://example.com/py/a.py"}]}"#.utf8),
                                         origin: URL(string: "https://example.com/config.json")!)
    #expect(!listing.isSingleSpider)
    // Saved and loaded again, it is the same source.
    let saved = try JSONDecoder().decode(Subscription.self, from: JSONEncoder().encode(config))
    #expect(saved.sites.first?.runtime == .python && saved.raw["sites"]?.array?.count == 1)
}

@Test func aLoneJavaScriptSpiderImportsAsOneSource() throws {
    let script = "import { Crypto } from 'assets://js/lib/cat.js';\nexport default { init, home, category, detail, play, search };\n"
    let config = try Subscription.parse(Data(script.utf8), origin: URL(string: "https://example.com/spider?id=7")!)
    let site = try #require(config.sites.first)
    #expect(site.key == "spider" && site.runtime == .javascript && site.detectedRuntime == .javascript)
    #expect(Site.isJavaScriptSpider(Data("globalThis.__JS_SPIDER__ = { homeContent() {}, detailContent() {} }".utf8)))
}

@Test func onlyRunnableScriptsImportAsSpiders() {
    let origin = URL(string: "https://example.com/a.js")!
    // A drpy rule needs a drpy engine beside it; a web page or a JAR is not a script.
    for text in ["var rule = { title: 'x', url: '/fyclass', 推荐: '*', 一级: '*', 二级: '*', detail: 1 }",
                 "<html><script>export default { detail }</script></html>",
                 "PK\u{03}\u{04}export default { detail }",
                 "function helper() { return 1 }"] {
        #expect(Subscription.singleSpider(Data(text.utf8), origin: origin) == nil)
    }
    #expect(throws: (any Error).self) { try Subscription.parse(Data("var rule = {}".utf8), origin: origin) }
}

@Test func importedFilesLoadFromTheAppNotTheNetwork() async throws {
    let picked = FileManager.default.temporaryDirectory.appending(path: "spider-\(UUID().uuidString).py")
    try Data("from base.spider import Spider\n".utf8).write(to: picked)
    defer { try? FileManager.default.removeItem(at: picked) }
    let address = try ImportedFiles.add(picked)
    defer { ImportedFiles.remove(address.absoluteString) }
    #expect(address.host() == ImportedFiles.host && address.scheme == "https")
    #expect(try WebAddress.resolve(address.absoluteString) == address)
    #expect(SubscriptionEntry(address: address.absoluteString).title == picked.lastPathComponent)
    // Every loader reads the copy: subscription imports, plugin downloads and script modules.
    guard case .subscription(let config) = try await HTTPClient().subscriptionImport(address) else { Issue.record("not a subscription"); return }
    #expect(config.sites.first?.runtime == .python)
    #expect(try await PluginDownloads(lifetime: 0).data(at: address, http: HTTPClient()) == Data("from base.spider import Spider\n".utf8))
    #expect(!ImportedFiles.isMissing(address.absoluteString))
    ImportedFiles.remove(address.absoluteString)
    await #expect(throws: (any Error).self) { try await HTTPClient().get(address) }
    // A file's address without its copy, as on another device the subscription list synced to (#842): known as
    // missing without a fetch. Other addresses never are.
    #expect(ImportedFiles.isMissing(address.absoluteString))
    #expect(!ImportedFiles.isMissing("https://example.com/a.py"))
    // Nothing outside the folder is reachable through the reserved host.
    #expect(throws: (any Error).self) { try ImportedFiles.data(at: URL(string: "https://files.yingxia.invalid/../Preferences/x.plist")!) }
    #expect(throws: (any Error).self) { try ImportedFiles.data(at: URL(string: "https://files.yingxia.invalid/a/b.py")!) }
    // A file a config added as a file names beside itself was never added: it says so, not "another device".
    let configFile = ImportedFiles.address("tv.json")
    let beside = try #require(URL(string: "./js/ss/a.py", relativeTo: configFile)?.absoluteURL)
    do { _ = try ImportedFiles.data(at: beside); Issue.record("read a file that was never added") } catch {
        #expect(error.localizedDescription.contains("./js/ss/a.py"))
        #expect(error.localizedDescription != ImportedFiles.missingMessage)
    }
    // Right beside it too: a merged config's `./x.js` modules have one-part addresses, like a file added on its own (#4153).
    let sibling = try #require(URL(string: "./合并.js", relativeTo: configFile)?.absoluteURL)
    do { _ = try ImportedFiles.data(at: sibling); Issue.record("read a file that was never added") } catch {
        #expect(error.localizedDescription.contains("./合并.js"))
        #expect(error.localizedDescription != ImportedFiles.missingMessage)
    }
    #expect(try ImportedFiles.data(at: URL(string: "https://example.com/a.py")!) == nil)
}

/// #725: an M3U or TXT live playlist picked from Files imports as one live playlist, and its channels
/// load from the app's copy.
@Test func importedLivePlaylistFilesLoadTheirChannels() async throws {
    let playlists = [
        "m3u": "#EXTM3U\n#EXTINF:-1 group-title=\"央视\",CCTV-1\nhttps://example.com/cctv1.m3u8\n",
        "txt": "央视,#genre#\nCCTV-1,https://example.com/cctv1.m3u8\n",
    ]
    for (ext, text) in playlists {
        let picked = FileManager.default.temporaryDirectory.appending(path: "live-\(UUID().uuidString).\(ext)")
        try Data(text.utf8).write(to: picked)
        defer { try? FileManager.default.removeItem(at: picked) }
        let address = try ImportedFiles.add(picked)
        defer { ImportedFiles.remove(address.absoluteString) }
        guard case .subscription(let config) = try await HTTPClient().subscriptionImport(address) else { Issue.record("not a subscription"); continue }
        #expect(config.sites.isEmpty && config.lives.count == 1)
        let live = try #require(config.lives.first)
        let channels = try await HTTPClient().channels(live)
        #expect(channels.map(\.name) == ["CCTV-1"] && channels.first?.group == "央视", "\(ext)")
    }
}

// #4408: several scripts picked at once are each added as a spider. #10789/#10799: several subscription files
// picked at once each go in too, and a script picked beside one is attempted as its own spider while staying
// available as its supporting file (#2902).
@Test func everyPickedFileBecomesASubscription() {
    let file = { (name: String) in URL(fileURLWithPath: "/picked/" + name) }
    let scripts = [file("a.py"), file("b.PY"), file("c.js"), file("d.mjs")]
    #expect(ImportedFiles.subscriptions(among: scripts) == scripts)
    let mixed = [file("a.py"), file("sub.json"), file("c.js"), file("live.m3u")]
    #expect(ImportedFiles.subscriptions(among: mixed) == mixed)
    let subscriptions = [file("one.json"), file("two.json"), file("live.m3u")]
    #expect(ImportedFiles.subscriptions(among: subscriptions) == subscriptions)
    #expect(ImportedFiles.subscriptions(among: [file("only.py")]) == [file("only.py")])
    #expect(ImportedFiles.subscriptions(among: [file("list.txt")]) == [file("list.txt")])
    #expect(ImportedFiles.subscriptions(among: []).isEmpty)
    #expect(ImportedFiles.maySupportSubscription(file("c.js"), among: mixed))
    #expect(!ImportedFiles.maySupportSubscription(file("sub.json"), among: mixed))
    #expect(!ImportedFiles.maySupportSubscription(file("a.py"), among: scripts))
    #expect(!ImportedFiles.maySupportSubscription(file("only.py"), among: [file("only.py")]))
}

/// A failed file import's diagnostic line names the kind of file, never its content (error group a4bc0d19c6fe).
@Test func namesTheKindOfAFileThatFailedToImport() {
    #expect(ImportedFiles.looks(Data()) == "empty")
    #expect(ImportedFiles.looks(Data("PK\u{03}\u{04}rest".utf8)) == "zip")
    #expect(ImportedFiles.looks(Data([0xFF, 0xFE, 0x7B, 0x00])) == "utf16")
    #expect(ImportedFiles.looks(Data([0x00, 0x01, 0x02])) == "binary")
    #expect(ImportedFiles.looks(Data("\u{FEFF} {\"sites\": [}".utf8)) == "json")
    #expect(ImportedFiles.looks(Data("<!doctype html>".utf8)) == "markup")
    #expect(ImportedFiles.looks(Data("#EXTM3U\n".utf8)) == "playlist")
    #expect(ImportedFiles.looks(Data("var rule = { title: 'x' }".utf8)) == "rule-script")
    #expect(ImportedFiles.looks(Data("import requests\nprint(1)".utf8)) == "script")
    #expect(ImportedFiles.looks(Data("频道,http://example.com/a".utf8)) == "text")
    // GBK text ("频道") is not UTF-8.
    #expect(ImportedFiles.looks(Data([0xC6, 0xB5, 0xB5, 0xC0, 0x2C, 0x68, 0x74, 0x74, 0x70])) == "other-encoding")
    // A long UTF-8 file cut inside a character still reads as text.
    #expect(ImportedFiles.looks(Data(String(repeating: "频", count: 3000).utf8)) == "text")
    #expect(ImportedFiles.shape(of: "https://example.com/a.json") == nil)
    #expect(ImportedFiles.shape(of: ImportedFiles.address(named: "b17-not-there.JSON").absoluteString) == "ext=json looks=missing")
}

/// A private script picked on its own is one source, like the plain script it was made from (the `.yxjs` import said
/// "the data isn't in the correct format": its sealed text has none of a JavaScript spider's words).
@Test func aLonePrivateScriptImportsAsOneSource() throws {
    let sealed = [
        ("js", "YXS1.js.dev.EvNYFIb4QUUGvlz6aQgRH5O0gI899kHKFWDBGhX9QREMjSKcaQoKfk1ADVtDg6vRbP9ib-n2ONijPCERY5KRVs5dGQ-V6QTaMj7iEQXm36oWoDa9o48mSj_fRqPaXvOV-4fioqolMQ\n", SourceRuntime.javascript),
        ("py", "YXS1.py.dev.gwOhP1G_GH_3WYutJAZxj4vi5_l2R__ENZbx1gKFDkmEI5m_3v4VlFel0Av0Af6cmxTmbcGd_GvDQL2n4jP6392Wr1_7iOMV3BUV-VlYT_c5yaEKORIDdWwHz53esOMtHyXcEPay9mSGqAzIM8qG0w\n", SourceRuntime.python),
    ]
    for (language, text, runtime) in sealed {
        let origin = URL(string: "https://files.yingxia.invalid/%E8%A7%86%E9%A2%91.yx\(language)")!
        let config = try Subscription.parse(Data(text.utf8), origin: origin)
        let site = try #require(config.sites.first)
        #expect(config.sites.count == 1 && config.isSingleSpider)
        #expect(site.key == "视频" && site.type == 3 && site.runtime == runtime && site.detectedRuntime == nil)
    }
    #expect(ImportedFiles.isScript(URL(fileURLWithPath: "/tmp/a.yxjs")) && ImportedFiles.isScript(URL(fileURLWithPath: "/tmp/a.yxpy")))
    #expect(ImportedFiles.subscriptions(among: [URL(fileURLWithPath: "/tmp/a.yxjs"), URL(fileURLWithPath: "/tmp/b.yxpy")]).count == 2)
}
