import Foundation
import Observation

/// The viewer's own `ext` for a source (#5071). Some sources need an account or another setting written in their
/// subscription's `ext` (AVDB's JavDB account, say), and the app had no place to see or edit it: the source could
/// only say "fill in ext in the subscription", and the subscription file had to be edited and imported again.
///
/// An `ext` often holds an account or a cookie, so overrides live in the Keychain through `SecretVault`, never in
/// plain user defaults and never in the log, and each one belongs to exactly one plugin: the profile that saved it,
/// the address of the subscription that actually offers the source (its `provenance`, not the merged list's first
/// subscription) and the key that subscription gave the source (`sourceKey`, not a key a merge renamed). Another
/// profile, another subscription with the same key, or a subscription put in place of this one (a new address, a
/// removed and re-added list) never reads it. Applying them leaves the subscription document untouched: refreshing
/// the same subscription keeps the viewer's value until they reset it to the subscription's own.
@MainActor @Observable public final class SourceExtOverrides {
    /// Bumps on every change, so a cached source list can be reused until then.
    public private(set) var revision = 0
    /// Called after every change, so the store rebuilds the merged subscription at once.
    @ObservationIgnored public var onUpdate: (@MainActor () -> Void)?
    /// The profile whose overrides this reads and writes; others in the same document are kept as they are.
    public let profile: String
    /// Every profile's saved values by `key(profile:origin:sourceKey:)`, as last read or saved.
    private var stored: [String: JSONValue] { didSet { mine = Self.values(in: stored, profile: profile) } }
    /// This profile's values by subscription address, then source key: read for every source as the list is merged,
    /// so no key is encoded per source.
    private var mine: [String: [String: JSONValue]]
    private let vault: SecretVault
    /// The Keychain item that holds the overrides (one document for every profile, like the app's other secrets).
    static let account = "source-ext-overrides"
    /// Marks a key of this layout; a key without it is from a build that scoped by the merged list alone.
    nonisolated static let scheme = "ext.v2"

    public convenience init(profile: String) {
        self.init(profile: profile, vault: SecretVault.signIn(Self.account, folder: Self.account, defaultsKey: "sourceExtOverrides"))
    }

    /// For tests: a memory-backed vault, never the real Keychain.
    init(profile: String, vault: SecretVault) {
        self.profile = profile
        self.vault = vault
        let saved = vault.decoded([String: JSONValue].self) ?? [:]
        stored = saved
        mine = Self.values(in: saved, profile: profile)
        dropUnscopedKeys()
    }

    /// Whether this profile saved no override at all.
    public var isEmpty: Bool { mine.isEmpty }

    /// The key an override is saved under: profile, the address of the subscription that offers the source and the
    /// key that subscription gave it, as JSON so no identifier can run into another.
    public nonisolated static func key(profile: String, origin: URL, sourceKey: String) -> String {
        String(data: try! JSONEncoder().encode([scheme, profile, origin.absoluteString, sourceKey]), encoding: .utf8)!
    }

    /// `site`'s key in `profile`: its own subscription's address (`fallback` only for a source without one) and the
    /// key its subscription gave it, whatever key a merge showed it under.
    public nonisolated static func key(_ site: Site, origin fallback: URL, profile: String) -> String {
        key(profile: profile, origin: site.origin(or: fallback), sourceKey: site.sourceKey)
    }

    /// The parts of a key of this layout: nil for any other.
    nonisolated static func parts(of key: String) -> (profile: String, origin: String, sourceKey: String)? {
        guard let data = key.data(using: .utf8), let parts = try? JSONDecoder().decode([String].self, from: data),
              parts.count == 4, parts[0] == scheme else { return nil }
        return (parts[1], parts[2], parts[3])
    }

    nonisolated static func profile(of key: String) -> String? { parts(of: key)?.profile }

    nonisolated static func values(in stored: [String: JSONValue], profile: String) -> [String: [String: JSONValue]] {
        var values: [String: [String: JSONValue]] = [:]
        for (key, value) in stored {
            guard let parts = parts(of: key), parts.profile == profile else { continue }
            values[parts.origin, default: [:]][parts.sourceKey] = value
        }
        return values
    }

