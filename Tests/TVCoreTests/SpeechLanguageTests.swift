import Foundation
import Testing
@testable import TVCore

/// #3932: the assistant's microphone listens in the app's language, in the device's region when it can.
@Suite struct SpeechLanguageTests {
    let supported = ["zh_CN", "zh_TW", "zh_HK", "ja_JP", "ko_KR", "en_US", "en_GB", "yue_CN"]

    @Test func listensInTheAppsLanguage() {
        #expect(SpeechLanguage.identifier(appLanguage: "zh-Hans", current: "zh_CN", supported: supported) == "zh_CN")
        #expect(SpeechLanguage.identifier(appLanguage: "zh-Hans", current: "en_US", supported: supported) == "zh_CN")
        #expect(SpeechLanguage.identifier(appLanguage: "zh-Hant", current: "zh-Hant_HK", supported: supported) == "zh_HK")
        #expect(SpeechLanguage.identifier(appLanguage: "zh-Hant", current: "zh_CN", supported: supported) == "zh_TW")
        #expect(SpeechLanguage.identifier(appLanguage: "en", current: "en_GB@calendar=gregorian", supported: supported) == "en_GB")
        #expect(SpeechLanguage.identifier(appLanguage: "en", current: "zh_CN", supported: supported) == "en_US")
        #expect(SpeechLanguage.identifier(appLanguage: "ja", current: "ja_JP", supported: supported) == "ja_JP")
        #expect(SpeechLanguage.identifier(appLanguage: "ko", current: "en_US", supported: []) == "ko-KR")
    }

    @Test func heardTextFollowsTypedText() {
        #expect(SpeechLanguage.joined("", "推荐一部电影") == "推荐一部电影")
        #expect(SpeechLanguage.joined("帮我", "找钢铁侠") == "帮我找钢铁侠")
        #expect(SpeechLanguage.joined("Find", "Iron Man") == "Find Iron Man")
    }
}
