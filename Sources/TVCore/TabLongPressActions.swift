import Foundation

/// The destination a long press on a phone tab opens (#9361), by the source section's raw value
/// (`AppSection.rawValue`: "Watch Now", "Discover", "Novels", …). Saved under `key` as one JSON object of only the
/// entries that differ from `defaults`; an empty string value means "None" (an explicitly disabled built-in shortcut).
/// An empty stored value means the viewer has not changed anything, so `defaults` apply.
///
/// Read leniently, like `TabIconChoices`: a damaged or hand-edited value falls back to the built-in shortcuts, and
/// entries whose section or target is not a valid name are dropped. It sits with the tab order and icons in the
/// app-wide defaults: how the app is laid out, not a profile's library.
public struct TabLongPressActions: Equatable, Sendable {
    /// No dot in it, so `@AppStorage` redraws every view that reads it on iOS 17 too (see `StoredSetting`).
    public static let key = "tabLongPressActions"
    /// More than the app has sections, so a full set always fits.
    public static let maxEntries = 32
    public static let maxSectionLength = 64
    /// A value much longer than a full set could be is not read at all.
    public static let maxStoredLength = 8_192

    /// The shortcuts offered out of the box: long-pressing Watch Now or Discover opens Global Search, and
    /// long-pressing Novels opens Manga. Every other tab has no long-press action until the viewer picks one.
    public static let defaults: [String: String] = [
        "Watch Now": "Global Search",
        "Discover": "Global Search",
        "Novels": "Manga",
    ]

    public private(set) var targets: [String: String]

    /// The shortcuts a fresh installation has, before any customization.
    public static var builtIn: TabLongPressActions { TabLongPressActions(stored: "") }

    /// An explicit map of section name to destination, without `defaults` merged in.
    public init(_ targets: [String: String] = [:]) {
        self.targets = Self.sanitized(targets)
    }

    public init(stored: String) {
        guard !stored.isEmpty, stored.utf8.count <= Self.maxStoredLength,
              let data = stored.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            targets = Self.defaults
            return
        }
        var result = Self.defaults
        for (section, value) in Self.sanitized(object.compactMapValues { $0 as? String }) {
            result[section] = value
        }
        targets = result
    }

    public init(defaults: UserDefaults) {
        self.init(stored: defaults.string(forKey: Self.key) ?? "")
    }

    /// Only the differences from `defaults`, with sorted keys so the same picks always save the same string;
    /// empty when every tab is at its built-in shortcut.
    public var stored: String {
        let changes = targets.filter { Self.defaults[$0.key] != $0.value }
        guard !changes.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: changes, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    /// Where a long press on `section` goes, or nil when it has no action.
    public func action(for section: String) -> String? {
        guard let target = targets[section], !target.isEmpty else { return nil }
        return target
    }

    /// Picks `target` for `section`, or with nil explicitly turns off even a built-in shortcut. A section name that
    /// isn't valid, a target name that isn't valid, or a target equal to its own source changes nothing.
    public mutating func set(_ target: String?, for section: String) {
        guard Self.isSectionName(section),
              targets[section] != nil || Self.defaults[section] != nil || targets.count < Self.maxEntries else { return }
        guard let target else {
            targets[section] = ""
            return
        }
        guard Self.isSectionName(target), target != section else { return }
        targets[section] = target
    }

    /// Saves to `defaults`, removing the key when everything is back to the built-in shortcuts.
    public func save(to defaults: UserDefaults) {
        let text = stored
        if text.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(text, forKey: Self.key) }
    }

    /// Restores the built-in shortcuts. The tab order and icons are settings of their own and stay as they are.
    public static func reset(defaults: UserDefaults) {
        defaults.removeObject(forKey: key)
    }

    /// A section's raw value: letters, digits and spaces ("Playback History"), not blank.
    public static func isSectionName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= maxSectionLength, name.trimmingCharacters(in: .whitespaces) == name else {
            return false
        }
        return name.unicodeScalars.allSatisfy {
            TabGlyph.lower.contains($0) || TabGlyph.upper.contains($0) || TabGlyph.digits.contains($0) || $0 == " "
        }
    }

    /// The valid entries of `raw`, at most `maxEntries`, taken in the sections' sorted order so the same value always
    /// keeps the same ones. An empty target is kept as an explicit "None".
    static func sanitized(_ raw: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for section in raw.keys.sorted() where result.count < maxEntries && isSectionName(section) {
            let target = raw[section] ?? ""
            if target.isEmpty || isSectionName(target) { result[section] = target }
        }
        return result
    }
}
