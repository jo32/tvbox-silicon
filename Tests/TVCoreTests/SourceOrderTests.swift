import Foundation
import Testing
@testable import TVCore

@Test @MainActor func sourceOrderPersistsAndKeepsSourcesItDoesNotList() throws {
    let suite = "order." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let origin = URL(string: "https://example.com/sub")!
    let config = try Subscription.parse(Data(#"{"sites":[{"key":"a","name":"A","type":1,"api":"https://example.com/a"},{"key":"b","name":"B","type":1,"api":"https://example.com/b"},{"key":"c","name":"C","type":1,"api":"https://example.com/c"},{"key":"d","name":"D","type":1,"api":"https://example.com/d"}]}"#.utf8), origin: origin)
    let sites = config.sites
    let order = SourceOrder(defaults: defaults)
    #expect(order.isEmpty && !order.enabled)
    #expect(order.arrange(sites, origin: origin).map(\.key) == ["a", "b", "c", "d"])
    order.save([sites[2], sites[0], sites[1]], origin: origin)
    order.enabled = true
    // "d" is new: it follows, in the order given.
    #expect(order.arrange(sites, origin: origin).map(\.key) == ["c", "a", "b", "d"])
    let reloaded = SourceOrder(defaults: defaults)
    #expect(reloaded.enabled)
    #expect(reloaded.arrange(sites, origin: origin).map(\.key) == ["c", "a", "b", "d"])
    // Saving only some sources (another subscription turned off) keeps the rest after them.
    reloaded.save([sites[1], sites[0]], origin: origin)
    #expect(reloaded.arrange(sites, origin: origin).map(\.key) == ["b", "a", "c", "d"])
    // Keys are subscription-qualified: another subscription's "a" is not this one's.
    #expect(reloaded.arrange(sites, origin: URL(string: "https://other.example/sub")!).map(\.key) == ["a", "b", "c", "d"])
}

@Test @MainActor func sourceOrderArrangesEachGroup() throws {
    let suite = "order." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let origin = URL(string: "https://example.com/sub")!
    let config = try Subscription.parse(Data(#"{"sites":[{"key":"a","name":"A","type":1,"api":"https://example.com/a"},{"key":"b","name":"B","type":1,"api":"https://example.com/b"},{"key":"c","name":"C","type":1,"api":"https://example.com/c"},{"key":"d","name":"D","type":1,"api":"https://example.com/d"}]}"#.utf8), origin: origin)
    let sites = config.sites
    let groups = [
        SourceGroup(kind: .pinned, title: "Pinned Group", sites: [sites[0], sites[1]]),
        SourceGroup(kind: .subscription("https://example.com/sub"), title: "Sub", sites: [sites[2], sites[3]]),
    ]
    let order = SourceOrder(defaults: defaults)
    // Moving "d" to the top of the whole order moves it to the top of its own group; groups keep their places.
    // The Pinned group is the exception: it stays in pin order, so its menu's moves show (#6029).
    order.save([sites[3], sites[1], sites[0], sites[2]], origin: origin)
    let arranged = order.arrange(groups, origin: origin)
    #expect(arranged.map(\.id) == ["pinned", "https://example.com/sub"])
    #expect(arranged.map { $0.sites.map(\.key) } == [["a", "b"], ["d", "c"]])
}

/// Thousands of sources (#4088): the saved ones first in the saved order, the rest after them in the order given,
/// for the viewer's order and for pins alike.
@Test @MainActor func sourceOrderAndPinsArrangeThousandsOfSources() throws {
    let suite = "order." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let origin = URL(string: "https://example.com/sub")!
    let entries = (0..<4000).map { #"{"key":"s\#($0)","name":"S\#($0)","type":1,"api":"https://example.com/\#($0)"}"# }
    let config = try Subscription.parse(Data((#"{"sites":["# + entries.joined(separator: ",") + "]}").utf8), origin: origin)
    let sites = config.sites
    #expect(sites.count == 4000)
    let order = SourceOrder(defaults: defaults)
    #expect(order.arrange(sites, origin: origin).map(\.key) == sites.map(\.key))
    order.save([sites[3999], sites[10], sites[2000]], origin: origin)
    let saved: Set = ["s3999", "s10", "s2000"]
    let arranged = order.arrange(sites, origin: origin).map(\.key)
    #expect(Array(arranged.prefix(3)) == ["s3999", "s10", "s2000"])
    #expect(Array(arranged.dropFirst(3)) == sites.map(\.key).filter { !saved.contains($0) })
    let pins = PinnedSources(defaults: defaults)
    #expect(pins.arrange(sites, origin: origin).map(\.key) == sites.map(\.key))
    pins.toggle(sites[1500], origin: origin)
    pins.toggle(sites[7], origin: origin)
    let pinned = pins.arrange(sites, origin: origin).map(\.key)
    #expect(Array(pinned.prefix(2)) == ["s1500", "s7"])
    #expect(Array(pinned.dropFirst(2)) == sites.map(\.key).filter { $0 != "s1500" && $0 != "s7" })
}
