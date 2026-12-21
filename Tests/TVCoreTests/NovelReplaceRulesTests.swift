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

    let applied = NovelReplaceRules.apply(rules, to: NovelContent(title: "第12章 笔趣阁", paragraphs: [
        "【广告】买彩票【/广告】正文开始",
        "笔趣阁首发，保留这两个字",
    ]))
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
    let outcome = NovelReplaceRules.cleaned(NovelContent(title: "", paragraphs: ["第 12 章", ""]), rules: rules)
    #expect(outcome.content.paragraphs == ["第 N 章", ""])
    #expect(outcome.skipped == [.init(name: "坏正则", reason: .invalid)])
    #expect(NovelReplaceRules.apply([], to: NovelContent(title: "", paragraphs: ["原文"])).paragraphs == ["原文"])
    // A rule with no pattern does nothing.
    let patternless = [NovelReplaceRule(name: "空", isRegex: true, pattern: "", replacement: "x")]
    #expect(NovelReplaceRules.apply(patternless, to: NovelContent(title: "", paragraphs: ["原文"])).paragraphs == ["原文"])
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
    #expect(NovelReplaceRules.apply(rules, to: NovelContent(title: "", paragraphs: ["甲丙"])).paragraphs == ["甲丁"])
    // A single rule object also parses.
    let single = NovelReplaceRules.parse(#"{"name":"单","isRegex":true,"pattern":"a+","replacement":"A"}"#)
    #expect(single.count == 1)
    #expect(NovelReplaceRules.apply(single, to: NovelContent(title: "", paragraphs: ["baaa"])).paragraphs == ["bA"])
}

