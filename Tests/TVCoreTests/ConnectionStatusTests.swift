import Foundation
import Testing
@testable import TVCore

// The network's kind in the player's status (#6793).

@Test func aPathsInterfacesNameItsKind() {
    #expect(ConnectionKind.kind(satisfied: true, wifi: true, cellular: false, wired: false) == .wifi)
    #expect(ConnectionKind.kind(satisfied: true, wifi: false, cellular: true, wired: false) == .cellular)
    #expect(ConnectionKind.kind(satisfied: true, wifi: false, cellular: false, wired: true) == .wired)
    // Satisfied over none of the three: other, which shows nothing.
    #expect(ConnectionKind.kind(satisfied: true, wifi: false, cellular: false, wired: false) == .other)
}

@Test func aPathThatCantCarryTrafficIsOfflineWhateverItsInterfaces() {
    #expect(ConnectionKind.kind(satisfied: false, wifi: false, cellular: false, wired: false) == .offline)
    #expect(ConnectionKind.kind(satisfied: false, wifi: true, cellular: false, wired: false) == .offline)
    #expect(ConnectionKind.kind(satisfied: false, wifi: false, cellular: true, wired: true) == .offline)
}

@Test func aCableWinsOverWifiAndWifiOverCellular() {
    #expect(ConnectionKind.kind(satisfied: true, wifi: true, cellular: true, wired: false) == .wifi)
    #expect(ConnectionKind.kind(satisfied: true, wifi: true, cellular: false, wired: true) == .wired)
    #expect(ConnectionKind.kind(satisfied: true, wifi: true, cellular: true, wired: true) == .wired)
    #expect(ConnectionKind.kind(satisfied: true, wifi: false, cellular: true, wired: true) == .wired)
}

@Test func eachShownKindHasItsOwnSymbolAndAName() {
    let shown = ConnectionKind.allCases.filter { $0 != .other }
    #expect(shown.allSatisfy { $0.symbol?.isEmpty == false })
    #expect(Set(shown.compactMap(\.symbol)).count == shown.count)
    #expect(ConnectionKind.other.symbol == nil)
    #expect(ConnectionKind.wifi.symbol == "wifi")
    #expect(ConnectionKind.offline.symbol == "wifi.slash")
    #expect(ConnectionKind.allCases.allSatisfy { !$0.title.isEmpty })
    #expect(Set(ConnectionKind.allCases.map(\.title)).count == ConnectionKind.allCases.count)
}

@Test func theStatusShowsAKindOnlyWithTheSwitchOnAndAPathRead() {
    // Off unless chosen: nothing, whatever the network.
    for kind in ConnectionKind.allCases { #expect(ConnectionStatus.shown(kind, enabled: false) == nil) }
    // On, before the monitor's first path: nothing yet, rather than a guess.
    #expect(ConnectionStatus.shown(nil, enabled: true) == nil)
    #expect(ConnectionStatus.shown(.other, enabled: true) == nil)
    #expect(ConnectionStatus.shown(.wifi, enabled: true) == .wifi)
    #expect(ConnectionStatus.shown(.cellular, enabled: true) == .cellular)
    #expect(ConnectionStatus.shown(.wired, enabled: true) == .wired)
    #expect(ConnectionStatus.shown(.offline, enabled: true) == .offline)
}

@Test func theSwitchHasAKeyOfItsOwnBesideTheBatterys() {
    #expect(ConnectionStatus.key == "player.showsNetworkType")
    #expect(ConnectionStatus.key != BatteryPercentage.key)
}

@Test func theKindsRawValuesRoundTrip() {
    for kind in ConnectionKind.allCases { #expect(ConnectionKind(rawValue: kind.rawValue) == kind) }
    #expect(ConnectionKind(rawValue: "ssid") == nil)
}

@Test func dataSaverAsksTMDBForASmallerSizeOnlyWhileSaving() {
    let poster = URL(string: "https://image.tmdb.org/t/p/w500/abc.jpg")!
    // Off, or on Wi-Fi: the address as it came, so nobody's covers change until they ask.
    #expect(DataSaver.artwork(poster, enabled: false, expensive: true) == poster)
    #expect(DataSaver.artwork(poster, enabled: true, expensive: false) == poster)
    // Saving on an expensive network: one size down, whatever size was asked for.
    #expect(DataSaver.artwork(poster, enabled: true, expensive: true).absoluteString
            == "https://image.tmdb.org/t/p/w342/abc.jpg")
    #expect(DataSaver.artwork(URL(string: "https://images.tmdb.org/t/p/original/abc.jpg")!,
                              enabled: true, expensive: true).absoluteString
            == "https://images.tmdb.org/t/p/w780/abc.jpg")
    #expect(DataSaver.artwork(URL(string: "https://image.tmdb.org/t/p/w1280/abc.jpg")!,
                              enabled: true, expensive: true).absoluteString
            == "https://image.tmdb.org/t/p/w500/abc.jpg")
    // Another host's artwork has no sizes to step down: untouched, query and all.
    let other = URL(string: "https://cdn.example.com/w500/abc.jpg?x=1")!
    #expect(DataSaver.artwork(other, enabled: true, expensive: true) == other)
    // Already the smallest the saver asks for: left alone rather than guessed smaller.
    let small = URL(string: "https://image.tmdb.org/t/p/w185/abc.jpg")!
    #expect(DataSaver.artwork(small, enabled: true, expensive: true) == small)
}
