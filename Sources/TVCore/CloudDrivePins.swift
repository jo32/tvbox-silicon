import Foundation

/// A viewer's pinned drive tiles (#8862), distinct from pinned files inside a drive.
/// The caller supplies the open profile's defaults; only drive keys are kept, never addresses or sign-ins.
public enum CloudDrivePins {
    public static let key = "cloudDrivePins.v1"
    public static let limit = 20

    /// Server ids are normally UUIDs, but restored ids can be arbitrary strings.
    public static func identity(for drive: CloudFilesDrive) -> String {
        if case .alist(let server) = drive {
            return "alist." + PluginChecksum.sha256(Data(server.id.utf8))
        }
        return drive.key
    }

    public static func load(defaults: UserDefaults) -> [String] {
        normalized(defaults.stringArray(forKey: key) ?? [])
    }

    /// The newly pinned drive goes first; a full list drops its oldest pin.
    @discardableResult
    public static func toggle(_ driveKey: String, defaults: UserDefaults) -> [String] {
        var pinned = load(defaults: defaults)
        guard valid(driveKey) else { return pinned }
        if let index = pinned.firstIndex(of: driveKey) {
            pinned.remove(at: index)
        } else {
            pinned.insert(driveKey, at: 0)
            pinned = Array(pinned.prefix(limit))
        }
        defaults.set(pinned, forKey: key)
        return pinned
    }

    /// Pinned entries in pin order, then the others in their original order.
    public static func arrange<Item>(_ items: [Item], pinned: [String], key: (Item) -> String) -> [Item] {
        let ranks = Dictionary(uniqueKeysWithValues: normalized(pinned).enumerated().map { ($0.element, $0.offset) })
        return items.enumerated().sorted {
            let left = ranks[key($0.element)] ?? Int.max, right = ranks[key($1.element)] ?? Int.max
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
    }

    private static func normalized(_ keys: [String]) -> [String] {
        var seen = Set<String>(), result: [String] = []
        for key in keys where valid(key) && seen.insert(key).inserted {
            result.append(key)
            if result.count == limit { break }
        }
        return result
    }

    private static func valid(_ key: String) -> Bool {
        if ["quark", "uc", "pan115", "baidu", "tianyi", "pan123", "guangya", "yun139", "aliyun", "xunlei"].contains(key) {
            return true
        }
        guard key.hasPrefix("alist.") else { return false }
        let hash = key.dropFirst(6)
        return hash.count == 64 && hash.allSatisfy { "0123456789abcdef".contains($0) }
    }
}
