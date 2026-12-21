import Foundation

/// The icon a viewer picked for one section of the tab bar and More (#5525): an SF Symbol, or a Kubai artwork from
/// the app's asset catalog (`k-<icon>-<colour>`). Saved as `sf:<symbol>` or `kubai:<artwork>`.
public enum TabGlyph: Hashable, Sendable {
    case system(String)
    case kubai(String)

    /// Longest name either kind takes; SF Symbol and Kubai names are far shorter.
    public static let maxNameLength = 64

    /// `sf:star.fill` or `kubai:k-music-pink`; nil for anything else (no prefix, an empty or over-long name, a character
    /// neither kind of name has, a Kubai motion strip).
    public init?(raw: String) {
        guard raw.utf8.count <= Self.maxNameLength + 6 else { return nil }
        if raw.hasPrefix("sf:"), Self.isSymbolName(String(raw.dropFirst(3))) {
            self = .system(String(raw.dropFirst(3)))
        } else if raw.hasPrefix("kubai:"), Self.isKubaiName(String(raw.dropFirst(6))) {
            self = .kubai(String(raw.dropFirst(6)))
        } else {
            return nil
        }
    }

    public var raw: String {
        switch self {
        case .system(let name): "sf:" + name
        case .kubai(let name): "kubai:" + name
        }
    }

    public var name: String {
        switch self {
        case .system(let name), .kubai(let name): name
        }
    }

    /// An SF Symbol name: lower-case letters, digits and single dots between them (`play.rectangle.fill`).
    public static func isSymbolName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= maxNameLength, !name.hasPrefix("."), !name.hasSuffix("."),
              !name.contains("..") else { return false }
        return name.unicodeScalars.allSatisfy { lower.contains($0) || digits.contains($0) || $0 == "." }
    }

    /// A Kubai still in the asset catalog: `k-` and lower-case words joined by single hyphens, never a `-motion` strip.
    public static func isKubaiName(_ name: String) -> Bool {
        guard name.hasPrefix("k-"), name.utf8.count > 2, name.utf8.count <= maxNameLength, !name.hasSuffix("-"),
              !name.contains("--"), !name.hasSuffix("-motion") else { return false }
        return name.unicodeScalars.allSatisfy { lower.contains($0) || digits.contains($0) || $0 == "-" }
    }

    static let lower: ClosedRange<Unicode.Scalar> = "a"..."z"
    static let upper: ClosedRange<Unicode.Scalar> = "A"..."Z"
    static let digits: ClosedRange<Unicode.Scalar> = "0"..."9"
}

/// Every section's picked icon, by the section's raw value (`AppSection.rawValue`: "Watch Now", "Music", …). A section
/// with no pick draws its own icon. Saved under `key` as one JSON object (`{"Music":"kubai:k-music-pink"}`), an empty
/// string when nothing is picked. It sits with the tab order (`phoneTabOrder`) and Icon Style in the app-wide
/// defaults: how the app looks, not a profile's library.
///
/// Read leniently: a damaged or hand-edited value never fails, it just loses what it can't read. An entry whose section
/// or icon isn't valid is dropped; past `maxEntries` the rest are left out.
public struct TabIconChoices: Equatable, Sendable {
    /// No dot in it, so `@AppStorage` redraws every view that reads it on iOS 17 too (see `StoredSetting`).
    public static let key = "tabIcons"
    /// More than the app has sections, so a full set always fits.
    public static let maxEntries = 32
    public static let maxSectionLength = 64
    /// A value much longer than a full set could be is not read at all.
    public static let maxStoredLength = 8_192

    public private(set) var glyphs: [String: TabGlyph]

    public init(_ glyphs: [String: TabGlyph] = [:]) {
        self.glyphs = Self.sanitized(glyphs.mapValues(\.raw))
    }

    public init(stored: String) {
        guard !stored.isEmpty, stored.utf8.count <= Self.maxStoredLength, let data = stored.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            glyphs = [:]
            return
        }
        glyphs = Self.sanitized(object.compactMapValues { $0 as? String })
    }

    public init(defaults: UserDefaults) {
        self.init(stored: defaults.string(forKey: Self.key) ?? "")
    }

    /// The JSON to save, keys sorted so the same picks always save the same string; empty when nothing is picked.
    public var stored: String {
        guard !glyphs.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: glyphs.mapValues(\.raw), options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    public var isEmpty: Bool { glyphs.isEmpty }

    public func glyph(for section: String) -> TabGlyph? { glyphs[section] }

    /// Picks `glyph` for `section`, or with nil goes back to the section's own icon. A section name that isn't valid
    /// changes nothing, and neither does a new section once `maxEntries` are picked.
    public mutating func set(_ glyph: TabGlyph?, for section: String) {
        guard Self.isSectionName(section) else { return }
        guard let glyph else { glyphs[section] = nil; return }
        guard glyphs[section] != nil || glyphs.count < Self.maxEntries else { return }
        glyphs[section] = glyph
    }

    /// Saves to `defaults`, removing the key when nothing is picked.
    public func save(to defaults: UserDefaults) {
        let text = stored
        if text.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(text, forKey: Self.key) }
    }

    /// Every section back to its own icon. The tab order is a setting of its own and stays as it is.
    public static func reset(defaults: UserDefaults) {
        defaults.removeObject(forKey: key)
    }

    /// A section's raw value: letters, digits and spaces ("Playback History"), not blank.
    public static func isSectionName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= maxSectionLength, name.trimmingCharacters(in: .whitespaces) == name else { return false }
        return name.unicodeScalars.allSatisfy {
            TabGlyph.lower.contains($0) || TabGlyph.upper.contains($0) || TabGlyph.digits.contains($0) || $0 == " "
        }
    }

    /// The valid entries of `raw`, at most `maxEntries`, taken in the sections' sorted order so the same value always
    /// keeps the same ones.
    static func sanitized(_ raw: [String: String]) -> [String: TabGlyph] {
        var result: [String: TabGlyph] = [:]
        for section in raw.keys.sorted() where result.count < maxEntries && isSectionName(section) {
            if let value = raw[section], let glyph = TabGlyph(raw: value) { result[section] = glyph }
        }
        return result
    }
}
