import Foundation
import Testing
@testable import TVCore

private func finds(_ query: String, _ name: String) -> Bool { SourceNameMatch.matches(.init(query), name) }

@Test func sourceNamesMatchByTheirOwnText() {
    #expect(finds("玩偶", "玩偶|4K"))
    #expect(finds("偶", "玩偶"))
    #expect(finds("4k", "玩偶|4K"))
    #expect(finds("EMBY", "Emby 服务器"))
    #expect(finds("４Ｋ", "玩偶|4K"))          // full-width typing
    #expect(finds("百度资源", "🥬百度资源"))     // the emoji is decoration
    #expect(finds("量子", "ok线路1·🥑┃量子┃资源"))
    #expect(finds("线路1量子", "ok线路1·🥑┃量子┃资源")) // decorations between are ignored
    #expect(!finds("木偶", "玩偶"))
    #expect(finds("", "anything"))
    #expect(finds("  ", "anything"))
}

@Test func traditionalAndSimplifiedFindEachOther() {
    #expect(finds("影視", "影视大全"))
    #expect(finds("影视", "影視大全"))
    #expect(finds("yingshi", "影視大全"))
}

@Test func sourceNamesMatchByPinyinAndInitials() {
    #expect(finds("wo", "玩偶"))
    #expect(finds("mo", "木偶"))
    #expect(!finds("mo", "玩偶"))
    #expect(finds("wanou", "玩偶|4K"))
    #expect(finds("wano", "玩偶"))        // a whole syllable, then an initial
    #expect(finds("wou", "玩偶"))         // an initial, then a whole syllable
    #expect(finds("wanO", "玩偶"))
    #expect(finds("WO", "玩偶"))
    #expect(finds("wo4k", "玩偶|4K"))
    #expect(finds("bdzy", "🥬百度资源"))
    #expect(finds("zy", "🥬百度资源"))      // from any character, not only the first
    #expect(finds("baiduzy", "🥬百度资源"))
    #expect(finds("bdziyuan", "🥬百度资源"))
    #expect(finds("lz", "ok线路1·🥑┃量子┃资源"))
    #expect(finds("embyys", "Emby影视"))
    // Not from the middle of a syllable, and the characters must follow one another.
    #expect(!finds("anou", "玩偶"))
    #expect(!finds("bz", "百度资源"))
    #expect(!finds("wox", "玩偶"))
}

@Test func charactersReadSeveralWaysMatchByEither() {
    #expect(finds("chang", "长影视"))
    #expect(finds("zhang", "长影视"))
    #expect(finds("cys", "长影视"))
    #expect(finds("chongqing", "重庆台"))
    #expect(finds("zhongqing", "重庆台"))
    #expect(finds("yinyue", "音乐源"))
    #expect(finds("yinle", "音乐源"))
    #expect(finds("hang", "银行"))
    #expect(finds("xing", "银行"))
    #expect(finds("lv", "绿茶"))           // ü typed as v
    #expect(finds("lu", "绿茶"))
}

@Test func sourceKeysMatchByTheirWords() {
    let query = SourceNameMatch.Query("wogg")
    #expect(SourceNameMatch.matches(query, key: "nodejs_wogg"))
    #expect(SourceNameMatch.matches(query, key: "csp_Wogg"))
    #expect(!SourceNameMatch.matches(.init("js"), key: "nodejs_wogg")) // not the runtime prefix
    #expect(!SourceNameMatch.matches(.init("csp"), key: "csp_Wogg"))
    #expect(!SourceNameMatch.matches(.init("w"), key: "nodejs_wogg"))   // one letter is too little for a key
    let site = Site(key: "nodejs_wogg", name: "玩偶|4K", type: 3, api: "./wogg.js", raw: [:])
    #expect(site.matches(.init("wogg")))
    #expect(site.matches(.init("wo")))
    #expect(!site.matches(.init("mo")))
}

/// Filtering a big library on every keystroke: 2,000 names (a subscription list of #7048's size), each made of a few
/// common characters, a tag and an emoji. Reported, and held to a frame's worth for a warm keystroke.
@Test func filteringTwoThousandNamesStaysFast() {
    let pool = Array("玩偶木百度资源量子红牛魔都快映花卷影视电影剧场动漫综艺音乐重庆长城银河星辰大海风云天下网盘夸克阿里迅雷")
    var generator = SystemRandomNumberGenerator()
    let names = (0..<2_000).map { index -> String in
        let chars = (0..<Int.random(in: 2...6, using: &generator)).map { _ in String(pool.randomElement(using: &generator)!) }.joined()
        return "🥬" + chars + "|" + ["4K", "蓝光", "HD", "秒播"][index % 4] + "┃\(index)"
    }
    let cold = ContinuousClock().measure { SourceNameMatch.warm(names) }
    var found = 0
    var warm: [Duration] = []
    for typed in ["w", "wo", "wan", "wanou", "bdzy", "影视", "4k", "zzzz"] {
        let query = SourceNameMatch.Query(typed)
        warm.append(ContinuousClock().measure { found += names.filter { SourceNameMatch.matches(query, $0) }.count })
    }
    let slowest = warm.max()!
    print("SourceNameMatch: 2000 names, first pass \(cold), slowest warm keystroke \(slowest), \(found) matches")
    #expect(found > 0)
    #expect(slowest < .milliseconds(16))
}

/// #6468: a subscription's note is its viewer's tag for it, so typing the tag (or the subscription's name) in Find a
/// Source keeps that subscription's sources, instead of only sources whose names hold the word.
@Test func aSubscriptionIsFoundByItsNameOrNote() {
    func site(_ key: String, _ name: String) -> Site { Site(key: key, name: name, type: 3, api: "./x.js", raw: [:]) }
    let tagged = SourceGroup(kind: .subscription("https://a.example/list.json"), title: "饭太硬",
                             sites: [site("a", "玩偶"), site("b", "木偶")])
    let other = SourceGroup(kind: .subscription("https://b.example/list.json"), title: "肥猫",
                            sites: [site("c", "量子")])
    let notes = ["https://a.example/list.json": "主力备份"]
    #expect([tagged, other].matching("主力", groupText: notes).map(\.id) == [tagged.id])
    #expect([tagged, other].matching("主力", groupText: notes).first?.sites.count == 2)
    #expect([tagged, other].matching("饭太", groupText: notes).map(\.id) == [tagged.id])
    // Without the note, and for a source's own name, filtering is as before.
    #expect([tagged, other].matching("主力").isEmpty)
    #expect([tagged, other].matching("量子", groupText: notes).first?.sites.map(\.key) == ["c"])
    // Sources that match by themselves come before the whole group; a built-in group's title finds nothing.
    #expect([tagged].matching("玩偶", groupText: ["https://a.example/list.json": "玩偶"]).first?.sites.map(\.key) == ["a"])
    let drives = SourceGroup(kind: .cloudFiles, title: "Drives & Servers", sites: [site("d", "量子")])
    #expect([drives].matching("drives").isEmpty)
}
