import Foundation
import Testing
@testable import TVCore

/// Music source search order (owner 12-16): the listener's order of sources over the recommended routes.
struct MusicSearchOrderTests {
    private func defaults() throws -> UserDefaults { try #require(UserDefaults(suiteName: "search-order-" + UUID().uuidString)) }

    @Test func nothingSavedKeepsTheRecommendedOrder() throws {
        let defaults = try defaults()
        #expect(MusicSearchOrder.saved(defaults).isEmpty)
        let routes = MusicRoutes.test.arranged(MusicSearchOrder.saved(defaults))
        #expect(routes.order == MusicRoutes.test.order)
        #expect(routes.primaries == 4)
    }

    @Test func providersAreListedWhereTheyFirstCome() {
        #expect(MusicSearchOrder.providers(in: .test) == [.migu, .nianxin, .vkeys, .gdstudio, .xinghai, .hyw, .lx])
    }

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

    @Test func saveAndResetToRecommended() throws {
        let defaults = try defaults()
        MusicSearchOrder.save([.hyw, .migu], defaults: defaults)
        #expect(MusicSearchOrder.isCustom(defaults))
        #expect(MusicSearchOrder.saved(defaults) == [.hyw, .migu])
        #expect(MusicRoutes.test.arranged(MusicSearchOrder.saved(defaults)).order.first == .init(.qq, .hyw))
        MusicSearchOrder.reset(defaults)
        #expect(!MusicSearchOrder.isCustom(defaults))
        #expect(MusicRoutes.test.arranged(MusicSearchOrder.saved(defaults)).order == MusicRoutes.test.order)
    }

    @Test func movingRowsGivesSourcesAndTheLXOrder() {
        let items = MusicSearchOrder.items(providers: [.migu, .lx, .vkeys, .spider], lx: ["a", "b", "c"])
        #expect(items == [.provider(.migu), .lx("a"), .lx("b"), .lx("c"), .provider(.vkeys), .provider(.spider)])
        // Within the block: only the LX order changes.
        var moved = MusicSearchOrder.moved(items, from: [3], to: 1)
        #expect(moved.providers == [.migu, .lx, .vkeys, .spider])
        #expect(moved.lx == ["c", "a", "b"])
        // An LX source dragged to the top takes the block with it.
        moved = MusicSearchOrder.moved(items, from: [2], to: 0)
        #expect(moved.providers == [.lx, .migu, .vkeys, .spider])
        #expect(moved.lx == ["b", "a", "c"])
        // A channel dropped among the LX sources lands beside the block.
        moved = MusicSearchOrder.moved(items, from: [4], to: 2)
        #expect(moved.providers == [.migu, .lx, .vkeys, .spider])
        moved = MusicSearchOrder.moved(items, from: [5], to: 0)
        #expect(moved.providers == [.spider, .migu, .lx, .vkeys])
        // Out of range offsets are ignored.
        #expect(MusicSearchOrder.moved(items, from: [9], to: 0).providers == [.migu, .lx, .vkeys, .spider])
    }

    @Test func reorderingTheChannelsKeepsTheOthersInPlace() {
        let all: [MusicProviderID] = [.migu, .lx, .vkeys, .spider, .hyw]
        // The channels page moved HYW to the top: the channels swap among their own places.
        #expect(MusicSearchOrder.reordered(all, subset: [.hyw, .migu, .vkeys]) == [.hyw, .lx, .migu, .spider, .vkeys])
        // A channel the order doesn't hold is ignored.
        #expect(MusicSearchOrder.reordered(all, subset: [.vkeys, .gone, .migu, .hyw]) == [.vkeys, .lx, .migu, .spider, .hyw])
    }

    @Test func noLXSourcesLeavesTheBlockOut() {
        #expect(MusicSearchOrder.items(providers: [.migu, .lx, .spider], lx: []) == [.provider(.migu), .provider(.spider)])
    }

    @Test func lxLibraryFollowsTheArrangedOrder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lx-order-" + UUID().uuidString)
        let defaults = try defaults()
        let library = LXSourceLibrary(folder: folder, defaults: defaults)
        let sources = ["a", "b", "c", "d"].map { LXSource(id: $0, info: LXSourceInfo(name: $0), sources: ["tx": []], origin: nil) }
        library.update { $0 = sources }
        library.arrange(["c", "a", "missing"])
        #expect(library.sources.map(\.id) == ["c", "a", "b", "d"])
        // Kept: a new library over the same defaults reads it.
        #expect(LXSourceLibrary(folder: folder, defaults: defaults).sources.map(\.id) == ["c", "a", "b", "d"])
    }

    @Test func switchedOffSourcesAreSkippedInTheArrangedOrder() {
        let routes = MusicRoutes.test.arranged([.hyw, .gdstudio, .migu, .nianxin, .vkeys, .xinghai, .lx])
        // HYW is off: not among the providers, so not asked; GD Studio leads.
        let resolver = MusicResolver(routes: routes, providers: [EmptyMusicProvider(id: .gdstudio, platforms: [.netease]),
                                                                  EmptyMusicProvider(id: .vkeys, platforms: [.qq])])
        var track = MusicTrack(platform: .qq, songID: "q1", title: "Song", artists: ["Artist"])
        track.ids[.netease] = "n1"
        #expect(resolver.candidates(for: track).map(\.provider) == [.gdstudio, .vkeys])
    }
}

private extension MusicProviderID {
    static let gone = MusicProviderID(rawValue: "gone")
}
