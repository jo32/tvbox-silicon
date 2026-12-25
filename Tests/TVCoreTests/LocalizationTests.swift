import Foundation
import Testing
@testable import TVCore

@Test func eachSupportedLanguageHasDistinctTranslations() {
    let expected = ["en": "Settings", "zh-Hans": "设置", "zh-Hant": "設定", "ja": "設定", "ko": "설정"]
    for language in L10n.supportedLanguages {
        #expect(L10n.text("Settings", language: language) == expected[language])
        #expect(!L10n.text("Your cinema,\non every screen.", language: language).contains("\\n"))
    }
    #expect(L10n.text("Sources", language: "zh-Hans") == "点播源")
    #expect(L10n.text("Sources", language: "zh-Hant") == "隨選來源")
    #expect(L10n.text("Sources", language: "ja") == "配信ソース")
    #expect(L10n.text("Sources", language: "ko") == "소스")
}
@Test func englishIsTheFallbackAndRegionalLanguagesResolve() {
    #expect(L10n.text("Watch Now", language: "fr-FR") == "Watch Now")
    #expect(L10n.text("Sources", language: "zh-TW") == "隨選來源")
    #expect(L10n.text("Sources", language: "zh-CN") == "点播源")
    #expect(L10n.text("Sources", language: "ja-JP") == "配信ソース")
    #expect(L10n.text("Sources", language: "ko-KR") == "소스")
    #expect(L10n.text("An unknown English key", language: "ja") == "An unknown English key")
}
@Test func theLanguageWantedFirstDecidesTheText() {
    // The list is what the app shows in (#9171): its own choice first, then the device's.
    #expect(L10n.match(["ja", "en"]) == "ja")
    #expect(L10n.match(["zh-TW", "en"]) == "zh-Hant")
    #expect(L10n.match(["zh-CN"]) == "zh-Hans")
    #expect(L10n.match(["fr-FR", "ko-KR"]) == "ko")
    #expect(L10n.match(["fr-FR"]) == "en")
    #expect(L10n.match([]) == "en")
    // A language the app isn't translated into leaves the next one to decide, as Apple's own matching does.
    #expect(L10n.resolvedLanguage(preferences: ["fr-FR", "ja"]) == "ja")
    #expect(L10n.resolvedLanguage(preferences: ["de-DE", "en-GB"]) == "en")
    // A language asked for by name wins over the list.
    #expect(L10n.resolvedLanguage("zh-Hant", preferences: ["ja"]) == "zh-Hant")
}
@Test func theLanguageWorkedOutIsKeptUntilItIsReadAgain() {
    // The language is worked out from the preferences, and kept while a page reads its hundreds of keys. What #9171 was:
    // the answer was the one the bundle fixed at launch, so a new language needed a restart; `languageChanged()` is what
    // says the preferences must be read afresh (#9171).
    L10n.languageChanged()
    let first = L10n.resolvedLanguage()
    #expect(L10n.supportedLanguages.contains(first))
    // Reading it again while nothing changes says the same, whatever the viewer's languages are.
    #expect(L10n.resolvedLanguage() == first)
    L10n.languageChanged()
    #expect(L10n.resolvedLanguage() == first)
    // A list asked for is answered for itself, whatever was worked out before.
    #expect(L10n.resolvedLanguage(preferences: ["ja", "en"]) == "ja")
    #expect(L10n.resolvedLanguage(preferences: ["ko", "en"]) == "ko")
    #expect(L10n.resolvedLanguage(preferences: ["ja", "en"]) == "ja")
    // Explicit languages, and the text they read, never went through it.
    #expect(L10n.text("Settings", language: "zh-Hant") == "設定")
    #expect(L10n.resolvedLanguage("zh-Hant", preferences: ["ja"]) == "zh-Hant")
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
@Test func textReadsTheLanguageWantedAtEachLookup() {
    // Text is read in the language wanted at that lookup, not one fixed when the bundle loaded (#9171): a restart was
    // needed because the bundle's own preference never changed. The same key reads in each language in one process.
    #expect(L10n.text("Settings", language: "ko") == "설정")
    #expect(L10n.text("Settings", language: "zh-Hans") == "设置")
    #expect(L10n.text("Settings", language: "zh-Hant") == "設定")
    #expect(L10n.text("Sources", language: "ja") != L10n.text("Sources", language: "ko"))
    // Formatting follows the same language, so a number reads as that language writes it.
    #expect(L10n.text("Searched %lld of %lld sources", 2, 12, language: "ja") == "2 / 12 ソースを検索済み")
}
@Test func watchNowSettingsAreTranslated() {
    let expected = ["en": "Show on Watch Now", "zh-Hans": "在“现在观看”中显示", "zh-Hant": "在「立即觀看」中顯示", "ja": "「今すぐ観る」に表示", "ko": "‘지금 보기’에 표시"]
    for language in L10n.supportedLanguages {
        #expect(L10n.text("Show on Watch Now", language: language) == expected[language])
        if language != "en" {
            #expect(L10n.text("Choose what Watch Now shows in Settings.", language: language) != "Choose what Watch Now shows in Settings.")
        }
    }
}
@Test func watchNowSourceActionsAreTranslated() {
    #expect(L10n.text("Search This Source", language: "zh-Hans") == "在此源中搜索")
    #expect(L10n.text("Manage Sources", language: "zh-Hant") == "管理隨選來源")
    #expect(L10n.text("Manage Sources", language: "ja") == "配信ソースを管理")
}
@Test func feedbackPasteImageStringsAreTranslated() {
    let paste = ["en": "Paste Image", "zh-Hans": "粘贴图片", "zh-Hant": "貼上圖片", "ja": "画像を貼り付け", "ko": "이미지 붙여넣기"]
    for language in L10n.supportedLanguages {
        #expect(L10n.text("Paste Image", language: language) == paste[language])
        if language != "en" {
            #expect(L10n.text("The clipboard doesn't contain an image.", language: language) != "The clipboard doesn't contain an image.")
        }
    }
}
@Test func formattedTranslationsPreserveArguments() {
    #expect(L10n.text("The source %@ returned HTTP %lld.", "example.com", 403, language: "en") == "The source example.com returned HTTP 403.")
    #expect(L10n.text("Searched %lld of %lld sources", 2, 12, language: "ja") == "2 / 12 ソースを検索済み")
    #expect(L10n.text("Searched %lld of %lld sources", 2, 12, language: "ko") == "소스 2/12개 검색됨")
    #expect(L10n.text("Channels: %lld", 1, language: "en") == "Channels: 1")
    #expect(L10n.text("Remove %@ from favorites", "100% 日本語", language: "zh-Hant") == "取消收藏 100% 日本語")
}
@Test func missingGroupDoesNotPersistLocalizedText() throws {
    let channels = try Playlist.parse("#EXTM3U\n#EXTINF:-1,News\nhttps://example.com/live.m3u8", origin: URL(string: "https://example.com/list.m3u")!)
    #expect(channels[0].group.isEmpty)
    #expect(channels[0].id == "|News|https://example.com/live.m3u8")
}
@Test func pluginFailuresExplainTheReasonAndKeepTheTrace() {
    let crash: [String: JSONValue] = ["error": .string("java.lang.ArrayIndexOutOfBoundsException"), "errorCode": .string("plugin_crash"),
                                      "trace": .string("java.lang.ArrayIndexOutOfBoundsException\n\tat com.github.catvod.spider.Xb6v.searchContent(Unknown Source)")]
    #expect(PluginFailure.message(crash, language: "en") == "The source's plugin crashed. The site may have changed; try another source.")
    #expect(PluginFailure.diagnostic(source: "Xb6v", crash).hasPrefix("source=Xb6v code=plugin_crash java.lang.ArrayIndexOutOfBoundsException\n"))
    #expect(PluginFailure.diagnostic(source: "Xb6v", crash).contains("Xb6v.searchContent"))
    let android: [String: JSONValue] = ["error": .string("NoClassDefFoundError"), "errorCode": .string("unsupported_android"), "missingClass": .string("android.util.AtomicFile")]
    #expect(PluginFailure.message(android, language: "en") == "This source needs an Android feature that isn't supported yet: android.util.AtomicFile.")
    #expect(PluginFailure.diagnostic(source: "Luck", android) == "source=Luck code=unsupported_android NoClassDefFoundError missingClass=android.util.AtomicFile")
    let screen: [String: JSONValue] = ["error": .string("java.lang.RuntimeException: Stub!"), "errorCode": .string("android_screen")]
    #expect(PluginFailure.message(screen, language: "zh-Hans") == "此条目会打开来源自带的设置或登录界面（例如二维码），映匣无法显示。请改在“设置 → 网盘账号”中登录。")
    #expect(PluginFailure.inPlugin(screen))
    #expect(PluginFailure.message(["error": .string("boom")], language: "en") == "Plugin error: boom")
    let told: [String: JSONValue] = ["error": .string("java.lang.Exception: 还没有配置115 Cookie，请先到配置中心登录"), "errorCode": .string("plugin_message"),
                                     "message": .string("还没有配置115 Cookie，请先到配置中心登录")]
    #expect(PluginFailure.message(told, language: "zh-Hans") == "来源提示：还没有配置115 Cookie，请先到配置中心登录")
    #expect(!PluginFailure.inPlugin(told))
}
@Test func embeddedPluginFailuresAreLocalizedAndKeepTheNativeReason() {
    let failure: [String: JSONValue] = ["error": .string("The embedded plugin request failed. See diagnostic logs."), "errorCode": .string("embedded_request")]
    let expected = [
        "en": "The plugin runtime could not complete this request. Try again or use another source.",
        "zh-Hans": "插件运行时无法完成此请求，请重试或使用其他来源。",
        "zh-Hant": "外掛執行環境無法完成此請求，請重試或使用其他來源。",
        "ja": "プラグインの実行環境でリクエストを完了できませんでした。再試行するか、別のソースを使用してください。"
    ]
    for (language, message) in expected {
        #expect(PluginFailure.message(failure, language: language) == message)
    }
    #expect(PluginFailure.diagnostic(source: "test", failure) == "source=test code=embedded_request The embedded plugin request failed. See diagnostic logs.")
}
#if os(macOS)
@Test func structuredPluginFailuresAreLocalizedWithoutChangingHostOrStatus() {
    let failure: [String: JSONValue] = ["error": .string("raw diagnostic"), "errorCode": .string("source_http"), "host": .string("example.com"), "status": .number(403)]
    #expect(LocalJarHost.errorMessage(failure, language: "zh-Hant") == "來源 example.com 回傳 HTTP 403。")
    #expect(LocalJarHost.errorMessage(failure, language: "en") == "The source example.com returned HTTP 403.")
    #expect(LocalJarHost.errorMessage(["result": .string("{}")], language: "ja") == nil)
}
#endif

@Test func cloudLoginHandoffKeepsTheProviderWithoutDependingOnEpisodeFlags() {
    let failure: [String: JSONValue] = ["error": .string("plugin QR login"), "errorCode": .string("cloud_login_required"), "drive": .string("quark")]
    #expect(CloudDriveLoginRequired(envelope: failure) == .quark)
    #expect(PluginFailure.message(failure, language: "en") == "This line plays from Quark, but its sign-in code couldn't be shown. Choose another line.")
    #expect(!PluginFailure.inPlugin(failure))
    #expect(CloudDriveLoginRequired(envelope: ["errorCode": .string("cloud_login_required"), "drive": .string("unknown")]) == nil)
}

@Test func sourceTextIsShownInTheAppsScript() {
    // A source's synopsis, as sources write it, under a Traditional interface; and the other way.
    #expect(ContentText.display("这部电影讲述了一个关于梦想与成长的故事。", language: "zh-Hant", enabled: true) == "這部電影講述了一個關於夢想與成長的故事。")
    #expect(ContentText.display("這部電影講述了一個關於夢想與成長的故事。", language: "zh-Hans", enabled: true) == "这部电影讲述了一个关于梦想与成长的故事。")
    #expect(ContentText.display("更新至第12集", language: "zh-TW", enabled: true) == "更新至第12集")
    // Other languages, and nothing, stay as written.
    #expect(ContentText.display("这部电影", language: "en", enabled: true) == "这部电影")
    #expect(ContentText.display("这部电影", language: "ja", enabled: true) == "这部电影")
    #expect(ContentText.display("", language: "zh-Hant", enabled: true) == "")
}

@Test func sourceTextStaysAsWrittenWithTheSettingOff() {
    // Off (the default): a Traditional title under a Simplified interface, and the other way, are left alone.
    #expect(ContentText.display("這部電影講述了一個關於夢想與成長的故事。", language: "zh-Hans", enabled: false) == "這部電影講述了一個關於夢想與成長的故事。")
    #expect(ContentText.display("这部电影讲述了一个关于梦想与成长的故事。", language: "zh-Hant", enabled: false) == "这部电影讲述了一个关于梦想与成长的故事。")
}

/// A language chosen since the app opened names dates and languages in itself, and keeps the device's region (#9171).
@Test func appLocaleTakesTheLanguageAndKeepsTheRegion() {
    let locale = L10n.locale("zh-Hans", like: Locale(identifier: "en_JP"))
    #expect(locale.language.languageCode?.identifier == "zh" && locale.region?.identifier == "JP")
    #expect(locale.localizedString(forIdentifier: "ja") == "日语")
    #expect(L10n.locale("en", like: Locale(identifier: "zh_CN")).localizedString(forIdentifier: "ja") == "Japanese")
}
