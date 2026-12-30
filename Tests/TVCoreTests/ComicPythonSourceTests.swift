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

#if os(macOS)
#endif
