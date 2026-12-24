import Foundation
import Testing
@testable import TVCore

/// A TVBox Python spider read as a comic source (#7055, #7009), mapped from the shape a
/// comic spider answers with: classes and filters at home, `vod_*` lists, play lines whose
/// episodes are chapters, and a chapter's page images from `playerContent`.
@Test func pythonSpiderHomeMapsToCategoriesFiltersAndExplore() {
    let home = ComicPythonSource.home([
        "class": [["type_id": "58", "type_name": "推荐"], ["type_id": "59", "type_name": "最新"]],
        "filters": [
            "58": [["key": "sort", "name": "排序", "init": "default",
                    "value": [["n": "默认", "v": "default"], ["n": "最新", "v": "new"]]]],
            "59": [["key": "sort", "name": "排序", "init": "default",
                    "value": [["n": "默认", "v": "default"], ["n": "话数", "v": "chapters"]]],
                   ["key": "state", "name": "状态", "init": "",
                    "value": [["n": "全部", "v": ""], ["n": "连载", "v": "serial"]]]],
        ],
        "list": [["vod_id": "1", "vod_name": "甲", "vod_pic": "http://127.0.0.1:9/py-proxy?do=py&type=img",
                  "vod_remarks": "12话"]],
    ], key: "sm", name: "SM")

    #expect(home.info.key == "sm")
    #expect(home.info.canSearch)
    #expect(home.info.hasCategoryComics)
    #expect(home.info.categoryParts.first?.categories == ["推荐", "最新"])
    #expect(home.info.categoryParts.first?.params == ["58", "59"])
    // Filters belong to the category that declared them: 推荐 (58) shows only its own
    // sort (default/new), 最新 (59) its own sort (default/chapters) and state. Neither
    // sees the other's groups or choices, and each category's keys line up position for
    // position with the options its page shows.
    #expect(home.filterKeys == ["58": ["sort"], "59": ["sort", "state"]])
    #expect(home.info.categoryOptions.count == 3)
    let recommended = home.info.visibleCategoryOptions(for: "推荐")
    #expect(recommended.map(\.label) == ["排序"])
    #expect(recommended.first?.choices.map(\.value) == ["default", "new"])
    #expect(recommended.first?.defaultValue == "default")
    #expect(recommended.count == home.filterKeys["58"]?.count)
    let latest = home.info.visibleCategoryOptions(for: "最新")
    #expect(latest.map(\.label) == ["排序", "状态"])
    #expect(latest.first?.choices.map(\.value) == ["default", "chapters"])
    #expect(latest.count == home.filterKeys["59"]?.count)
    #expect(home.comics.map(\.title) == ["甲"])
    #expect(home.comics.first?.subtitle == "12话")
    #expect(home.comics.first?.cover.hasPrefix("http://127.0.0.1") == true)

    // The reader's positional picks go back under that category's own filter keys, so no
    // foreign key rides in `extend`; an empty pick is left to the spider's own default.
    #expect(ComicPythonSource.extend(options: ["new"], filterKeys: home.filterKeys["58"] ?? [])
            == ["sort": "new"])
    #expect(ComicPythonSource.extend(options: ["chapters", "serial"], filterKeys: home.filterKeys["59"] ?? [])
            == ["sort": "chapters", "state": "serial"])
    #expect(ComicPythonSource.extend(options: ["chapters", ""], filterKeys: home.filterKeys["59"] ?? [])
            == ["sort": "chapters"])
}

@Test func pythonSpiderListsAndPagesMap() {
    let page = ComicPythonSource.page([
        "list": [["vod_id": 7, "vod_name": "乙"], ["vod_id": "7", "vod_name": "乙（重）"],
                 ["vod_id": "", "vod_name": "无 id"]],
        "page": 2, "pagecount": 3, "limit": 24, "total": 50,
    ], source: "sm", requested: 2)
    #expect(page.comics.map(\.id) == ["7"])
    #expect(page.next == .page(3))

    let last = ComicPythonSource.page(["list": [["vod_id": "8", "vod_name": "丙"]], "page": 3, "pagecount": 3],
                                      source: "sm", requested: 3)
    #expect(last.next == nil)
}

