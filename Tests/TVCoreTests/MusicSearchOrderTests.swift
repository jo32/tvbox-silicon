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

    /// #8367: the order syncs like the pinned sources — local changes post, cloud adoption does not echo.
    @Test func adoptFromCloudDoesNotPostChange() throws {
        let defaults = try defaults()
        var posts = 0
        let observer = NotificationCenter.default.addObserver(forName: MusicSearchOrder.changed, object: defaults, queue: nil) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        MusicSearchOrder.save([.hyw, .migu], defaults: defaults)
        #expect(posts == 1)
        MusicSearchOrder.adopt([.migu, .hyw], defaults: defaults)
        #expect(MusicSearchOrder.saved(defaults) == [.migu, .hyw])
        #expect(posts == 1)
        MusicSearchOrder.adopt([], defaults: defaults)
        #expect(!MusicSearchOrder.isCustom(defaults))
        #expect(posts == 1)
        MusicSearchOrder.reset(defaults)
        #expect(posts == 2)
    }

    @Test func movingRowsMovesThatSource() {
        let order: [MusicProviderID] = [.migu, .lxA, .lxB, .vkeys, .spiderS]
        #expect(MusicSearchOrder.moved(order, from: [4], to: 0) == [.spiderS, .migu, .lxA, .lxB, .vkeys])
        #expect(MusicSearchOrder.moved(order, from: [2], to: 4) == [.migu, .lxA, .vkeys, .lxB, .spiderS])
        // Out of range offsets are ignored.
        #expect(MusicSearchOrder.moved(order, from: [9], to: 0) == order)
        #expect(MusicSearchOrder.lxOrder(order) == ["a", "b"])
    }

    @Test func reorderingTheChannelsKeepsTheOthersInPlace() {
        let all: [MusicProviderID] = [.migu, .lx, .vkeys, .spider, .hyw]
        // The channels page moved HYW to the top: the channels swap among their own places.
        #expect(MusicSearchOrder.reordered(all, subset: [.hyw, .migu, .vkeys]) == [.hyw, .lx, .migu, .spider, .vkeys])
        // A channel the order doesn't hold is ignored.
        #expect(MusicSearchOrder.reordered(all, subset: [.vkeys, .gone, .migu, .hyw]) == [.vkeys, .lx, .migu, .spider, .hyw])
    }

    /// Owner 12-16: one order of every source, each LX Music source and each source marked music on its own.
    private var everySource: MusicRoutes {
        let lx = [LXSource(id: "a", info: LXSourceInfo(name: "A"), sources: ["tx": [], "wy": []], origin: nil),
                  LXSource(id: "b", info: LXSourceInfo(name: "B"), sources: ["tx": []], origin: nil)]
        let channels = MusicRoutes(order: [.init(.migu, .migu), .init(.qq, .vkeys), .init(.netease, .gdstudio)], primaries: 1)
        return MusicRoutes.recommended(channels: channels, lx: lx, spiders: ["s"])
    }

    @Test func recommendedOrderIsChannelsThenEachLXSourceThenEachSpiderSource() {
        #expect(MusicSearchOrder.providers(in: everySource) == [.migu, .vkeys, .gdstudio, .lxA, .lxB, .spiderS])
        #expect(everySource.order.filter { $0.provider == .lxA }.map(\.platform) == [.qq, .netease])
        #expect(everySource.order.last == .init(.spider, .spiderS))
    }

    @Test func aSpiderSourceAboveAChannelAndAnLXSourceBetweenChannels() {
        let routes = everySource.arranged([.spiderS, .vkeys, .lxB, .migu, .lxA, .gdstudio])
        let resolver = MusicResolver(routes: routes, providers: [.migu, .vkeys, .gdstudio, .lxA, .lxB].map { EmptyMusicProvider(id: $0, platforms: [.qq, .netease, .migu]) }
                                     + [EmptyMusicProvider(id: .spiderS, platforms: [.spider])])
        var track = MusicTrack(platform: .qq, songID: "q1", title: "Song", artists: ["Artist"])
        track.ids[.netease] = "n1"; track.ids[.migu] = "m1"; track.ids[.spider] = "s1"
        #expect(resolver.candidates(for: track).map(\.provider) == [.spiderS, .vkeys, .lxB, .migu, .lxA, .lxA, .gdstudio])
        // The first source leads side by side, as the recommended first choice did.
        #expect(routes.primaries == 1)
    }

    @Test func aSwitchedOffSourceMarkedMusicPlaysOnlyItsOwnSongs() {
        var resolver = MusicResolver(routes: everySource, providers: [EmptyMusicProvider(id: .vkeys, platforms: [.qq]),
                                                                    EmptyMusicProvider(id: .spiderS, platforms: [.spider])])
        resolver.ownSongsOnly = [.spiderS]
        var found = MusicTrack(platform: .qq, songID: "q1", title: "Song", artists: ["Artist"])
        found.ids[.spider] = "s1"
        #expect(resolver.candidates(for: found).map(\.provider) == [.vkeys])
        let own = MusicTrack(platform: .spider, songID: "s1", title: "Song", artists: ["Artist"])
        #expect(resolver.candidates(for: own).map(\.provider) == [.spiderS])
    }

    @Test func newSourcesGoAfterTheOthersOfTheirKind() {
        // Saved before LX source B and spider source S were added.
        let merged = MusicSearchOrder.merged([.lxA, .vkeys, .migu, .gdstudio], recommended: MusicSearchOrder.providers(in: everySource))
        #expect(merged == [.lxA, .lxB, .spiderS, .vkeys, .migu, .gdstudio])
    }

    @Test func anOrderSavedWithTheLXBlockOpensInPlace() {
        let merged = MusicSearchOrder.merged([.spider, .vkeys, .lx, .migu, .gdstudio], recommended: MusicSearchOrder.providers(in: everySource))
        #expect(merged == [.spiderS, .vkeys, .lxA, .lxB, .migu, .gdstudio])
    }

    @Test func resetGivesTheRecommendedOrderBack() throws {
        let defaults = try defaults()
        MusicSearchOrder.save([.spiderS, .lxB, .migu, .vkeys, .gdstudio, .lxA], defaults: defaults)
        #expect(everySource.arranged(MusicSearchOrder.saved(defaults)).order.first == .init(.spider, .spiderS))
        MusicSearchOrder.reset(defaults)
        #expect(everySource.arranged(MusicSearchOrder.saved(defaults)).order == everySource.order)
    }

    @Test func theLXLibrarysMoveToTopTradesPlacesInTheSavedOrder() throws {
        let defaults = try defaults()
        MusicSearchOrder.followLX(["b", "a"], defaults: defaults)
        #expect(MusicSearchOrder.saved(defaults).isEmpty)
        MusicSearchOrder.save([.lxA, .vkeys, .lxB], defaults: defaults)
        MusicSearchOrder.followLX(["b", "a"], defaults: defaults)
        #expect(MusicSearchOrder.saved(defaults) == [.lxB, .vkeys, .lxA])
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
    static let lxA = MusicProviderID.lxSource("a")
    static let lxB = MusicProviderID.lxSource("b")
    static let spiderS = MusicProviderID.spiderSource("s")
}
