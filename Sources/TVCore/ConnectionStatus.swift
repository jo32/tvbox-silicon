import Foundation

/// The kind of network the player's status shows beside the battery (#6793): Wi-Fi, cellular data, a cable, or none.
/// Only the kind is read and shown: no network name, address or carrier, and nothing about it is stored or logged.
public enum ConnectionKind: String, CaseIterable, Sendable {
    case wifi
    case cellular
    case wired
    /// No path that can carry traffic now.
    case offline
    /// Satisfied over none of the three (a simulator's host network, an interface the system reports as other):
    /// nothing is shown for it, rather than a guess.
    case other

    /// From a path's status and the interface types it uses, as `NWPathMonitor` reports them, so the rule is tested
    /// without a network. A path that can't carry traffic now is offline. Where a path uses more than one type, a
    /// cable wins over Wi-Fi and Wi-Fi over cellular, the order the system prefers them in. A path's cost alone
    /// (`isExpensive`) doesn't make it cellular: a personal hotspot is joined over Wi-Fi, and Wi-Fi is what shows.
    public static func kind(satisfied: Bool, wifi: Bool, cellular: Bool, wired: Bool) -> ConnectionKind {
        guard satisfied else { return .offline }
        if wired { return .wired }
        if wifi { return .wifi }
        if cellular { return .cellular }
        return .other
    }

    /// The SF Symbol shown in the status, as the status bar draws each; nil shows nothing.
    public var symbol: String? {
        switch self {
        case .wifi: "wifi"
        case .cellular: "cellularbars"
        case .wired: "cable.connector.horizontal"
        case .offline: "wifi.slash"
        case .other: nil
        }
    }

    /// What VoiceOver reads for the symbol.
    public var title: String {
        switch self {
        case .wifi: L10n.text("Wi-Fi")
        case .cellular: L10n.text("Cellular")
        case .wired: L10n.text("Ethernet")
        case .offline: L10n.text("No Connection")
        case .other: L10n.text("Other Network")
        }
    }
}

/// Data Saver (#5855): high-resolution artwork only on Wi-Fi. With the switch on and the network expensive
/// (cellular, or a hotspot the system marks expensive), TMDB artwork is asked for a size down, so rails and
/// grids pull a fraction of the bytes; on Wi-Fi, and for every other host, addresses are untouched. Off
/// unless chosen, so nobody's covers change until they ask.
public enum DataSaver {
    public static let key = "dataSaverArtwork"

    /// The address to load: a smaller TMDB rendition while saving, else the address as it came.
    public static func artwork(_ url: URL, enabled: Bool, expensive: Bool) -> URL {
        guard enabled, expensive, ["images.tmdb.org", "image.tmdb.org"].contains(url.host ?? "") else { return url }
        let smaller = ["original": "w780", "w1280": "w500", "w780": "w342", "w500": "w342", "w342": "w185"]
        var parts = url.pathComponents
        guard let index = parts.firstIndex(where: { smaller[$0] != nil }) else { return url }
        parts[index] = smaller[parts[index]]!
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = NSString.path(withComponents: parts)
        return components?.url ?? url
    }
}

/// The switch beside Battery Percentage (#6793). Off unless chosen, as the status's other extras are; while it is off
/// no network is watched. A display choice of this device, kept with the time and battery's own switches.
public enum ConnectionStatus {
    public static let key = "player.showsNetworkType"

    /// The kind to draw: nothing while the switch is off, or before the first path arrives.
    public static func shown(_ kind: ConnectionKind?, enabled: Bool) -> ConnectionKind? {
        guard enabled, let kind, kind.symbol != nil else { return nil }
        return kind
    }
}