@Test func pythonSpiderDetailsSplitPlayLinesIntoChapterGroups() throws {
    let details = try ComicPythonSource.details([
        "list": [[
            "vod_id": "42", "vod_name": "丁", "vod_pic": "https://example.com/cover.jpg",
            "vod_content": "简介", "type_name": "韩漫", "vod_year": "2024",
            "vod_play_from": "蝴蝶专线$$$相关推荐",
            "vod_play_url": "第1话$c1#第2话$c2$$$戊$rel:9",
        ]],
    ], id: "42", source: "sm")
    #expect(details.comic.title == "丁")
    #expect(details.comic.tags == ["韩漫", "2024"])
    #expect(details.groups.map(\.title) == ["蝴蝶专线", "相关推荐"])
    #expect(details.groups.first?.chapters.map(\.title) == ["第1话", "第2话"])
    // A chapter carries its play line, so pages can answer playerContent(flag, value, []).
    let first = try #require(details.groups.first?.chapters.first)
    #expect(ComicPythonSource.chapterParts(first.id).flag == "蝴蝶专线")
    #expect(ComicPythonSource.chapterParts(first.id).value == "c1")
    let related = try #require(details.groups.last?.chapters.first)
    #expect(ComicPythonSource.chapterParts(related.id).value == "rel:9")
    #expect(!details.isSingle)

    // One line, no group title; no episodes at all is a one-shot.
    let single = try ComicPythonSource.details(
        ["list": [["vod_id": "1", "vod_name": "己", "vod_play_from": "线", "vod_play_url": "全一话$only"]]],
        id: "1", source: "sm")
    #expect(single.groups.map(\.title) == [""])
    let oneShot = try ComicPythonSource.details(["list": [["vod_id": "2", "vod_name": "庚"]]], id: "2", source: "sm")
    #expect(oneShot.isSingle)
    #expect(throws: (any Error).self) {
        try ComicPythonSource.details(["list": []], id: "3", source: "sm")
    }
}

@Test func pythonSpiderDetailsSplitJoinedTypeNameIntoTags() throws {
    // Some spiders join their tags in type_name with 、; each must be its own capsule, or tapping
    // one searches the whole joined string and finds nothing. Repeats and empties drop out.
    let details = try ComicPythonSource.details(
        ["list": [["vod_id": "42", "vod_name": "丁", "type_name": "韩漫、剧情, 韩漫，，都市;校园", "vod_year": "2024"]]],
        id: "42", source: "sm")
    #expect(details.comic.tags == ["韩漫", "剧情", "都市", "校园", "2024"])
    #expect(details.tags.first?.values == ["韩漫", "剧情", "都市", "校园"])

    // A runaway field is capped instead of flooding the detail page.
    let many = (1...40).map { "标签\($0)" }.joined(separator: "、")
    #expect(ComicPythonSource.tagValues(many).count == 32)
    #expect(ComicPythonSource.tagValues("韩漫") == ["韩漫"])
    #expect(ComicPythonSource.tagValues("、，").isEmpty)
}

@Test func pythonSpiderPlayerAnswersPageImages() {
    #expect(ComicPythonSource.pics(["parse": 0, "url": "https://example.com/1.jpg",
                                    "pics": ["https://example.com/1.jpg", "https://example.com/2.jpg"]])
            == ["https://example.com/1.jpg", "https://example.com/2.jpg"])
    #expect(ComicPythonSource.pics(["url": "pics://https://example.com/1.jpg&&https://example.com/2.jpg"])
            == ["https://example.com/1.jpg", "https://example.com/2.jpg"])
    #expect(ComicPythonSource.pics(["url": "https://example.com/only.jpg"]) == ["https://example.com/only.jpg"])
    #expect(ComicPythonSource.pics(["url": "", "msg": "本章暂无图片"]).isEmpty)
}

