import Foundation
import Testing
@testable import TVCore

// #3221: Legado book source replaceRule rules scrub a chapter's title and paragraphs.

private func sourceJSON(_ replaceRule: String) -> String {
    // A minimal Legado book source whose replaceRule is the JSON text Legado stores in it.
    let object: [String: Any] = [
        "bookSourceUrl": "https://novel.example/api",
        "bookSourceName": "Test",
        "bookSourceType": 0,
        "searchUrl": "/search",
        "replaceRule": replaceRule,
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

@Test func novelReplaceRulesParsesLegadoJSONAndAppliesInOrder() throws {
    let raw = """
    [
      {"name":"去广告","isEnabled":true,"isRegex":true,"pattern":"【广告】.*?【/广告】","replacement":""},
      {"name":"订正","isEnabled":true,"isRegex":true,"pattern":"(第)(\\\\d+)章","replacement":"$1 $2"},
      {"name":"关闭的","isEnabled":false,"isRegex":false,"pattern":"保留","replacement":"删除"},
      {"name":"字面量","isEnabled":true,"isRegex":false,"pattern":"笔趣阁","replacement":"书城"}
    ]
    """
    let rules = NovelReplaceRules.parse(raw)
    #expect(rules.map(\.name) == ["去广告", "订正", "字面量"])
    #expect(rules.allSatisfy { $0.isEnabled })
    #expect(rules.map(\.isRegex) == [true, true, false])
    #expect(rules[1].replacement == "$1 $2")

    let source = try #require(NovelSource(object: try JSONSerialization.jsonObject(with: Data(sourceJSON(raw).utf8)) as! [String: Any]))
    #expect(source.replaceRules == rules)

    let applied = NovelReplaceRules.apply(rules, title: "第12章 笔趣阁", paragraphs: [
        "【广告】买彩票【/广告】正文开始",
        "笔趣阁首发，保留这两个字",
    ])
    // Rules run in order: ad scrub, the regex group rewrite, the literal swap; the disabled rule does nothing.
    #expect(applied.title == "第 12 书城")
    #expect(applied.paragraphs == ["正文开始", "书城首发，保留这两个字"])
}

@Test func novelReplaceRulesSkipsInvalidRegexAndEmptyText() {
    let rules = NovelReplaceRules.parse("""
    [
      {"name":"坏正则","isEnabled":true,"isRegex":true,"pattern":"(","replacement":"x"},
      {"name":"没规则名","isRegex":true,"pattern":"\\\\d+","replacement":"N"}
    ]
    """)
    #expect(rules.count == 2)
    #expect(NovelReplaceRules.applying(rules, to: "第 12 章") == "第 N 章")
    #expect(NovelReplaceRules.applying(rules, to: "") == "")
    #expect(NovelReplaceRules.applying([], to: "原文") == "原文")
    // A rule with no pattern does nothing.
    let patternless = [NovelReplaceRule(name: "空", isRegex: true, pattern: "", replacement: "x")]
    #expect(NovelReplaceRules.applying(patternless, to: "原文") == "原文")
}

@Test func novelReplaceRulesReadsArrayObjectsAndOldEnabledKey() throws {
    // Some lists put the array itself in the source, and older lists use `enabled`.
    let source = sourceJSON("""
    [{"name":"一","enabled":false,"isRegex":false,"pattern":"甲","replacement":"乙"},
     {"name":"二","isRegex":false,"pattern":"丙","replacement":"丁"}]
    """)
    let object = try JSONSerialization.jsonObject(with: Data(source.utf8)) as! [String: Any]
    let parsed = try #require(NovelSource(object: object))
    let rules = parsed.replaceRules
    #expect(rules.count == 1)
    #expect(rules.first?.name == "二")
    #expect(NovelReplaceRules.applying(rules, to: "甲丙") == "甲丁")
    // A single rule object also parses.
    let single = NovelReplaceRules.parse(#"{"name":"单","isRegex":true,"pattern":"a+","replacement":"A"}"#)
    #expect(single.count == 1)
    #expect(NovelReplaceRules.applying(single, to: "baaa") == "bA")
}

@Test func novelReplaceRulesKeepsImagesAndRoundTripsTheRevision() throws {
    let rules = NovelReplaceRules.parse(#"[{"isEnabled":true,"isRegex":false,"pattern":"广告","replacement":""}]"#)
    let images = [NovelContentImage(file: "1.png", source: "OEBPS/1.png", alt: "图")]
    let content = NovelContent(title: "广告标题", paragraphs: ["广告段", "正文"], images: images)
    let scrubbed = NovelReplaceRules.apply(rules, to: content)
    #expect(scrubbed.title == "标题")
    #expect(scrubbed.paragraphs == ["段", "正文"])
    #expect(scrubbed.images == images)
    // The revision marker is optional, so chapters saved before it still decode.
    var marked = scrubbed
    marked.rulesRevision = "rev-1"
    let roundTrip = try JSONDecoder().decode(NovelContent.self, from: try JSONEncoder().encode(marked))
    #expect(roundTrip == marked)
    #expect(roundTrip.rulesRevision == "rev-1")
    let old = try JSONDecoder().decode(NovelContent.self, from: Data(#"{"title":"t","paragraphs":["p"]}"#.utf8))
    #expect(old.rulesRevision == nil)
}

@Test func novelReplaceRulesIgnoresMissingOrBrokenValues() {
    #expect(NovelReplaceRules.rules(fromSourceJSON: #"{"bookSourceUrl":"x"}"#).isEmpty)
    #expect(NovelReplaceRules.rules(fromSourceJSON: #"{"replaceRule":""}"#).isEmpty)
    #expect(NovelReplaceRules.rules(fromSourceJSON: #"{"replaceRule":"not json"}"#).isEmpty)
    #expect(NovelReplaceRules.rules(fromSourceJSON: "{").isEmpty)
    #expect(NovelReplaceRules.rules(fromSourceJSON: #"{"replaceRule":[{"pattern":""}]}"#).isEmpty)
    #expect(NovelReplaceRules.parse("").isEmpty)
    #expect(NovelReplaceRules.parse("[]").isEmpty)
    // Java $n group references become the ICU template NSRegularExpression expects; a lone dollar stays literal.
    #expect(NovelReplaceRules.template("$1-$2") == "$1-$2")
    #expect(NovelReplaceRules.template("价格$") == "价格\\$")
    #expect(NovelReplaceRules.template("a\\b") == "a\\\\b")
}
