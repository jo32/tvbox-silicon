import Testing
@testable import TVCore

struct NovelScriptMarkerTests {
    @Test func conversionKeepsIllustrationMarkersAndMetadataInPlace() {
        let marker = NovelContent.imageMarker
        let references = [
            NovelContentImage(file: "fixture-a.jpg", source: "fixture-a", alt: "图一"),
            NovelContentImage(file: "fixture-b.jpg", source: "fixture-b", alt: "图二")
        ]
        let content = NovelContent(title: "测试", paragraphs: ["", marker, "头发", "", marker, ""], images: references)
        let converted = NovelScript.traditional.convert(content)
        #expect(converted.title == "測試")
        #expect(converted.paragraphs == ["", marker, "頭髮", "", marker, ""])
        #expect(converted.images == references)
        #expect(NovelScript.original.convert(content) == content)
        #expect(content.paragraphs == ["", marker, "头发", "", marker, ""])
    }

    @Test func batchedConversionKeepsEmptyLeadingAndTrailingEntries() {
        let texts = ["", "", "测试", "", "头发", "", ""]
        #expect(NovelScript.traditional.convert(texts) == texts.map(NovelScript.traditional.convert))
        #expect(NovelScript.traditional.convert(texts).count == texts.count)
        #expect(NovelScript.simplified.convert([String]()).isEmpty)
        #expect(NovelScript.traditional.convert(["", "", ""]) == ["", "", ""])
    }
}