@Test func pythonSpiderPageHeadersRideWithTheirImages() {
    // A Referer-gated page: the header is kept beside each image the answer named,
    // and beside no other image on the same host.
    let images = ComicPythonSource.pics([
        "pics": ["https://img.example.com/a/1.jpg", "https://img.example.com/a/2.jpg"],
        "header": ["Referer": "https://example.com/chapter/a", "User-Agent": "SpiderUA",
                   "Cookie": "session=secret", "Authorization": "Bearer secret", "X-Token": "secret"],
    ])
    #expect(images.count == 2)
    #expect(ComicPythonSource.headers(forPage: "https://img.example.com/a/1.jpg")
            == ["Referer": "https://example.com/chapter/a", "User-Agent": "SpiderUA"])
    #expect(ComicPythonSource.headers(forPage: "https://img.example.com/a/2.jpg")
            == ["Referer": "https://example.com/chapter/a", "User-Agent": "SpiderUA"])
    #expect(ComicPythonSource.headers(forPage: "https://img.example.com/b/1.jpg").isEmpty)

    // The JSON-text form TVBox players also accept, and a later answer for the same
    // image with no header clears the one kept before it.
    _ = ComicPythonSource.pics(["url": "https://img.example.com/a/1.jpg",
                                "header": "{\"Referer\": \"https://example.com/chapter/b\"}"])
    #expect(ComicPythonSource.headers(forPage: "https://img.example.com/a/1.jpg")
            == ["Referer": "https://example.com/chapter/b"])
    _ = ComicPythonSource.pics(["url": "https://img.example.com/a/1.jpg"])
    #expect(ComicPythonSource.headers(forPage: "https://img.example.com/a/1.jpg").isEmpty)
    // The untouched page keeps its own header.
    #expect(ComicPythonSource.headers(forPage: "https://img.example.com/a/2.jpg")
            == ["Referer": "https://example.com/chapter/a", "User-Agent": "SpiderUA"])
}

@Test func pythonSpiderIsRecognisedAndNamed() {
    let spider = """
    from base.spider import Spider as BaseSpider
    class Spider(BaseSpider):
        def getName(self):
            return "SM涩漫"
        def homeContent(self, filter):
            return {}
    """
    #expect(ComicPythonSource.isPython(code: spider, origin: nil))
    #expect(ComicPythonSource.isPython(code: "anything", origin: URL(string: "https://example.com/sm.py")))
    #expect(!ComicPythonSource.isPython(code: spider, origin: URL(string: "https://example.com/sm.js")))
    #expect(!ComicPythonSource.isPython(code: "class SM extends ComicSource {}", origin: nil))

    // The declared name is kept; the key is a file name, so non-ASCII falls away, but a
    // digest of the whole name rides along: "SM漫画" cleans to the same "SM" and used to
    // replace this source silently when it was installed.
    let identity = ComicPythonSource.identity(code: spider, origin: URL(string: "https://example.com/SM__18.py"))
    #expect(identity.name == "SM涩漫")
    #expect(identity.key.hasPrefix("SM_"))
    let other = ComicPythonSource.identity(code: spider.replacingOccurrences(of: "SM涩漫", with: "SM漫画"), origin: nil)
    #expect(other.key.hasPrefix("SM_"))
    #expect(other.key != identity.key)
    // The key follows the name, not the script: a new version of the same spider, from a
    // renamed file, installs under the same key, so favorites keep pointing at it.
    let updated = ComicPythonSource.identity(code: spider + "\n# v2", origin: URL(string: "https://example.com/SM__19.py"))
    #expect(updated.key == identity.key)

    // No getName: the file it came from names it, as the sample spider is installed.
    let unnamed = ComicPythonSource.identity(code: "class Spider:\n    def homeContent(self, filter):\n        return {}",
                                             origin: URL(string: "https://example.com/SM__18.py"))
    #expect(unnamed.name == "SM__18")
    #expect(unnamed.key == "SM__18")

    // A name with no ASCII at all keys on a digest of the name, not of the script, so a
    // new version keeps the key (and its favorites) instead of installing as a new source.
    let chinese = ComicPythonSource.identity(code: spider.replacingOccurrences(of: "SM涩漫", with: "涩漫"), origin: nil)
    #expect(chinese.key.hasPrefix("py_"))
    #expect(chinese.key == ComicPythonSource.identity(code: spider.replacingOccurrences(of: "SM涩漫", with: "涩漫") + "\n# v2", origin: nil).key)
    #expect(chinese.key != ComicPythonSource.identity(code: spider.replacingOccurrences(of: "SM涩漫", with: "漫画"), origin: nil).key)

    // Installed before names carried a digest: a new version goes on under the key it has.
    #expect(ComicPythonSource.isEarlierKey("SM", of: "SM涩漫") && ComicPythonSource.isEarlierKey("py_0123456789abcdef", of: "涩漫"))
    #expect(!ComicPythonSource.isEarlierKey("Other", of: "SM涩漫"))

    // Neither: a digest of the script, stable across reinstalls of the same code.
    let anonymous = ComicPythonSource.identity(code: "class Spider: pass", origin: nil)
    #expect(anonymous.key.hasPrefix("py_"))
    #expect(anonymous.key == ComicPythonSource.identity(code: "class Spider: pass", origin: nil).key)
}

