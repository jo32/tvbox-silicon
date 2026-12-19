import Foundation
import Testing

// A pushed page has to be given the stack's opener, as the Mac's and Apple TV's are: the environment set on a
// NavigationStack reaches its root page, not the pages its destinations build. Without it a page opened from code
// found no opener at all, and Music's Manage Music Sources fell back to switching the section instead of pushing
// the page. Switching to Sources a second time changed nothing, so the row did nothing (#7710, after #7612).
// The views can't run in a unit test, so this reads their source.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

/// The source of a declaration, from its own line to the line that closes its body.
private func declaration(_ name: String, in text: String) throws -> String {
    let start = try #require(text.range(of: "private struct \(name)"))
    let rest = text[start.lowerBound...]
    let end = try #require(rest.range(of: "\n}\n"))
    return String(rest[..<end.lowerBound])
}

@Test func thePhoneGivesPushedPagesTheStackOpener() throws {
    let text = try source("App/RootView.swift")
    // The phone's branch of routeDestinations() goes through a modifier of its own, the way the Mac's and Apple
    // TV's do: the modifier is what hands the opener to the pages it builds.
    #expect(text.contains("modifier(PhoneRouteDestinations())"))
    let phone = try declaration("PhoneRouteDestinations", in: text)
    #expect(phone.contains("navigationDestination(for: Route.self)"))
    #expect(phone.contains(#".environment(\.openRoute, openRoute)"#))
    // The Mac and Apple TV already did this; it must not be lost.
    let mac = try declaration("MacRouteDestinations", in: text)
    #expect(mac.contains(#".environment(\.openRoute, openRoute)"#))
}

@Test func theMusicSourcePickerOpensSourcesWithTheOpener() throws {
    let text = try source("App/MusicHomeSourceViews.swift")
    // The row must not set the section itself: that left the section pointing at Sources after Back popped it,
    // so the next tap assigned the same value, nothing observed a change, and the row did nothing (#7612).
    #expect(text.contains("openSection(.sites)"))
    #expect(!text.contains("store.section = .sites"))
}
