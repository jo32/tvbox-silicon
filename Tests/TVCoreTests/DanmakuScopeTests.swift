import Foundation
import Testing
@testable import TVCore

/// Danmaku for short dramas only, or for everything but them (#11208).
@Test func danmakuScopeAllowsByKindAndReadsShortDramasFromNamesAndCategory() {
    #expect(DanmakuScope.all.allows(isShortDrama: true) && DanmakuScope.all.allows(isShortDrama: false))
    #expect(DanmakuScope.shortOnly.allows(isShortDrama: true) && !DanmakuScope.shortOnly.allows(isShortDrama: false))
    #expect(!DanmakuScope.nonShortOnly.allows(isShortDrama: true) && DanmakuScope.nonShortOnly.allows(isShortDrama: false))
    #expect(DanmakuScope.all.next == .shortOnly && DanmakuScope.nonShortOnly.next == .all)

    // The source's category for the title, as FavoriteType reads it.
    #expect(DanmakuScope.isShortDrama(sourceName: "魔都资源", episodeFlag: "1080P", category: "短剧,爱情"))
    #expect(!DanmakuScope.isShortDrama(sourceName: "魔都资源", episodeFlag: "1080P", category: "电视剧,剧情"))
    #expect(!DanmakuScope.isShortDrama(sourceName: "魔都资源", episodeFlag: "1080P", category: "电影"))
    // A source or line named for short dramas, as automatic matching already trusts.
    #expect(DanmakuScope.isShortDrama(sourceName: "映匣_红果短剧纯本地", episodeFlag: "红果", category: nil))
    #expect(DanmakuScope.isShortDrama(sourceName: "yingxia", episodeFlag: "短劇線路", category: nil))
    // Neither says: not a short drama, so short-only leaves it clear and except-short keeps it.
    #expect(!DanmakuScope.isShortDrama(sourceName: "yingxia", episodeFlag: "1080P", category: nil))

    let defaults = UserDefaults(suiteName: "danmaku-scope-tests")!
    defaults.removeObject(forKey: DanmakuScope.key)
    #expect(DanmakuScope.current(defaults) == .all)
    defaults.set("shortOnly", forKey: DanmakuScope.key)
    #expect(DanmakuScope.current(defaults) == .shortOnly)
    defaults.set("nonsense", forKey: DanmakuScope.key)
    #expect(DanmakuScope.current(defaults) == .all)
    defaults.removeObject(forKey: DanmakuScope.key)
}
