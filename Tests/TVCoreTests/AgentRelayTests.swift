import Foundation
import Testing
@testable import TVCore

// Connect Agents from any network (Docs/agent.md "Other agents").

@MainActor struct AgentRelayTests {
    @Test func theAddressGivesNothingAway() throws {
        let address = AgentRelay.address(for: "key one"), secret = AgentRelay.secret(for: "key one")
        let url = try #require(URL(string: address))
        #expect(url.host() == "yingxia-agents.getmegaportal.com" && url.lastPathComponent == "mcp")
        #expect(url.pathComponents[1].count == 22 && secret.count == 43)
        #expect(address == AgentRelay.address(for: "key one") && address != AgentRelay.address(for: "key two"))
        #expect(!address.contains(secret) && !secret.contains("key"))
        // The app's requests to it are signed.
        #expect(ServerPass.isOurs(url))
    }

    /// The Sources page leaves a copied prompt's address and Yingxia's own pages alone, and still takes a subscription's
    /// (fd35ffdc7592, 82133bd4d0ce).
    @Test func anAgentAddressIsNotASource() throws {
        for address in [AgentRelay.address(for: "key"), "https://two-words.trycloudflare.com/mcp", AgentServerAddresses.url("192.168.1.5")] {
            #expect(AgentServerAddresses.isAgentAddress(try #require(URL(string: address))))
        }
        for address in ["https://example.com/tv.json", "https://example.com/mcp/tv.json", "https://example.com"] {
            #expect(!AgentServerAddresses.isAgentAddress(try #require(URL(string: address))))
            #expect(!AppLink.isOwnPage(try #require(URL(string: address))))
        }
        for page in [WatchRoom.link("K7PQ2M9X"), Audience.shareURL(recommendation: "abc"), try #require(URL(string: "https://yingxia.getmegaportal.com/altstore.json")),
                     try #require(URL(string: "https://download.getmegaportal.com/yingxia/1.8.72/Yingxia-1.8.72-ios.ipa"))] {
            #expect(AppLink.isOwnPage(page))
        }
    }

    #if os(macOS)
    #endif
}
