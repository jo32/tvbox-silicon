import Foundation
import Testing
@testable import TVCore

/// A subscription entry cannot reserve a Cloud Files drive's key (`builtin.files.…`): only the app
/// makes such a source, after the merge, so it is the one without provenance.
@Test func aSubscriptionCannotClaimACloudFilesKey() throws {
    let origin = try #require(URL(string: "https://sub.example/config.json"))
    var claimed = Site(key: "builtin.files.quark", name: "Claimed", type: 3, api: "./x.js", raw: [:])
    #expect(claimed.isCloudFiles)
    claimed.provenance = SourceProvenance(origin: origin, spider: nil)
    #expect(!claimed.isCloudFiles)

    let ordinary = Site(key: "ordinary", name: "Ordinary", type: 1, api: "https://api.example/", raw: [:])
    let merged = Subscription(origin: origin, importedAt: Date(), sites: [claimed, ordinary], lives: [], raw: [:])
    let withDrives = merged.withCloudFiles()
    // The claim is gone and no key is offered twice, whatever drives this device has configured.
    #expect(!withDrives.sites.contains { $0.name == "Claimed" })
    #expect(withDrives.sites.contains { $0.key == "ordinary" })
    #expect(Set(withDrives.sites.map(\.key)).count == withDrives.sites.count)
}
