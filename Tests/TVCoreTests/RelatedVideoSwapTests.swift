import Foundation
import Testing

// #11408: on a Bilibili video's page, each related video watched stacked one more page on the tab's stack, and Back
// took one press per video watched to reach the page the first video was opened from. The suggestions now swap the
// video's page for the next one, so Back is one press from where the chain began. The views can't run in a unit test,
// so this reads their source: a change that drops the swap, or swaps a page that must keep its place on the stack,
// fails here.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

@Test func bilibiliRelatedVideosSwapInsteadOfStacking() throws {
    // Every place the source's suggestions open a video: the rail under iPhone's and Mac's video pages
    // (`BilibiliRelatedRow`), the column beside an iPad's player (`BilibiliRelatedList`), and Apple TV's row.
    let text = try source("App/BilibiliViews.swift")
    let swapped = text.components(separatedBy: "RouteLink(replaces: true) { CatalogDestination(video: video, client: client) }").count - 1
    #expect(swapped == 3)
    // Pages a viewer reaches by choosing — the source's home, an UP主's space — keep their places on the stack.
    #expect(text.contains("RouteLink { CatalogDestination(video: video, client: client) }"))
}

@Test func swapOnlyHappensWhereTheStackOwnsThePage() throws {
    // `RoutePath.swapper` takes the top page's place, and pushes when there is nothing to take the place of.
    let text = try source("App/RootView.swift")
    #expect(text.contains("lazy var swapper = RouteOpener { [weak self] in"))
    #expect(text.contains("if self.path.isEmpty { self.path.append($0) }"))
    #expect(text.contains("else { self.path.removeLast(); self.path.append($0) }"))
    // The environment reaches the pages `navigationDestination(for:)` builds, where the stack's own does not: on
    // the phone, and on the Mac's and Apple TV's destinations.
    #expect(text.contains("@Entry var swapRoute: RouteOpener? = nil"))
    #expect(text.components(separatedBy: ".environment(\\.swapRoute, swapRoute)").count - 1 == 3)
    #expect(text.contains(".environment(\\.swapRoute, stack.swapper)"))
    #expect(text.contains("RouteOpener { if !detailPath.isEmpty { detailPath.removeLast() }; detailPath.append($0) }"))
}

@Test func routeLinkFallsBackToPushingWithoutASwapper() throws {
    let text = try source("App/RootView.swift")
    // A `replaces` link swaps only when a swapper is in reach; every platform's branch keeps the push otherwise.
    #expect(text.contains("private let replaces: Bool"))
    #expect(text.contains("init<Destination: View>(replaces: Bool = false,"))
    #expect(text.components(separatedBy: "if replaces, let swapRoute {").count - 1 == 3)
    #expect(text.components(separatedBy: "NavigationLink(value: route)").count - 1 == 3)
}
