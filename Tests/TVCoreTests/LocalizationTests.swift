import Foundation
import Testing
@testable import TVCore

@Test func englishIsTheFallbackAndRegionalLanguagesResolve() {
    #expect(L10n.text("Watch Now", language: "fr-FR") == "Watch Now")
    #expect(L10n.text("Sources", language: "zh-TW") == "隨選來源")
    #expect(L10n.text("Sources", language: "zh-CN") == "点播源")
    #expect(L10n.text("Sources", language: "ja-JP") == "配信ソース")
    #expect(L10n.text("Sources", language: "ko-KR") == "소스")
    #expect(L10n.text("An unknown English key", language: "ja") == "An unknown English key")
}
@Test func theAppsChoiceComesBeforeTheDevicesLanguages() {
    // Settings writes AppleLanguages in the app's own defaults (#3617): the text follows it first (#9171).
    let name = "L10nTests.languagePreferences"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    defaults.set(["ko"], forKey: L10n.AppleLanguagesKey)
    #expect(L10n.languagePreferences(defaults).first == "ko")
    #expect(L10n.resolvedLanguage(preferences: L10n.languagePreferences(defaults)) == "ko")
    // No choice of its own: the device's languages come next, in their order.
    defaults.removeObject(forKey: L10n.AppleLanguagesKey)
    let following = L10n.languagePreferences(defaults)
    #expect(!following.isEmpty)
    #expect(Array(following.prefix(Locale.preferredLanguages.count)) == Locale.preferredLanguages)
    defaults.removePersistentDomain(forName: name)
}
@Test func formattedTranslationsPreserveArguments() {
    #expect(L10n.text("The source %@ returned HTTP %lld.", "example.com", 403, language: "en") == "The source example.com returned HTTP 403.")
    #expect(L10n.text("Searched %lld of %lld sources", 2, 12, language: "ja") == "2 / 12 ソースを検索済み")
    #expect(L10n.text("Searched %lld of %lld sources", 2, 12, language: "ko") == "소스 2/12개 검색됨")
    #expect(L10n.text("Channels: %lld", 1, language: "en") == "Channels: 1")
    #expect(L10n.text("Remove %@ from favorites", "100% 日本語", language: "zh-Hant") == "取消收藏 100% 日本語")
}
#if os(macOS)
#endif
