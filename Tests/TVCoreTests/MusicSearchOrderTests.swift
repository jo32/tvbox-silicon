import Foundation
import Testing
@testable import TVCore

/// Music source search order (owner 12-16): the listener's order of sources over the recommended routes.
struct MusicSearchOrderTests {

    @Test func userOrderSortsRoutesBySourceKeepingEachSourcesCatalogOrder() {
        let routes = MusicRoutes.test.arranged([.lx, .xinghai, .migu, .nianxin, .vkeys, .gdstudio, .hyw])
        #expect(routes.order.map(\.provider) == [.lx, .lx, .lx, .lx, .xinghai, .xinghai, .migu, .nianxin, .nianxin, .vkeys, .gdstudio, .hyw])
        #expect(routes.order.filter { $0.provider == .lx }.map(\.platform) == [.qq, .netease, .kuwo, .migu])
        #expect(routes.order.filter { $0.provider == .nianxin }.map(\.platform) == [.kuwo, .netease])
        // As many sources lead side by side as the recommended first choices had (4 sources): LX, Xinghai, Migu, Nianxin.
        #expect(routes.primaries == 9)
        #expect(routes.isPrimary(MusicCandidate(platform: .qq, songID: "1", provider: .lx)))
        #expect(!routes.isPrimary(MusicCandidate(platform: .qq, songID: "1", provider: .vkeys)))
    }

    @Test func sourcesTheListenerNeverPlacedKeepTheirRecommendedPlace() {
        // A subscription update added Xinghai and HYW; the saved order also names a channel that is gone.
        let merged = MusicSearchOrder.merged([.vkeys, .gone, .migu, .lx, .nianxin, .gdstudio],
                                             recommended: [.migu, .nianxin, .vkeys, .gdstudio, .xinghai, .hyw, .lx])
        #expect(merged == [.vkeys, .migu, .lx, .nianxin, .gdstudio, .xinghai, .hyw])
        // Before every source the listener placed when it comes first in the recommended order.
        #expect(MusicSearchOrder.merged([.vkeys], recommended: [.migu, .vkeys]) == [.migu, .vkeys])
    }

}

private extension MusicProviderID {
    static let gone = MusicProviderID(rawValue: "gone")
    static let lxA = MusicProviderID.lxSource("a")
    static let lxB = MusicProviderID.lxSource("b")
    static let spiderS = MusicProviderID.spiderSource("s")
}
