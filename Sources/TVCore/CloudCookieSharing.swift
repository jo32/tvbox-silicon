import Foundation

/// Copies the drive logins saved on this device into the subscriptions that already use the same
/// credential. A field a source does not have is never added, so configurations stay byte for byte
/// unchanged except for the values the user asked to share.
public enum CloudCookieSharing {
    /// Off until the user turns the switch on in Cloud Drive Accounts.
    public static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "shareCloudCookiesWithSubscriptions") as? Bool ?? false }
        set {
            UserDefaults.standard.set(newValue, forKey: "shareCloudCookiesWithSubscriptions")
            NotificationCenter.default.post(name: enabledChanged, object: nil)
        }
    }

    public static let enabledChanged = Notification.Name("cloudCookieSharing.enabledChanged")

    /// `ext` keys TVBox plugins use for each saved login. Every matching key is replaced so a source
    /// that relies on an alias stays consistent with one that uses the canonical name.
    public static let fields: [(keys: [String], value: (CloudDriveAccounts) -> String)] = [
        (["quarkCookie", "quark_cookie", "cookie"], { $0.quarkCookie }),
        (["uc_cookie", "ucCookie"], { $0.ucCookie }),
        (["uc_token", "ucToken", "tvToken"], { $0.ucToken }),
        (["baidu_cookie", "baiduCookie"], { $0.baiduCookie ?? "" }),
    ]

    /// The credentials worth writing, in a stable order.
    public static func values(from accounts: CloudDriveAccounts) -> [(keys: [String], value: String)] {
        fields.compactMap { field in
            let value = field.value(accounts).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : (field.keys, value)
        }
    }

    /// Replaces credentials in a subscription's sources. Returns the original subscription unchanged
    /// when none of its sources already carry a matching field.
    public static func applying(to subscription: Subscription, accounts: CloudDriveAccounts) -> (subscription: Subscription, changed: Bool) {
        let values = self.values(from: accounts)
        guard !values.isEmpty else { return (subscription, false) }
        var sites = subscription.sites
        var changed = false
        for index in sites.indices {
            guard var ext = sites[index].raw["ext"]?.object else { continue }
            var siteChanged = false
            for field in values {
                for key in field.keys where ext[key] != nil {
                    guard ext[key]?.string != field.value else { continue }
                    ext[key] = .string(field.value)
                    siteChanged = true
                }
            }
            guard siteChanged else { continue }
            var raw = sites[index].raw
            raw["ext"] = .object(ext)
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
}
