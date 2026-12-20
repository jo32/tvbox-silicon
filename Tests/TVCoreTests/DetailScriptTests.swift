import Foundation
import Testing
@testable import TVCore

/// The detail page's description in the app's language (#8290, #8291).
struct DetailScriptTests {
    @Test func aDescriptionFollowsTheAppsScript() {
        // A Traditional synopsis on a Simplified app, and the other way, as on the detail page.
        #expect(DetailScript.display("這部電影講述了一個關於夢想與成長的故事。", language: "zh-Hans", detailOn: true, contentOn: false)
                == "这部电影讲述了一个关于梦想与成长的故事。")
        #expect(DetailScript.display("这部电影讲述了一个关于梦想与成长的故事。", language: "zh-Hant", detailOn: true, contentOn: false)
                == "這部電影講述了一個關於夢想與成長的故事。")
        // Already in the app's script, punctuation and numbers stay as written.
        #expect(DetailScript.display("更新至第12集", language: "zh-Hans", detailOn: true, contentOn: false) == "更新至第12集")
        #expect(DetailScript.display("這部電影（2026）· 動作", language: "zh-Hans", detailOn: true, contentOn: false) == "这部电影（2026）· 动作")
        // Other app languages, and nothing, stay as written.
        #expect(DetailScript.display("這部電影講述了一個故事。", language: "en", detailOn: true, contentOn: false) == "這部電影講述了一個故事。")
        #expect(DetailScript.display("這部電影講述了一個故事。", language: "ja", detailOn: true, contentOn: false) == "這部電影講述了一個故事。")
        #expect(DetailScript.display("", language: "zh-Hans", detailOn: true, contentOn: false) == "")
    }

    @Test func eitherSettingTurnsTheConversionOn() {
        let traditional = "這部電影講述了一個關於夢想與成長的故事。"
        // The detail setting off, the all-source setting off: as the source wrote it (main's behaviour).
        #expect(DetailScript.display(traditional, language: "zh-Hans", detailOn: false, contentOn: false) == traditional)
        // The detail setting alone (its default) converts the description.
        #expect(DetailScript.display(traditional, language: "zh-Hans", detailOn: true, contentOn: false) == "这部电影讲述了一个关于梦想与成长的故事。")
        // With Show Source Text in the App's Script on, the description converts even with the detail setting off.
        #expect(DetailScript.display(traditional, language: "zh-Hans", detailOn: false, contentOn: true) == "这部电影讲述了一个关于梦想与成长的故事。")
    }

    @Test func theSettingIsOnByDefaultAndCanBeTurnedOff() throws {
        let suite = "detailscript." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(DetailScript.isOn(defaults))
        defaults.set(false, forKey: DetailScript.key)
        #expect(!DetailScript.isOn(defaults))
        defaults.set(true, forKey: DetailScript.key)
        #expect(DetailScript.isOn(defaults))
    }

    @Test func theSettingIsOfferedOnlyInChinese() {
        #expect(DetailScript.offered("zh-Hans"))
        #expect(DetailScript.offered("zh-Hant"))
        #expect(DetailScript.offered("zh-CN"))
        #expect(!DetailScript.offered("en"))
        #expect(!DetailScript.offered("ja"))
        #expect(!DetailScript.offered("ko"))
    }
}
