import Foundation
import Testing
@testable import TVCore

private func cloudSite(_ key: String, ext: [String: JSONValue]) -> Site {
    Site(key: key, name: key, type: 3, api: "https://example.com/\(key).js", raw: ["ext": .object(ext)])
}

private func cloudSubscription(_ host: String, sites: [Site]) -> Subscription {
    Subscription(origin: URL(string: "https://\(host)/config.json")!, importedAt: Date(), sites: sites, lives: [], raw: [:])
}

@Test func signedInDriveLoginsAreCopiedOnlyIntoFieldsTheSourceAlreadyHas() {
    var accounts = CloudDriveAccounts()
    accounts.quarkCookie = "__pus=newQuark"
    accounts.ucCookie = "__pus=newUC"
    accounts.ucToken = "eyJnewToken"
    accounts.baiduCookie = "BDUSS=newBaidu"

    let original = cloudSubscription("a.example", sites: [
        cloudSite("quark", ext: ["cookie": .string("__pus=old"), "other": .string("keep")]),
        cloudSite("uc", ext: ["uc_cookie": .string("__pus=oldUC"), "uc_token": .string("oldToken")]),
        cloudSite("baidu", ext: ["baidu_cookie": .string("BDUSS=oldBaidu")]),
        cloudSite("unrelated", ext: ["endpoint": .string("https://example.com")]),
    ])

    let applied = CloudCookieSharing.applying(to: original, accounts: accounts)
    #expect(applied.changed)
    let sites = applied.subscription.sites
    #expect(sites[0].raw["ext"]?.object?["cookie"]?.string == "__pus=newQuark")
    #expect(sites[0].raw["ext"]?.object?["other"]?.string == "keep")
    #expect(sites[1].raw["ext"]?.object?["uc_cookie"]?.string == "__pus=newUC")
    #expect(sites[1].raw["ext"]?.object?["uc_token"]?.string == "eyJnewToken")
    #expect(sites[2].raw["ext"]?.object?["baidu_cookie"]?.string == "BDUSS=newBaidu")
    // An unrelated source is never given a credential field it did not have.
    #expect(sites[3].raw["ext"]?.object?["cookie"] == nil)
    #expect(sites[3].raw["ext"]?.object?["endpoint"]?.string == "https://example.com")
    // Applying the same logins twice is a no-op.
    #expect(!CloudCookieSharing.applying(to: applied.subscription, accounts: accounts).changed)
}

@Test func aliasKeysAreKeptInSyncWithTheMainField() {
    var accounts = CloudDriveAccounts()
    accounts.ucCookie = "__pus=alias"
    let original = cloudSubscription("b.example", sites: [
        cloudSite("uc", ext: ["uc_cookie": .string("old"), "ucCookie": .string("old")]),
    ])
    let applied = CloudCookieSharing.applying(to: original, accounts: accounts)
    #expect(applied.changed)
    #expect(applied.subscription.sites[0].raw["ext"]?.object?["uc_cookie"]?.string == "__pus=alias")
    #expect(applied.subscription.sites[0].raw["ext"]?.object?["ucCookie"]?.string == "__pus=alias")
}

@Test func emptyLoginsLeaveSubscriptionsUntouched() {
    let original = cloudSubscription("c.example", sites: [
        cloudSite("quark", ext: ["cookie": .string("__pus=keep")]),
    ])
    let applied = CloudCookieSharing.applying(to: original, accounts: CloudDriveAccounts())
    #expect(!applied.changed)
    #expect(applied.subscription.sites[0].raw["ext"]?.object?["cookie"]?.string == "__pus=keep")
}

@Test func sharingSwitchRoundTripsThroughUserDefaults() {
    let key = "shareCloudCookiesWithSubscriptions"
    let defaults = UserDefaults.standard
    let previous = defaults.object(forKey: key)
    defer {
        if let previous { defaults.set(previous, forKey: key) }
        else { defaults.removeObject(forKey: key) }
    }
    CloudCookieSharing.enabled = false
    #expect(!CloudCookieSharing.enabled)
    CloudCookieSharing.enabled = true
    #expect(CloudCookieSharing.enabled)
    #expect(defaults.bool(forKey: key))
}
