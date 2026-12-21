import Foundation
import Network

/// Which network a song is streaming over (#8155), so streaming quality can differ between Wi-Fi and cellular data.
public enum MusicNetworkKind: String, Sendable, CaseIterable {
    case wifi
    case cellular
    /// Wired, a simulator's host network, or anything that is neither Wi-Fi nor cellular: follows the default quality.
    case other

    public var name: String {
        switch self {
        case .wifi: L10n.text("Wi-Fi")
        case .cellular: L10n.text("Cellular")
        case .other: L10n.text("Other Network")
        }
    }
}

/// The three per-place audio quality choices of #8155: streaming on Wi-Fi, streaming on cellular, and downloads.
public enum MusicQualitySlot: String, CaseIterable, Identifiable, Sendable {
    case wifi
    case cellular
    case download
    public var id: String { rawValue }

    /// The defaults key holding the slot's override; an absent key follows the default `musicQuality`.
    public var key: String {
        switch self {
        case .wifi: MusicQualityPolicy.wifiKey
        case .cellular: MusicQualityPolicy.cellularKey
        case .download: MusicQualityPolicy.downloadKey
        }
    }
    public var title: String {
        switch self {
        case .wifi: L10n.text("Wi-Fi Audio Quality")
        case .cellular: L10n.text("Cellular Audio Quality")
        case .download: L10n.text("Download Audio Quality")
        }
    }
    public var symbol: String {
        switch self {
        case .wifi: "wifi"
        case .cellular: "antenna.radiowaves.left.and.right"
        case .download: "arrow.down.circle"
        }
    }
}

/// How the per-network and download quality choices resolve (#8155): a stored override wins, otherwise the default
/// `musicQuality` applies, as before. The mapping from a network path to `MusicNetworkKind` is a pure function so it
/// can be tested without a live network.
public enum MusicQualityPolicy {
    public static let wifiKey = "musicQualityWifi"
    public static let cellularKey = "musicQualityCellular"
    public static let downloadKey = "musicQualityDownload"

    /// Maps a path's interface and cost to the streaming kind: Wi-Fi first, then cellular (or any costly path), else other.
    public static func networkKind(usesWifi: Bool, usesCellular: Bool, isExpensive: Bool) -> MusicNetworkKind {
        if usesWifi { return .wifi }
        if usesCellular || isExpensive { return .cellular }
        return .other
    }

    /// The quality to ask for: the slot's override when the listener set one, else the default.
    public static func preference(base: MusicQualityPreference, override: MusicQualityPreference?) -> MusicQualityPreference {
        override ?? base
    }

    /// Reads a stored override; an unknown raw value (from an older or newer build) is ignored, not an error.
    public static func storedQuality(_ defaults: UserDefaults, key: String) -> MusicQualityPreference? {
        defaults.string(forKey: key).flatMap(MusicQualityPreference.init(rawValue:))
    }

    /// Writes an override (nil removes the key, so the default applies again).
    public static func store(_ value: MusicQualityPreference?, defaults: UserDefaults, key: String) {
        if let value { defaults.set(value.rawValue, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

public extension MusicPreferences {
    /// The quality for a new song played on `kind` (#8155): the Wi-Fi or cellular override, else the default.
    func quality(for kind: MusicNetworkKind) -> MusicQualityPreference {
        switch kind {
        case .wifi: MusicQualityPolicy.preference(base: quality, override: wifiQuality)
        case .cellular: MusicQualityPolicy.preference(base: quality, override: cellularQuality)
        case .other: quality
        }
    }

    /// The quality downloads ask for (#8155): the download override, else the default.
    var downloadPreference: MusicQualityPreference {
        MusicQualityPolicy.preference(base: quality, override: downloadQuality)
    }

    /// One of the three overrides by slot (#8155), for settings screens that list them.
    subscript(slot: MusicQualitySlot) -> MusicQualityPreference? {
        get {
            switch slot {
            case .wifi: wifiQuality
            case .cellular: cellularQuality
            case .download: downloadQuality
            }
        }
        set {
            switch slot {
            case .wifi: wifiQuality = newValue
            case .cellular: cellularQuality = newValue
            case .download: downloadQuality = newValue
            }
        }
    }
}

/// Reports the kind of network the app is on, for choosing the streaming quality (#8155). Updated off the main
/// thread by `NWPathMonitor`; `kind` is safe to read anywhere.
public final class MusicNetworkMonitor: @unchecked Sendable {
    public static let shared = MusicNetworkMonitor()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var kindNow: MusicNetworkKind = .other

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let kind = MusicQualityPolicy.networkKind(usesWifi: path.usesInterfaceType(.wifi),
                                                      usesCellular: path.usesInterfaceType(.cellular),
                                                      isExpensive: path.isExpensive)
            self.lock.withLock { self.kindNow = kind }
        }
        monitor.start(queue: DispatchQueue(label: "MusicNetworkMonitor", qos: .utility))
    }

    /// The current network kind; `.other` until the first path update arrives.
    public var kind: MusicNetworkKind { lock.withLock { kindNow } }
}
