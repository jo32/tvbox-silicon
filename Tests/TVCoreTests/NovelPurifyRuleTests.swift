import Foundation
import Testing
@testable import TVCore

private func book(name: String = "测试之书", sourceKey: String = "https://books.example.com") -> NovelBook {
    NovelBook(sourceKey: sourceKey, url: "https://books.example.com/book/1", name: name)
}

@Test func literalAndRegexRulesRunInOrder() {
    let deleteAd = NovelPurifyRule(pattern: "[广告]", replacement: "", appliesToBody: true)
    let regex = NovelPurifyRule(pattern: #"第(\d+)章"#, replacement: "Chapter $1",
                                usesRegex: true, appliesToBody: true)
    let outcome = NovelPurifyEngine.apply("第3章[广告] 正文", rules: [deleteAd, regex])
    #expect(outcome.timedOutRules.isEmpty)
    #expect(outcome.invalidRules.isEmpty)
    #expect(outcome.text == "Chapter 3 正文")
    #expect(NovelPurifyEngine.apply("", rules: [deleteAd]).text == "")
}

@Test func scopeAndExcludeScopeLimitWhereRulesRun() {
    let myBook = book(name: "三体", sourceKey: "https://example.org")
    let otherBook = book(name: "球状闪电", sourceKey: "https://other.org")
    let scoped = NovelPurifyRule(pattern: "AD", replacement: "", scope: "三体; https://OTHER.org/ ")
    #expect(scoped.scopeMatches(myBook))
    #expect(scoped.scopeMatches(otherBook))
    let excluded = NovelPurifyRule(pattern: "AD", replacement: "", excludeScope: "https://example.org")
    #expect(!excluded.scopeMatches(myBook))
    let content = NovelContent(title: "AD", paragraphs: ["AD paragraph"])
    let purified = NovelPurifyEngine.apply(content, rules: [scoped, excluded], book: myBook)
    #expect(purified.title == "AD")
    #expect(purified.paragraphs == ["AD paragraph"])
    let otherPurified = NovelPurifyEngine.apply(content, rules: [scoped], book: book(name: "其他书"))
    #expect(otherPurified.paragraphs == [" paragraph"])
}

@Test func targetsKeepTitlesAndImageMarkersSafe() {
    let body = NovelPurifyRule(pattern: "SPAM", replacement: "", appliesToBody: true, appliesToTitle: false)
    let title = NovelPurifyRule(pattern: "SPAM", replacement: "★", appliesToBody: false, appliesToTitle: true)
    let disabled = NovelPurifyRule(pattern: "★", replacement: "", appliesToBody: true, enabled: false)
    let content = NovelContent(title: "SPAM 第一章", paragraphs: ["SPAM", NovelContent.imageMarker, "SPAM end"],
                               images: [])
    let purified = NovelPurifyEngine.apply(content, rules: [body, title, disabled], book: book())
    #expect(purified.title == "★ 第一章")
    #expect(purified.paragraphs == ["", NovelContent.imageMarker, " end"])
    #expect(purified.images == [])
}

@Test func validationReportsBadRulesAndTimeoutIsClamped() {
    #expect(NovelPurifyRule(pattern: "").validationError != nil)
    #expect(NovelPurifyRule(pattern: "(", usesRegex: true).validationError != nil)
    #expect(NovelPurifyRule(pattern: "x", appliesToBody: false, appliesToTitle: false).validationError != nil)
    #expect(NovelPurifyRule(pattern: String(repeating: "a", count: 4001)).validationError != nil)
    let good = NovelPurifyRule(pattern: #"a+"#, replacement: "b", usesRegex: true)
    #expect(good.validationError == nil)
    #expect(NovelPurifyRule(timeoutMs: 1).clampedTimeoutMs == NovelPurifyRule.timeoutRange.lowerBound)
    #expect(NovelPurifyRule(timeoutMs: 999999).clampedTimeoutMs == NovelPurifyRule.timeoutRange.upperBound)
    let invalid = NovelPurifyEngine.apply("abc", rules: [NovelPurifyRule(pattern: "(", usesRegex: true)])
    #expect(invalid.text == "abc")
    #expect(invalid.invalidRules.count == 1)
}

@Test func storePersistsOrderAndImportsSeveralFormats() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("novel-purify-tests-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = NovelPurifyStore(root: dir)
    #expect(store.snapshot().isEmpty)
    let first = NovelPurifyRule(name: "First", pattern: "a", replacement: "b")
    let second = NovelPurifyRule(name: "Second", pattern: "c", replacement: "d")
    store.save([second, first])
    #expect(NovelPurifyStore(root: dir).snapshot().map(\.name) == ["Second", "First"])
    let revision = store.revision
    let exported = try store.exportData()
    #expect(exported.count > 0)

    let legacy = Data(#"{"replaceRules":[{"rule":"[广告]","replacement":""}]}"#.utf8)
    let lines = Data("SPAM=>\n# comment\n(\\d+)章=>第$1章\n".utf8)
    let firstImport = store.importData(legacy)
    #expect(firstImport.added == 1)
    #expect(firstImport.skipped.isEmpty)
    let secondImport = store.importData(lines)
    #expect(secondImport.added == 2)
    #expect(store.revision > revision)
    #expect(store.snapshot().count == 5)
    #expect(store.snapshot().last?.usesRegex == true)
    #expect(store.snapshot().last?.foundationTemplate() == #"第\1章"#)

    let broken = store.importData(Data("not a rule file".utf8))
    #expect(broken.added == 0)
    #expect(!broken.skipped.isEmpty)
    #expect(store.snapshot().count == 5)
}

@Test func readerAndManagerHonourTheRuleContract() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let reader = try String(contentsOf: root.appending(path: "App/NovelReaderView.swift"), encoding: .utf8)
    #expect(reader.contains("NovelPurifyEngine.apply(NovelStore.shared.script.convert(source)"))
    #expect(reader.contains("displayTitles = nil"))
    #expect(reader.contains("NovelPurifyRulesView { model.reconvert() }"))
    let manager = try String(contentsOf: root.appending(path: "App/NovelPurifyRulesView.swift"), encoding: .utf8)
    for requirement in ["NovelPurifyStore.shared.save(updated)", "NovelPurifyStore.shared.importData",
                        ".fileExporter", "NovelPurifyRuleEditor", "moveSelected(by:", "confirmingDelete"] {
        #expect(manager.contains(requirement))
    }
}
