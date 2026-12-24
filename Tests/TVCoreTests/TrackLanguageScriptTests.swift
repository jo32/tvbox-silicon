import Testing
@testable import TVCore

@Test func explicitChineseScriptTakesPrecedenceOverRegion() {
    #expect(TrackLanguage.related("zh-Hant-CN", "zh-Hant"))
    #expect(!TrackLanguage.related("zh-Hant-CN", "zh-Hans"))
    #expect(TrackLanguage.related("zh-Hans-TW", "zh-Hans"))
    #expect(!TrackLanguage.related("zh-Hans-TW", "zh-Hant"))
    #expect(TrackLanguage.related("chi_HANT_SG", "zh-TW"))
    #expect(!TrackLanguage.related("chi_HANT_SG", "zh-CN"))

    // Exact tags and unqualified regional inference retain existing behavior.
    #expect(TrackLanguage.candidates("zh-Hant-CN", among: ["zh-Hant", "zh-Hans", "zh-Hant-CN"]) == [2])
    #expect(TrackLanguage.candidates("zh-Hant-CN", among: ["zh-Hans", "zh-Hant"]) == [1])
    #expect(TrackLanguage.related("zh-CN", "zh-Hans"))
    #expect(TrackLanguage.related("zh-TW", "zh-Hant"))
}
