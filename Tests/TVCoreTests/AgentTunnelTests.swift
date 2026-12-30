import Foundation
import Testing
@testable import TVCore

// Connect Agents through a Cloudflare Quick Tunnel (Docs/agent.md "Other agents").

@MainActor struct AgentTunnelTests {
    private func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).compactMap { UInt8(hex.dropFirst($0).prefix(2), radix: 16) }
    }

    /// RFC 7541, C.4: Huffman codes, and a second block that refers to the first.
    @Test func readsCompressedHeaders() throws {
        var decoder = HPACKDecoder()
        let one = decoder.decode(bytes("828684418cf1e3c2e5f23a6ba0ab90f4ff")), first = try #require(one)
        #expect(first.map(\.0) == [":method", ":scheme", ":path", ":authority"])
        #expect(first.map(\.1) == ["GET", "http", "/", "www.example.com"])
        let two = decoder.decode(bytes("828684be5886a8eb10649cbf")), second = try #require(two)
        #expect(second.last?.0 == "cache-control" && second.last?.1 == "no-cache" && second[3].1 == "www.example.com")
        let tooLong = decoder.decode([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), cutShort = decoder.decode([0x40, 0x7F])
        #expect(tooLong == nil && cutShort == nil)
    }

    @Test func messagesKeepTheirShape() throws {
        let sent = Capnp.record([7, 9], [.record([1 << 32], [.text("where"), .null]), .texts(["a", "b"])]).message
        #expect(sent.count % 8 == 0)
        #expect(try CapnpMessage.next(in: Array(sent.dropLast())) == nil)
        let (message, size) = try #require(try CapnpMessage.next(in: sent + [1, 2, 3]))
        #expect(size == sent.count)
        let root = try #require(message.record(0, 0))
        #expect(root.word(0) == 7 && root.word(1) == 9 && root.word(2) == 0)
        #expect(root.record(0)?.word(0) == 1 << 32 && root.record(0)?.text(0) == "where" && root.record(0)?.text(1) == nil)
        #expect(root.record(5) == nil)
        #expect(throws: (any Error).self) { try CapnpMessage.next(in: [UInt8](repeating: 0xFF, count: 16)) }
    }

    @Test func givesAnAddressUpOnlyWhenItIsGone() {
        let start = Date()
        func run(_ answers: [Bool?], every seconds: Double, wasThere: Bool) -> [AgentTunnelHealth.Verdict] {
            var health = AgentTunnelHealth()
            return answers.enumerated().map { health.take($1, wasThere: wasThere, made: start, now: start.addingTimeInterval(Double($0) * seconds)) }
        }
        // One miss is nothing; one that worked is given up after two minutes.
        #expect(run([true, false, true, false, false], every: 10, wasThere: true) == [.fine, .unsure, .fine, .unsure, .lost])
        let dead = run(Array(repeating: false, count: 14), every: 10, wasThere: true)
        #expect(dead.firstIndex(of: .gone) == 12)
        // A few quick misses don't do it, nor does having no network.
        #expect(!run(Array(repeating: false, count: 30), every: 3, wasThere: true).contains(.gone))
        #expect(run(Array(repeating: nil, count: 500), every: 10, wasThere: true).allSatisfy { $0 == .unsure })
        // A new one can take 20 minutes.
        #expect(run(Array(repeating: false, count: 300), every: 10, wasThere: false).firstIndex(of: .gone) == 240)
    }

    #if os(macOS)

    #endif
}
