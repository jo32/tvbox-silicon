import Testing
@testable import TVCore

/// A rule removes its text everywhere, drops paragraphs it empties, and never blanks a chapter.
@Test func novelPurifyRemovesSiteText() {
    let content = NovelContent(title: "第一章", paragraphs: ["正文开始。", "最新网址：example.com", "正文继续，最新网址：example.com 别忘了。"])
    let cleaned = NovelPurify(rules: ["最新网址：example.com"]).apply(content)
    #expect(cleaned.paragraphs == ["正文开始。", "正文继续， 别忘了。"])
    #expect(cleaned.title == "第一章")
    #expect(NovelPurify(rules: []).apply(content).paragraphs == content.paragraphs)
    #expect(NovelPurify(rules: ["  "]).apply(content).paragraphs == content.paragraphs)
    let only = NovelContent(title: "x", paragraphs: ["广告"])
    #expect(NovelPurify(rules: ["广告"]).apply(only).paragraphs == ["广告"])
}
