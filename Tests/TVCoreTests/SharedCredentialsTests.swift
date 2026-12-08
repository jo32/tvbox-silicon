import Foundation
import Testing
@testable import TVCore

private func site(_ key: String, ext: [String: JSONValue]) -> Site {
    Site(key: key, name: key, type: 3, api: "https://example.com/\(key).js", raw: ["ext": .object(ext)])
}

private func subscription(_ host: String, sites: [Site]) -> Subscription {
    Subscription(origin: URL(string: "https://\(host)/config.json")!, importedAt: Date(), sites: sites, lives: [], raw: [:])
}

@Test func scanningFindsDriveCredentialsInSubscriptionExt() {
    let entries = [
        SubscriptionEntry(address: "https://a.example/config.json", name: "A"),
        SubscriptionEntry(address: "https://b.example/config.json", name: "B"),
    ]
    let documents = [
        entries[0].address: subscription("a.example", sites: [
            site("quark", ext: ["cookie": .string("__pus=a"), "other": .string("keep")]),
            site("uc", ext: ["uc_cookie": .string("__pus=ucA")]),
        ]),
        entries[1].address: subscription("b.example", sites: [
            site("baidu", ext: ["baidu_cookie": .string("BDUSS=a")]),
            site("ucTV", ext: ["uc_token": .string("eyJhbGciA")]),
        ]),
    ]
    var library = SharedCredentials()
    #expect(library.adopt(from: documents, entries: entries))
    #expect(library.items.count == 4)
    #expect(library.item(.quarkCookie)?.value == "__pus=a")
    #expect(library.item(.quarkCookie)?.source == "A")
    #expect(library.item(.ucCookie)?.value == "__pus=ucA")
    #expect(library.item(.ucToken)?.value == "eyJhbGciA")
    #expect(library.item(.baiduCookie)?.value == "BDUSS=a")
    #expect(!library.adopt(from: documents, entries: entries))
}

@Test func applyingReplacesOnlyFieldsTheSourceAlreadyHas() {
    let original = subscription("a.example", sites: [
        site("quark", ext: ["cookie": .string("__pus=old"), "other": .string("keep")]),
        site("unrelated", ext: ["endpoint": .string("https://example.com")]),
    ])
    var library = SharedCredentials()
    library.set(SharedCredential(kind: .quarkCookie, value: "__pus=new", source: "Manual"))

    let applied = library.applying(to: original)
    #expect(applied.changed)
    #expect(applied.subscription.sites[0].raw["ext"]?.object?["cookie"]?.string == "__pus=new")
    #expect(applied.subscription.sites[0].raw["ext"]?.object?["other"]?.string == "keep")
    #expect(applied.subscription.sites[1].raw["ext"]?.object?["cookie"] == nil)
    #expect(applied.subscription.sites[1].raw["ext"]?.object?["endpoint"]?.string == "https://example.com")
    #expect(!library.applying(to: applied.subscription).changed)
}

@Test func aliasesAreReplacedAlongsideTheMainField() {
    let original = subscription("a.example", sites: [
        site("uc", ext: ["uc_cookie": .string("old"), "ucCookie": .string("old")]),
    ])
    var library = SharedCredentials()
    library.set(SharedCredential(kind: .ucCookie, value: "new", source: "Manual"))
    let applied = library.applying(to: original)
    #expect(applied.subscription.sites[0].raw["ext"]?.object?["uc_cookie"]?.string == "new")
    #expect(applied.subscription.sites[0].raw["ext"]?.object?["ucCookie"]?.string == "new")
}

@Test func manualCredentialsCanBeSetAndRemoved() {
    var library = SharedCredentials()
    library.set(SharedCredential(kind: .ucToken, value: "eyJhbGci", source: "Manual"))
    library.set(SharedCredential(kind: .ucToken, value: "eyJhbGci2", source: "Manual"))
    #expect(library.items.count == 1)
    #expect(library.item(.ucToken)?.value == "eyJhbGci2")
    library.remove(.ucToken)
    #expect(library.items.isEmpty)
}
