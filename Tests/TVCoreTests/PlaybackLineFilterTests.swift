import Foundation
import Testing
@testable import TVCore

// #4447: hide the fast lines in the line picker and keep the original-quality lines.

@Test func playbackLineFilterClassifiesRealLineNames() {
    let fast = ["夸克极速#01", "UC极速", "百度极速#1", "極速", "急速线路", "流畅", "流暢 1080P", "省流", "高速"]
    let original = ["夸克原画#01", "UC原画", "UC原画(无限)", "百度原画#01", "百度原画(无限)#01", "4K蓝光", "原画", "原畫",
                    "蓝光", "超清", "高清", "原盘", "杜比视界", "HDR", "４Ｋ蓝光"]
    for name in fast { #expect(PlaybackLineFilter.isFast(name), "\(name) should be fast") }
    for name in original { #expect(!PlaybackLineFilter.isFast(name), "\(name) should stay shown") }
    #expect(PlaybackLineFilter.isOriginal("夸克原画#01"))
    #expect(PlaybackLineFilter.isOriginal("4K蓝光"))
    #expect(!PlaybackLineFilter.isOriginal("夸克极速#01"))
    #expect(!PlaybackLineFilter.isOriginal(""))
    // Unknown names are neither fast nor original, and stay shown.
    #expect(!PlaybackLineFilter.isFast("默认线路"))
    #expect(!PlaybackLineFilter.isOriginal("默认线路"))
    // A name carrying an original word is never hidden, even next to a fast word.
    #expect(!PlaybackLineFilter.isFast("原画极速"))
}

@Test func playbackLineFilterHidesFastLinesInOrder() {
    let flags = ["夸克原画#01", "夸克极速#01", "夸克原画#02", "夸克极速#02", "UC原画", "UC极速", "UC原画(无限)",
                 "百度原画#01", "百度极速#01"]
    #expect(PlaybackLineFilter.visible(flags, hideFast: false) == flags)
    #expect(PlaybackLineFilter.visible(flags, hideFast: true)
            == ["夸克原画#01", "夸克原画#02", "UC原画", "UC原画(无限)", "百度原画#01"])
    // Duplicates are dropped and order is kept.
    #expect(PlaybackLineFilter.visible(["a", "b", "a", "b"], hideFast: false) == ["a", "b"])
    #expect(PlaybackLineFilter.visible(["夸克极速", "夸克原画", "夸克极速"], hideFast: true) == ["夸克原画"])
}

@Test func playbackLineFilterFallsBackWhenEveryLineIsFast() {
    let fastOnly = ["极速1", "极速2"]
    #expect(PlaybackLineFilter.visible(fastOnly, hideFast: true) == fastOnly)
    #expect(PlaybackLineFilter.visible([], hideFast: true) == [])
    #expect(PlaybackLineFilter.visible([], hideFast: false) == [])
    // Unknown lines are not fast, so they remain alongside originals.
    #expect(PlaybackLineFilter.visible(["夸克原画", "默认线路", "夸克极速"], hideFast: true) == ["夸克原画", "默认线路"])
}

@Test func playbackLineFilterPrefersAVisibleLine() {
    let flags = ["夸克极速#01", "夸克原画#01", "夸克原画#02"]
    #expect(PlaybackLineFilter.preferredFlag(flags, current: "夸克极速#01", hideFast: true) == "夸克原画#01")
    #expect(PlaybackLineFilter.preferredFlag(flags, current: "夸克原画#02", hideFast: true) == "夸克原画#02")
    #expect(PlaybackLineFilter.preferredFlag(flags, current: "夸克极速#01", hideFast: false) == "夸克极速#01")
    #expect(PlaybackLineFilter.preferredFlag(flags, current: nil, hideFast: true) == "夸克原画#01")
    #expect(PlaybackLineFilter.preferredFlag(flags, current: "不存在", hideFast: true) == "夸克原画#01")
    #expect(PlaybackLineFilter.preferredFlag([], current: nil, hideFast: true) == nil)
    #expect(PlaybackLineFilter.preferredFlag(["极速1", "极速2"], current: "极速2", hideFast: true) == "极速2")
}

@Test func playbackLineFilterSettingDefaultsOffAndRoundTrips() throws {
    let suite = "batch6.lineFilter." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(!PlaybackLineFilter.isHideFast(defaults))
    PlaybackLineFilter.setHideFast(true, defaults: defaults)
    #expect(PlaybackLineFilter.isHideFast(defaults))
    #expect(defaults.object(forKey: PlaybackLineFilter.hideFastKey) as? Bool == true)
    PlaybackLineFilter.setHideFast(false, defaults: defaults)
    #expect(!PlaybackLineFilter.isHideFast(defaults))
    // UserDefaults recognizes “yes” as true. An unrecognized value reads as off.
    defaults.set("invalid", forKey: PlaybackLineFilter.hideFastKey)
    #expect(!PlaybackLineFilter.isHideFast(defaults))
    #expect(PlaybackLineFilter.hideFastKey == "player.hideFastLines")
}
