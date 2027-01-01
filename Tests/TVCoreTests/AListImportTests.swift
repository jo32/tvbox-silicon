import Foundation
import Testing
@testable import TVCore

/// An imported AList address carrying its account (`user:pass@host`) keeps the account in the fields
/// that stay on this device: `address` is what iCloud sync carries, and must never hold a password.
@Test func anImportedAListAddressKeepsItsAccountOutOfTheAddress() throws {
    let list = #"[{"name":"NAS","server":"https://me:s%40cret@nas.example:5244/files"}]"#
    let server = try #require(AListServer.list(from: Data(list.utf8))?.first)
    #expect(server.address == "https://nas.example:5244")
    #expect(server.username == "me")
    #expect(server.password == "s@cret")
    #expect(server.root == "/files")

    // An explicit login wins over the embedded one; the address is stripped either way.
    let both = #"[{"server":"https://me:embedded@nas.example","login":{"username":"other","password":"given"}}]"#
    let preferred = try #require(AListServer.list(from: Data(both.utf8))?.first)
    #expect(preferred.address == "https://nas.example")
    #expect(preferred.username == "other")
    #expect(preferred.password == "given")

    // A server saved before imports stripped it syncs without the embedded password too.
    let saved = AListServer(name: "NAS", address: "https://me:s3cret@nas.example:5244")
    let synced = AListServers.SyncedAListServer(saved)
    #expect(synced.address == "https://nas.example:5244")
    #expect(synced.username == "me")
}