@Test func novelReplaceRulesKeepsImagesAndTheirMarkers() {
    // A rule that matches every character would also rewrite an illustration's marker.
    let rules = [NovelReplaceRule(name: "每个字", isRegex: true, pattern: ".", replacement: "字")]
    let images = [NovelContentImage(file: "1.png", source: "OEBPS/1.png", alt: "图")]
    let marker = NovelContent.imageMarker
    let content = NovelContent(title: "标题", paragraphs: ["广告", marker, "正文"], images: images)
    let cleaned = NovelReplaceRules.apply(rules, to: content)
    #expect(cleaned.title == "字字")
    #expect(cleaned.paragraphs == ["字字", marker, "字字"])
    #expect(cleaned.images == images)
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

// jo32's review of #8392: source rules can stall reading, can grow the text without limit, and must never rewrite
// the only offline copy of a chapter.

/// A clock that moves a whole second each time it is read, so any deadline passes on the next look.
private final class SteppingClock: @unchecked Sendable {
    private var now = ContinuousClock.now
    func read() -> ContinuousClock.Instant { now += .seconds(1); return now }
}

@Test func novelReplaceRulesSkipsARuleThatRunsOutOfTime() {
    let rules = [
        NovelReplaceRule(name: "慢", isRegex: true, pattern: "a", replacement: "b"),
        NovelReplaceRule(name: "快", isRegex: false, pattern: "c", replacement: "d"),
    ]
    let content = NovelContent(title: "", paragraphs: ["aaa", "ccc"])
    // Each rule gets 100 ms, and the clock jumps a second at every look: each rule is already late when it reaches
    // its first paragraph, so it is dropped and the text it was given is kept.
    let clock = SteppingClock()
    let outcome = NovelReplaceRules.cleaned(content, rules: rules, limits: .init(perRule: .milliseconds(100), perChapter: .seconds(10)), clock: clock.read)
    #expect(outcome.content.paragraphs == ["aaa", "ccc"])
    #expect(outcome.skipped == [.init(name: "慢", reason: .timedOut), .init(name: "快", reason: .timedOut)])
    // With room in the chapter budget the next rule still runs.
    let roomy = NovelReplaceRules.cleaned(content, rules: rules, limits: .init(perRule: .seconds(30), perChapter: .seconds(60)), clock: SteppingClock().read)
    #expect(roomy.content.paragraphs == ["bbb", "ddd"])
    #expect(roomy.skipped.isEmpty)
    // Past the chapter's budget, rules not reached are skipped too.
    let spent = NovelReplaceRules.cleaned(content, rules: rules, limits: .init(perRule: .seconds(30), perChapter: .seconds(2)), clock: SteppingClock().read)
    #expect(spent.content.paragraphs == ["aaa", "ccc"])
    #expect(spent.skipped.map(\.reason) == [.timedOut, .timedOut])
}

@Test func novelReplaceRulesStopsABacktrackingPatternInRealTime() {
    // Nested quantifiers on a line with no match backtrack exponentially; the matcher's progress callback lets the
    // deadline stop it, and the paragraph is shown as the source gave it.
    let rules = [NovelReplaceRule(name: "回溯", isRegex: true, pattern: "(a+)+$", replacement: "")]
    let line = String(repeating: "a", count: 40) + "!"
    let started = ContinuousClock.now
    let outcome = NovelReplaceRules.cleaned(NovelContent(title: "", paragraphs: [line]), rules: rules,
                                            limits: .init(perRule: .milliseconds(50), perChapter: .milliseconds(200)))
    #expect(ContinuousClock.now - started < .seconds(5))
    #expect(outcome.content.paragraphs == [line])
    #expect(outcome.skipped == [.init(name: "回溯", reason: .timedOut)])
}

@Test func novelReplaceRulesRefusesTextThatGrowsPastTheLimit() {
    let content = NovelContent(title: "第一章", paragraphs: ["正文一段。", "正文二段。"])
    // An empty match at every position, replaced by a long string: without a limit this multiplies the chapter.
    let rules = [
        NovelReplaceRule(name: "膨胀", isRegex: true, pattern: "x*", replacement: String(repeating: "广告", count: 50)),
        NovelReplaceRule(name: "正常", isRegex: false, pattern: "正文", replacement: "内容"),
    ]
    let outcome = NovelReplaceRules.cleaned(content, rules: rules)
    #expect(outcome.skipped == [.init(name: "膨胀", reason: .tooLong)])
    // The rule after it still runs on the text the bad rule was given.
    #expect(outcome.content.title == "第一章")
    #expect(outcome.content.paragraphs == ["内容一段。", "内容二段。"])

    // Up to twice the source's length is allowed; past it is not.
    let doubling = [NovelReplaceRule(name: "加倍", isRegex: true, pattern: "(.)", replacement: "$1$1")]
    #expect(NovelReplaceRules.apply(doubling, to: NovelContent(title: "", paragraphs: ["abc"])).paragraphs == ["aabbcc"])
    let twice = doubling + doubling
    let capped = NovelReplaceRules.cleaned(NovelContent(title: "", paragraphs: ["abc"]), rules: twice)
    #expect(capped.content.paragraphs == ["aabbcc"])
    #expect(capped.skipped == [.init(name: "加倍", reason: .tooLong)])
    // A long chapter may grow by at most `extra` characters, however many times it would double.
    let long = String(repeating: "字", count: 1_000)
    let tight = NovelReplaceRules.cleaned(NovelContent(title: "", paragraphs: [long]), rules: doubling,
                                          limits: .init(extra: 10))
    #expect(tight.content.paragraphs == [long])
    #expect(tight.skipped.map(\.reason) == [.tooLong])
}

@Test func novelReplaceRulesNeverLeaveAChapterEmpty() {
    let content = NovelContent(title: "第一章", paragraphs: ["正文"])
    let rules = [
        NovelReplaceRule(name: "全删", isRegex: true, pattern: "[\\s\\S]+", replacement: ""),
        NovelReplaceRule(name: "坏正则", isRegex: true, pattern: "([", replacement: ""),
    ]
    let outcome = NovelReplaceRules.cleaned(content, rules: rules)
    #expect(outcome.content == content)
    #expect(outcome.skipped == [.init(name: "全删", reason: .emptied), .init(name: "坏正则", reason: .invalid)])
}

@Test func novelSavedChapterKeepsTheSourcesTextWhileRulesClean() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "novel-rules-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "0-abc.json")
    let source = NovelContent(title: "第一章【广告】", paragraphs: ["【广告】正文", "第二段"])
    let rules = NovelReplaceRules.parse(#"[{"name":"去广告","isRegex":false,"pattern":"【广告】","replacement":""}]"#)

    // What NovelBooks.content does with a chapter from the network: saves the source's text, shows the cleaned copy.
    NovelBooks.save(source, to: file)
    let written = try Data(contentsOf: file)
    let fresh = NovelReplaceRules.apply(rules, to: source)
    #expect(fresh.title == "第一章")
    #expect(fresh.paragraphs == ["正文", "第二段"])
    #expect(NovelBooks.saved(file) == source)

    // Read back from disk and shown again, the file is untouched.
    let saved = try #require(NovelBooks.saved(file))
    #expect(NovelReplaceRules.apply(rules, to: saved) == fresh)
    #expect(try Data(contentsOf: file) == written)

    // A rule that would wipe the chapter is skipped, and with no rules at all the source's text is shown again.
    let wipe = [NovelReplaceRule(name: "全删", isRegex: true, pattern: "[\\s\\S]+", replacement: "")]
    #expect(NovelReplaceRules.apply(wipe, to: saved) == source)
    #expect(NovelReplaceRules.apply([], to: saved) == source)
    #expect(try Data(contentsOf: file) == written)
}
