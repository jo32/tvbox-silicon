import Foundation
import Testing
@testable import TVCore

private let radioOrigin = URL(string: "https://lists.example/radio/zh.m3u")!

/// Favorites (#10893) lead the page in their own order (#10891), stay in their own section too, and
/// outlive the playlist they came from; playlists and own stations keep an arranged order.
@MainActor @Test func radioFavoritesAndArrangedOrderAreKept() throws {
    let suite = "radio." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let file = FileManager.default.temporaryDirectory.appending(path: suite + ".json")
    defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: file) }
    let library = RadioStations(defaults: defaults, file: file)
    let a = RadioStation(name: "A", stream: URL(string: "https://radio.example/a.mp3")!)
    let b = RadioStation(name: "B", stream: URL(string: "https://radio.example/b.mp3")!)
    library.add(a); library.add(b)
    let listed = RadioStation(name: "Listed", stream: URL(string: "https://radio.example/l.mp3")!)
    library.keep([listed], from: radioOrigin, name: "List")
    let other = URL(string: "https://lists.example/other.m3u")!
    library.keep([RadioStation(name: "Other", stream: URL(string: "https://radio.example/o.mp3")!)], from: other)

    library.toggleFavorite(listed)
    library.toggleFavorite(a)
    #expect(library.isFavorite(a) && library.isFavorite(listed) && !library.isFavorite(b))
    // Favorites first, in pick order; the station still shows under its own heading as well.
    #expect(library.sections().first?.title == L10n.text("Favorites"))
    #expect(library.sections().first?.stations.map(\.name) == ["Listed", "A"])
    #expect(library.sections().dropFirst().flatMap(\.stations).map(\.name).contains("Listed"))
    #expect(library.sections(matching: "listed").first?.stations.map(\.name) == ["Listed"])

    // Arranging keeps what the order forgot, at the end, and drops what it doesn't know.
    library.arrangeFavorites(as: [a.stream.absoluteString, "https://gone.example/x.mp3"])
    #expect(library.favorites.map(\.name) == ["A", "Listed"])
    library.arrangeOwn(as: [b.stream.absoluteString, a.stream.absoluteString])
    #expect(library.own.map(\.name) == ["B", "A"])
    library.arrangePlaylists(as: [other.absoluteString, radioOrigin.absoluteString])
    #expect(library.playlists.map(\.title) == ["lists.example", "List"])
    #expect(library.sections().map(\.title) == [L10n.text("Favorites"), L10n.text("My Stations"), "lists.example", "List"])

    // Letting the playlist go keeps its favorite playable; unfavoriting is what removes it.
    library.remove(try #require(library.playlists.first { $0.address == radioOrigin }))
    #expect(library.favorites.map(\.name) == ["A", "Listed"])
    let again = RadioStations(defaults: defaults, file: file)
    #expect(again.favorites == library.favorites)
    #expect(again.own.map(\.name) == ["B", "A"])
    again.toggleFavorite(a)
    #expect(again.favorites.map(\.name) == ["Listed"])
    #expect(RadioStations(defaults: defaults, file: file).favorites.map(\.name) == ["Listed"])
}
