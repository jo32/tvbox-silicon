import Foundation
import Testing
@testable import TVCore

@Test func aServerWhoseStreamWasRepackagedIsRememberedUntilOneCannotBe() throws {
    let host = UUID().uuidString.lowercased() + ".test"
    let first = try #require(URL(string: "https://\(host)/m3u8/1")), second = try #require(URL(string: "https://\(host)/m3u8/2"))
    #expect(!RepackagedServers.contains(second))
    RepackagedServers.note(first)
    #expect(RepackagedServers.contains(second))
    #expect(!RepackagedServers.contains(try #require(URL(string: "https://\(host):8080/m3u8/2"))))
    RepackagedServers.forget(second)
    #expect(!RepackagedServers.contains(first))
}

@Test func serversInsideTheAppAreNotRemembered() throws {
    let url = try #require(URL(string: "http://127.0.0.1:50123/a.m3u8"))
    RepackagedServers.note(url)
    #expect(!RepackagedServers.contains(url))
}
