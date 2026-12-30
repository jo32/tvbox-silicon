import Foundation
import Testing
@testable import TVCore

@Suite("PreferredCloudLine priority order")
struct PreferredCloudOrderTests {
    @Test("parse and encode deduplicate and drop automatic")
    func parseAndEncode() {
        #expect(PreferredCloudLine.parseOrder("baidu,uc,baidu,automatic,unknown") == [.baidu, .uc])
        #expect(PreferredCloudLine.encodeOrder([.baidu, .automatic, .uc, .baidu]) == "baidu,uc")
    }

    @Test("effectiveOrder falls back to legacy single preferred drive")
    func effectiveOrder() {
        #expect(PreferredCloudLine.effectiveOrder(primary: .baidu, rawOrder: "") == [.baidu])
        #expect(PreferredCloudLine.effectiveOrder(primary: .automatic, rawOrder: "") == [])
        #expect(PreferredCloudLine.effectiveOrder(primary: .quark, rawOrder: "baidu,uc") == [.baidu, .uc])
    }

    @Test("match picks first available drive in priority order")
    func matchOrder() {
        let flags = ["夸克原画", "UC网盘", "百度网盘", "阿里原画"]
        let hit = PreferredCloudLine.match(flags, hideFast: false, order: [.baidu, .uc])
        #expect(hit?.flag == "百度网盘")
        #expect(hit?.provider == .baidu)

        let fallback = PreferredCloudLine.match(["夸克原画", "UC网盘"], hideFast: false, order: [.baidu, .uc])
        #expect(fallback?.flag == "UC网盘")
        #expect(fallback?.provider == .uc)
    }

    @Test("ordered puts prioritized drives first and preserves relative order")
    func orderedFlags() {
        let flags = ["普通线路1", "夸克1", "UC1", "百度1", "普通线路2", "百度2"]
        #expect(PreferredCloudLine.ordered(flags, by: [.baidu, .uc]) == ["百度1", "百度2", "UC1", "普通线路1", "夸克1", "普通线路2"])
        #expect(PreferredCloudLine.ordered(flags, by: []) == flags)
    }
}