    /// The viewer's `ext` for this source, if this profile saved one for it; nil means the subscription's own value.
    public func ext(for site: Site, origin: URL) -> JSONValue? {
        mine[site.origin(or: origin).absoluteString]?[site.sourceKey]
    }

    /// Saves `value` as this source's `ext`. Throws when the Keychain refuses it; the value is not kept then.
    public func set(_ value: JSONValue, for site: Site, origin: URL) throws {
        var next = try current()
        next[Self.key(site, origin: origin, profile: profile)] = value
        try save(next)
    }

    /// Forgets the viewer's value for this source, so the subscription's own `ext` is used again.
    public func remove(for site: Site, origin: URL) {
        let key = Self.key(site, origin: origin, profile: profile)
        update { $0.removeValue(forKey: key) != nil }
    }

    /// Forgets what this profile saved for sources of these subscriptions (their addresses): the subscription was
    /// removed, or another address took its place, so nothing it offers later may read the old values.
    public func forget(origins: Set<String>) {
        guard !origins.isEmpty else { return }
        update { values in
            let gone = values.keys.filter { key in
                guard let parts = Self.parts(of: key) else { return false }
                return parts.profile == profile && origins.contains(parts.origin)
            }
            for key in gone { values[key] = nil }
            return !gone.isEmpty
        }
    }

    /// Forgets every value saved by a profile not in `profiles`, after one was deleted.
    public func keep(profiles: Set<String>) {
        update { values in
            let gone = values.keys.filter { key in Self.profile(of: key).map { !profiles.contains($0) } ?? true }
            for key in gone { values[key] = nil }
            return !gone.isEmpty
        }
    }

    /// `site` with the viewer's `ext` in place of the subscription's, when one was saved; unchanged otherwise.
    public func applied(to site: Site, origin: URL) -> Site {
        guard let value = ext(for: site, origin: origin) else { return site }
        return site.replacingExtension(with: value)
    }

    /// `sites` with their saved `ext` values applied; unchanged when this profile overrode nothing.
    public func applied(to sites: [Site], origin: URL) -> [Site] {
        guard !isEmpty else { return sites }
        return sites.map { applied(to: $0, origin: origin) }
    }

    /// The document as the vault holds it now: another device may have synced a change in since the last read. Throws
    /// when it can't be read, so a save never rebuilds the document from an empty stand-in.
    private func current() throws -> [String: JSONValue] {
        guard let data = try vault.read() else { return [:] }
        return try JSONDecoder().decode([String: JSONValue].self, from: data)
    }

    private func save(_ next: [String: JSONValue]) throws {
        try vault.encode(next.isEmpty ? nil : next)
        stored = next
        revision += 1
        onUpdate?()
    }

    /// Changes the saved document; `change` says whether it changed anything. A refusal is noted in the log, and what
    /// is shown is left as it was saved.
    private func update(_ change: (inout [String: JSONValue]) -> Bool) {
        do {
            var next = try current()
            guard change(&next) else { return }
            try save(next)
        } catch {
            Diagnostics.shared.record(.warning, "ext", "override not saved: \(error.localizedDescription)")
        }
    }

    /// Values a build before this layout saved were keyed by the merged list's first subscription and the shown key,
    /// with no profile: nothing tells whose plugin they were for, so they are dropped, never moved onto a guess.
    private func dropUnscopedKeys() {
        guard stored.keys.contains(where: { Self.parts(of: $0) == nil }) else { return }
        let before = stored.count
        stored = stored.filter { Self.parts(of: $0.key) != nil }
        do { try vault.encode(stored.isEmpty ? nil : stored) } catch {
            Diagnostics.shared.record(.warning, "ext", "old overrides not removed: \(error.localizedDescription)")
        }
        Diagnostics.shared.record(.info, "ext", "dropped \(before - stored.count) overrides saved without a scope")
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
    /// The subscription with the viewer's `ext` overrides applied (`SourceExtOverrides`, #5071). Each source is
    /// looked up by its own subscription's address, so a merged list never hands one subscription's value to another.
    @MainActor public func withExtOverrides(_ overrides: SourceExtOverrides) -> Subscription {
        guard !overrides.isEmpty else { return self }
        let replaced = overrides.applied(to: sites, origin: origin)
        guard replaced != sites else { return self }
        return Subscription(origin: origin, importedAt: importedAt, sites: replaced, lives: lives, raw: raw)
    }
}
