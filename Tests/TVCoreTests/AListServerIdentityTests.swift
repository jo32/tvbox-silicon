import Foundation
import Testing
@testable import TVCore

// Adding a second account on a server already saved must not silently replace the first.
@Test func aSecondAccountOrKindAtOneAddressIsAnotherServer() {
    func server(username: String = "alice", kind: AListServer.Kind? = .alist,
                address: String = "https://nas.example:5244", root: String = "/") -> AListServer {
        AListServer(name: "NAS", address: address, root: root, username: username, kind: kind)
    }
    // The same account added again updates in place; a kind saved before kinds existed is AList.
    #expect(AListServers.isSame(server(), server()))
    #expect(AListServers.isSame(server(kind: nil), server(kind: .alist)))
    // Another account, or another kind at the same address and folder, is kept beside it.
    #expect(!AListServers.isSame(server(), server(username: "bob")))
    #expect(!AListServers.isSame(server(), server(kind: .webdav)))
    #expect(!AListServers.isSame(server(), server(address: "https://other.example:5244")))
    #expect(!AListServers.isSame(server(), server(root: "/dav")))
}
