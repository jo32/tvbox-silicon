import Foundation
import Observation

/// The viewer's own `ext` for a source (#5071). Some sources need an account or another setting written in their
/// subscription's `ext` (AVDB's JavDB account, say), and the app had no place to see or edit it: the source could
/// only say "fill in ext in the subscription", and the subscription file had to be edited and imported again.
///
/// Overrides are kept per source (subscription origin + source key) in the Keychain through `SecretVault`, because an
/// `ext` often holds an account or a cookie; never in plain user defaults and never in the log. Applying them leaves
/// the subscription document untouched: refreshing or importing the subscription again keeps the viewer's value
/// until they reset it to the subscription's own.
@MainActor @Observable public final class SourceExtOverrides {
    /// The saved values by `key(_:origin:)`.
    public private(set) var values: [String: JSONValue]
    /// Bumps on every change, so a cached source list can be reused until then.
    public private(set) var revision = 0
    /// Called after every change, so the store rebuilds the merged subscription at once.
    @ObservationIgnored public var onUpdate: (@MainActor () -> Void)?
    private let vault: SecretVault
    /// The Keychain item that holds the overrides (one document, like the app's other secrets).
    static let account = "source-ext-overrides"

    public init() {
        vault = SecretVault.signIn(Self.account, folder: Self.account, defaultsKey: "sourceExtOverrides")
        values = vault.decoded([String: JSONValue].self) ?? [:]
    }

    /// For tests: a memory-backed vault, never the real Keychain.
    init(vault: SecretVault) {
        self.vault = vault
        values = vault.decoded([String: JSONValue].self) ?? [:]
    }

    public var isEmpty: Bool { values.isEmpty }

    /// The key a source's override is saved under: the subscription's address and the source's key, so the same
    /// source key in another subscription stays separate.
    public nonisolated static func key(_ site: Site, origin: URL) -> String {
        origin.absoluteString + "\u{1F}" + site.key
    }

    /// The viewer's `ext` for this source, if they saved one; nil means the subscription's own value is used.
    public func ext(for site: Site, origin: URL) -> JSONValue? {
        values[Self.key(site, origin: origin)]
    }

    /// Saves `value` as this source's `ext`. Throws when the Keychain refuses it; the value is not kept then.
    public func set(_ value: JSONValue, for site: Site, origin: URL) throws {
        var next = values
        next[Self.key(site, origin: origin)] = value
        try vault.encode(next)
        values = next
        revision += 1
        onUpdate?()
    }

    /// Forgets the viewer's value for this source, so the subscription's own `ext` is used again.
    public func remove(for site: Site, origin: URL) {
        let key = Self.key(site, origin: origin)
        guard values[key] != nil else { return }
        var next = values
        next[key] = nil
        let document: [String: JSONValue]? = next.isEmpty ? nil : next
        do { try vault.encode(document) } catch {
            Diagnostics.shared.record(.warning, "ext", "override not saved: \(error.localizedDescription)")
        }
        values = next
        revision += 1
        onUpdate?()
    }

    /// A subscription's saved overrides moved to its new address (#982), like the viewer's other per-subscription data.
    public func moveOrigin(from old: URL, to new: URL) {
        guard old.absoluteString != new.absoluteString else { return }
        let prefix = old.absoluteString + "\u{1F}"
        let newPrefix = new.absoluteString + "\u{1F}"
        var next: [String: JSONValue] = [:]
        var moved = false
        for (key, value) in values {
            if key.hasPrefix(prefix) {
                next[newPrefix + String(key.dropFirst(prefix.count))] = value
                moved = true
            } else {
                next[key] = value
            }
        }
        guard moved else { return }
        let document: [String: JSONValue]? = next.isEmpty ? nil : next
        do { try vault.encode(document) } catch {
            Diagnostics.shared.record(.warning, "ext", "override not saved: \(error.localizedDescription)")
        }
        values = next
        revision += 1
        onUpdate?()
    }

    /// `site` with the viewer's `ext` in place of the subscription's, when one was saved; unchanged otherwise.
    public func applied(to site: Site, origin: URL) -> Site {
        guard let value = ext(for: site, origin: origin) else { return site }
        return site.replacingExtension(with: value)
    }

    /// `sites` with their saved `ext` values applied; unchanged when nothing was overridden for this origin.
    public func applied(to sites: [Site], origin: URL) -> [Site] {
        let prefix = origin.absoluteString + "\u{1F}"
        guard values.keys.contains(where: { $0.hasPrefix(prefix) }) else { return sites }
        return sites.map { applied(to: $0, origin: origin) }
    }

    /// Reads the JSON text an editor shows. Empty or malformed text throws `SourceExtError.invalidJSON`.
    public nonisolated static func parse(_ text: String) throws -> JSONValue {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { throw SourceExtError.invalidJSON }
        do {
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw SourceExtError.invalidJSON
        }
    }

    /// JSON text for the editor: objects and arrays pretty-printed with sorted keys, strings and numbers as a JSON literal.
    public nonisolated static func formatted(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }
}

/// Why an `ext` text could not be saved (#5071).
public enum SourceExtError: LocalizedError, Sendable {
    case invalidJSON
    public var errorDescription: String? {
        switch self {
        case .invalidJSON: L10n.text("Enter valid JSON.")
        }
    }
}

extension Subscription {
    /// The subscription with the viewer's `ext` overrides applied (`SourceExtOverrides`, #5071).
    @MainActor public func withExtOverrides(_ overrides: SourceExtOverrides) -> Subscription {
        guard !overrides.isEmpty else { return self }
        let replaced = overrides.applied(to: sites, origin: origin)
        guard replaced != sites else { return self }
        return Subscription(origin: origin, importedAt: importedAt, sites: replaced, lives: lives, raw: raw)
    }
}
