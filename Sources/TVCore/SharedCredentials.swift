import Foundation

/// A credential that a viewer wants every subscription to use. One credential per service: signing in
/// again anywhere replaces the old value, and the library writes it back into the sources that already
/// carry that credential field. Fields a source does not have are never added.
public struct SharedCredential: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case quarkCookie, ucCookie, ucToken, baiduCookie

        /// The name shown in Settings, in the app's language.
        public var title: String {
            switch self {
            case .quarkCookie: L10n.text("Quark Cookie")
            case .ucCookie: L10n.text("UC Cookie")
            case .ucToken: L10n.text("UC TV Token")
            case .baiduCookie: L10n.text("Baidu Cookie")
            }
        }

        public var isToken: Bool { self == .ucToken }

        public var badge: String { isToken ? L10n.text("Token") : L10n.text("Cookie") }

        /// `ext` keys TVBox plugins use for this credential. The first one found in a source wins when scanning;
        /// all of them are replaced when the library is applied, so a source with an alias stays consistent.
        public var extKeys: [String] {
            switch self {
            case .quarkCookie: ["cookie", "quarkCookie", "quark_cookie"]
            case .ucCookie: ["uc_cookie", "ucCookie"]
            case .ucToken: ["uc_token", "ucToken", "tvToken"]
            case .baiduCookie: ["baidu_cookie", "baiduCookie"]
            }
        }

        /// Recognizes a saved value in a source's `ext` object.
        static func detect(in fields: [String: JSONValue]) -> (Kind, String)? {
            for kind in Kind.allCases {
                for key in kind.extKeys {
                    if let value = fields[key]?.string, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return (kind, value)
                    }
                }
            }
            return nil
        }
    }

    /// The kind names the credential, so there is only one of each.
    public let id: String
    public var kind: Kind
    public var value: String
    /// Where the value came from: a subscription's name, or "Manual".
    public var source: String
    public var updatedAt: Date

    public init(kind: Kind, value: String, source: String = "", updatedAt: Date = Date()) {
        self.id = kind.rawValue
        self.kind = kind
        self.value = value
        self.source = source
        self.updatedAt = updatedAt
    }

    /// A short, safe summary: enough to recognize a credential without showing the secret itself.
    public var summary: String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 12 else { return L10n.text("%lld characters", trimmed.count) }
        let head = String(trimmed.prefix(8))
        let tail = String(trimmed.suffix(4))
        return L10n.text("%@…%@ (%lld characters)", head, tail, trimmed.count)
    }

    public var timeLabel: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: updatedAt)
    }
}

/// The cross-subscription credential library shown in Sources › Accounts.
public struct SharedCredentials: Codable, Sendable {
    public static let changed = Notification.Name("sharedCredentials.changed")

    /// On: a refreshed or edited credential replaces the old one in every subscription that uses it.
    public var autoShare = true
    public var items: [SharedCredential] = []

    public init() {}

    public static func load() -> SharedCredentials {
        vault.decoded(Self.self) ?? Self()
    }

    @discardableResult
    public func save() throws -> Bool {
        try vault.encode(self)
        NotificationCenter.default.post(name: Self.changed, object: nil)
        return true
    }

    public func item(_ kind: SharedCredential.Kind) -> SharedCredential? {
        items.first { $0.kind == kind }
    }

    public mutating func set(_ item: SharedCredential) {
        if let index = items.firstIndex(where: { $0.kind == item.kind }) {
            items[index] = item
        } else {
            items.append(item)
        }
        items.sort { $0.kind.rawValue < $1.kind.rawValue }
    }

    public mutating func remove(_ kind: SharedCredential.Kind) {
        items.removeAll { $0.kind == kind }
    }

    /// Reads the credentials already present in the viewer's subscriptions. The newest offer for a service
    /// wins; `source` remembers the subscription it came from. True when the library changed.
    @discardableResult
    public mutating func adopt(from documents: [String: Subscription], entries: [SubscriptionEntry]) -> Bool {
        var found: [SharedCredential.Kind: SharedCredential] = [:]
        for entry in entries {
            guard let document = documents[entry.address] else { continue }
            for site in document.sites {
                guard let fields = site.raw["ext"]?.object, let (kind, value) = SharedCredential.Kind.detect(in: fields) else { continue }
                guard found[kind] == nil else { continue }
                found[kind] = SharedCredential(kind: kind, value: value, source: entry.title)
            }
        }
        var changed = false
        for (kind, candidate) in found {
            if let current = item(kind) {
                if current.value != candidate.value {
                    set(candidate)
                    changed = true
                }
            } else {
                set(candidate)
                changed = true
            }
        }
        return changed
    }

    /// Writes the library's values into a subscription's sources. Only fields the source already has are
    /// replaced, so a source that never used a credential keeps its configuration byte for byte.
    public func applying(to subscription: Subscription) -> (subscription: Subscription, changed: Bool) {
        guard !items.isEmpty else { return (subscription, false) }
        var sites = subscription.sites
        var changed = false
        for index in sites.indices {
            guard var fields = sites[index].raw["ext"]?.object else { continue }
            var siteChanged = false
            for item in items {
                for key in item.kind.extKeys where fields[key] != nil {
                    guard fields[key]?.string != item.value else { continue }
                    fields[key] = .string(item.value)
                    siteChanged = true
                }
            }
            guard siteChanged else { continue }
            var raw = sites[index].raw
            raw["ext"] = .object(fields)
            sites[index] = Site(key: sites[index].key, name: sites[index].name, type: sites[index].type,
                                api: sites[index].api, raw: raw, provenance: sites[index].provenance,
                                detectedRuntime: sites[index].detectedRuntime)
            changed = true
        }
        guard changed else { return (subscription, false) }
        let updated = Subscription(origin: subscription.origin, importedAt: subscription.importedAt,
                                   sites: sites, lives: subscription.lives, raw: subscription.raw)
        return (updated, true)
    }

    /// A summary for the Sources tile.
    public static var summary: String {
        let library = load()
        return library.items.isEmpty ? L10n.text("Not Shared") : L10n.text("%lld shared", library.items.count)
    }

    /// Kept outside backups, alongside the app's other credentials (#3782).
    static let vault = SecretVault(store: SecretStores.app, account: "shared-credentials", legacyFile: nil)
}