@Test func installedPythonSourceKindRoundTripsAndOlderListsStillDecode() throws {
    let python = MangaInstalledSource(key: "sm", name: "SM", version: "", origin: nil,
                                      installed: Date(timeIntervalSince1970: 0), revision: "abc", kind: "py")
    let decoded = try JSONDecoder().decode(MangaInstalledSource.self, from: JSONEncoder().encode(python))
    #expect(decoded == python)
    #expect(decoded.isPython)

    // A sources.json written before Python spiders were read has no kind.
    let older = #"{"key":"venera","name":"V","version":"1.0.0","installed":0,"revision":"x"}"#
    let legacy = try JSONDecoder().decode(MangaInstalledSource.self, from: Data(older.utf8))
    #expect(legacy.kind == nil)
    #expect(!legacy.isPython)
}

@Test func comicSourceListsMayNamePythonSpiders() {
    let list = #"[{"name":"SM","key":"sm","fileName":"sm.py","version":"1"},{"name":"V","key":"v","url":"https://example.com/v.js"}]"#
    #expect(MangaSources.listedCount(Data(list.utf8)) == 2)
}

@Test func pythonSpiderEmptyHomeKeepsItsReason() {
    // Categories beside an empty home list and the site's failure in `msg`: the explore
    // page shows the reason instead of an unexplained empty grid.
    let home = ComicPythonSource.home([
        "class": [["type_id": "1", "type_name": "全部"]],
        "list": [],
        "msg": "Network request failed: timed out",
    ], key: "wm", name: "WM")
    #expect(home.comics.isEmpty)
    #expect(home.message == "Network request failed: timed out")
    #expect(home.info.categoryParts.first?.categories == ["全部"])
}

#if os(macOS)
@Test func comicPythonProcessesTrimWhenOneProxyStopsWithoutAnotherRequest() async throws {
    let pool = ComicPythonHost()
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let executable = root.appendingPathComponent("python/bin/python3")
    try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
    // A local host that stays alive until the app closes its input.
    try "#!/bin/sh\nread line\n".write(to: executable, atomically: true, encoding: .utf8)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    var processes: [LocalJarProcess] = []
    defer {
        for process in processes { process.stop() }
        try? files.removeItem(at: root)
    }
    for index in 0..<5 {
        let job = root.appendingPathComponent(String(index))
        try files.createDirectory(at: job, withIntermediateDirectories: true)
        try Data().write(to: job.appendingPathComponent("proxy-serving"))
        let process = try LocalJarProcess(host: root, job: job, request: job, cacheRoot: root,
                                          profile: job, context: "pool test", runtime: .python)
        processes.append(process)
        await pool.track(process, for: .init(key: String(index), script: ""))
    }
    #expect(processes.allSatisfy { $0.isRunning })
    try files.removeItem(at: root.appendingPathComponent("2/proxy-serving"))
    for _ in 0..<80 where processes[2].isRunning { try await Task.sleep(for: .milliseconds(50)) }
    #expect(processes.map(\.isRunning) == [true, true, false, true, true])
}
#endif

@Test func comicHostFailuresAreLocalizedBesideCategories() throws {
    for code in ["source_network", "script_error"] {
        let failure: [String: JSONValue] = ["errorCode": .string(code), "error": .string("ValueError"), "host": .string("example.org")]
        let value = try ComicPythonHost.result([
            "result": .string(#"{"class":[{"type_id":"1","type_name":"All"}],"list":[]}"#),
            "comicFailure": .object(failure)
        ])
        let home = ComicPythonSource.home(value, key: "s", name: "S")
        #expect(home.info.categoryParts.first?.categories == ["All"])
        #expect(home.message == (code == "source_network" ? PluginFailure.message(failure)
            : L10n.text("The plugin runtime could not complete this request. Try again or use another source.")))
    }
}
