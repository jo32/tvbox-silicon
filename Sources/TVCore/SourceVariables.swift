import Foundation

/// A value the viewer gives Python and JavaScript sources through `ENV` (drpy-node's), beside the drive sign-ins that
/// `DriveAccess` hands them: a site's cookie, say. It is for every subscription or for one. One for a subscription
/// replaces one for every subscription, and either replaces a drive sign-in of the same key. Kept in the Keychain:
/// cookies are sign-ins.
public struct SourceVariable: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var key: String
    public var value: String
    /// The subscription (its config address, as `DriveAccess` keys it) it is for; nil for every subscription.
    public var config: String?

    public init(id: UUID = UUID(), key: String, value: String, config: String?) {
        self.id = id; self.key = key; self.value = value; self.config = config
    }
}

public enum SourceVariables {
    /// Posted after a save.
    public static let changed = Notification.Name("SourceVariablesChanged")
    static let vault = SecretVault(store: SecretStores.app, account: "source-variables", legacyFile: nil)

    /// Throws when the Keychain can't be read. A copy that reads but is damaged is set aside and starts
    /// empty, as AList's servers are (`AListServers.loadOrThrow`): read as empty with no copy kept, the
    /// next save of one value would replace every saved sign-in.
    public static func load() throws -> [SourceVariable] {
        guard let data = try vault.read() else { return [] }
        do { return try JSONDecoder().decode([SourceVariable].self, from: data) } catch {
            if vault.setAside(data) { Diagnostics.shared.record(.error, "secrets", "saved source variables damaged, set aside: \(error)") }
            return []
        }
    }

    public static func save(_ variables: [SourceVariable]) throws {
        try vault.write(variables.isEmpty ? nil : try JSONEncoder().encode(variables))
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// `variables` without the ones kept for `configs`: a removed subscription's own values go, every
    /// subscription's (`config` nil) and other subscriptions' stay.
    public static func removing(_ configs: Set<String>, from variables: [SourceVariable]) -> [SourceVariable] {
        variables.filter { $0.config.map { !configs.contains($0) } ?? true }
    }

    /// Forgets the values kept for `configs`, when there are any.
    public static func forget(configs: Set<String>) {
        guard !configs.isEmpty, let variables = try? load() else { return }
        let kept = removing(configs, from: variables)
        if kept.count != variables.count { try? save(kept) }
    }

    /// `variables` with the ones kept for `configs` rekeyed to `config`, as when the viewer points a subscription
    /// at another address: its own values follow it instead of being orphaned under the old address. A value the
    /// new address already has for the same key wins and the moved one is dropped, never overwriting it; every
    /// subscription's (`config` nil) and other subscriptions' stay. `keepingOriginals` copies instead of moving,
    /// for an old address another subscription still answers from.
    public static func moving(_ configs: Set<String>, to config: String, keepingOriginals: Bool = false,
                              from variables: [SourceVariable]) -> [SourceVariable] {
        guard !configs.isEmpty else { return variables }
        var taken = Set(variables.filter { $0.config == config }.map(\.key))
        var moved: [SourceVariable] = []
        for variable in variables {
            guard let own = variable.config, configs.contains(own), own != config else {
                moved.append(variable)
                continue
            }
            if keepingOriginals { moved.append(variable) }
            guard taken.insert(variable.key).inserted else { continue }
            var copy = variable
            copy.config = config
            if keepingOriginals { copy.id = UUID() }
            moved.append(copy)
        }
        return moved
    }

    /// Rekeys the values kept for `configs` to `config`, when there are any.
    public static func move(configs: Set<String>, to config: String, keepingOriginals: Bool = false) {
        guard !configs.isEmpty, let variables = try? load() else { return }
        let moved = moving(configs, to: config, keepingOriginals: keepingOriginals, from: variables)
        if moved != variables { try? save(moved) }
    }

    /// What a source of the subscription at `config` gets: every subscription's values, then its own over them.
    public static func values(for config: String, in variables: [SourceVariable]) -> [String: String] {
        var values: [String: String] = [:]
        for variable in variables where variable.config == nil && !variable.value.isEmpty { values[variable.key] = variable.value }
        for variable in variables where variable.config == config && !variable.value.isEmpty { values[variable.key] = variable.value }
        return values
    }

    /// A name a source can ask `ENV` for: letters, digits, `_`, `-` and `.`, at most 64 of them.
    public static func isValidKey(_ key: String) -> Bool {
        !key.isEmpty && key.count <= 64 && key.unicodeScalars.allSatisfy {
            ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || "_-.".unicodeScalars.contains($0)
        }
    }

    /// Clean a pasted credential in the variable editor, not the vault: sync and removing subscriptions
    /// must keep untouched values byte for byte. Other ENV values may be arbitrary source-specific text.
    public static func cleanValue(_ input: String, forKey key: String) -> String {
        let name = key.lowercased()
        let pieces = name.split(whereSeparator: { "_-.".contains($0) })
        let isCookie = pieces.contains("cookie") || name.hasSuffix("cookie") || name.hasSuffix("cookies")
        let isCredential = name.hasSuffix("token") || pieces.contains("key") || name.hasSuffix("apikey")
        guard isCookie || isCredential else { return input.trimmingCharacters(in: .whitespacesAndNewlines) }

        let punctuation: Set<Character> = ["；", ";", "。", ".", "，", ","]
        let quotes: [Character: Character] = ["\"": "\"", "'": "'", "“": "”", "‘": "’"]

        func cleanEdges(_ raw: String) -> String {
            var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            // Punctuation can sit outside a quote pair or just inside it.
            while !value.isEmpty {
                if let last = value.last, punctuation.contains(last) {
                    value.removeLast()
                } else if value.count >= 2, let first = value.first, quotes[first] == value.last {
                    value.removeFirst()
                    value.removeLast()
                } else {
                    break
                }
                value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return value
        }

        let value = cleanEdges(input)
        // A Cookie header's token= or key= is a cookie name, not an assignment to the ENV variable.
        guard !isCookie else { return value }
        for prefix in ["token=", "key="] where value.lowercased().hasPrefix(prefix) {
            let payload = cleanEdges(String(value.dropFirst(prefix.count)))
            // A multi-part credential/cookie must keep its assignments, spacing and separators.
            guard !payload.contains(where: { $0.isWhitespace || $0 == ";" || $0 == "；" }) else { return value }
            return payload
        }
        return value
    }

    /// A value to show in a list, on one line: only its start, never the whole sign-in.
    public static func masked(_ value: String) -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count > 16 else { return String(repeating: "•", count: min(max(value.count, 4), 8)) }
        return String(value.prefix(10)) + "…"
    }
}
