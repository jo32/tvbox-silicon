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

    @Test func readsWhatItWrites() throws {
        var decoder = HPACKDecoder()
        let long = String(repeating: "映匣", count: 700)
        let decoded = decoder.decode(HPACKDecoder.encode([(":status", "200"), ("x-long", long), ("x-none", "")])), read = try #require(decoded)
        #expect(read.map(\.0) == [":status", "x-long", "x-none"] && read.map(\.1) == ["200", long, ""])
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

    /// Others can get certificates from the same authority, so the name counts.
    @Test func findsACertificatesNames() {
        func part(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] { [tag, UInt8(body.count)] + body }
        let names = part(0x30, part(0x82, Array("*.cftunnel.com".utf8)) + part(0x87, [1, 2, 3, 4]) + part(0x82, Array("cftunnel.com".utf8)))
        let mark: [UInt8] = [0x30, 40, 6, 3, 0x55, 0x1D, 0x11]
        #expect(AgentTunnelTrust.names(in: mark + part(4, names)) == ["*.cftunnel.com", "cftunnel.com"])
        #expect(AgentTunnelTrust.names(in: mark + part(1, [0xFF]) + part(4, names)).count == 2)
        #expect(AgentTunnelTrust.names(in: mark + part(4, names).dropLast(6)).isEmpty && AgentTunnelTrust.names(in: [6, 3]).isEmpty)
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
    /// Cloudflare turns a network away for longer the more it asks.
    @Test func waitsAsLongAsCloudflareSays() async throws {
        var asked = 0
        let tunnel = AgentTunnel(kept: nil, save: { _ in }, ask: {
            asked += 1
            throw AgentTunnelLink.Refusal(why: "429", mayRetry: true, after: 3000)
        }) { _ in AgentHTTPReply(status: 401) }
        func rests() -> Bool { if case .resting(let until) = tunnel.step { until.timeIntervalSinceNow > 2900 } else { false } }
        // Nor does turning it off and on ask again.
        for _ in 0..<2 {
            tunnel.start()
            for _ in 0..<50 where !rests() { try await Task.sleep(for: .milliseconds(20)) }
            #expect(rests() && asked == 1 && tunnel.state == .connecting && tunnel.address == nil)
            try await Task.sleep(for: .seconds(3))
            #expect(asked == 1)
            tunnel.stop()
        }
    }

    /// With the tunnel in YINGXIA_TUNNEL, which has to be alive. Takes over two minutes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["YINGXIA_TUNNEL"] != nil), .serialized, arguments: [true, false])
    func aDeadTunnelIsReplaced(isRefused: Bool) async throws {
        let file = URL(filePath: try #require(ProcessInfo.processInfo.environment["YINGXIA_TUNNEL"]))
        var alive = try JSONDecoder().decode(AgentTunnel.Pass.self, from: Data(contentsOf: file))
        // As Cloudflare gives it.
        alive.made = nil; alive.wasThere = nil; alive.wasUsed = nil; alive.isReplacement = nil; alive.isGone = nil
        let given = alive
        var pass = alive
        pass.made = Date(); pass.wasThere = true; pass.wasUsed = true
        // Cloudflare doesn't know the tunnel; or takes it, though its address is in no DNS.
        if isRefused { pass.id = UUID().uuidString } else { pass.hostname = "yingxia-\(UUID().uuidString.lowercased()).trycloudflare.com" }
        var asked = 0
        let tunnel = AgentTunnel(kept: try JSONEncoder().encode(pass), save: { _ in }, ask: { asked += 1; return given }) { _ in
            AgentHTTPReply(status: 401, headers: ["WWW-Authenticate": "Bearer"])
        }
        tunnel.start()
        defer { tunnel.stop() }
        let start = Date()
        for _ in 0..<2400 where tunnel.state != .connected { try await Task.sleep(for: .milliseconds(100)) }
        #expect(tunnel.state == .connected, "\(String(describing: tunnel.step))")
        #expect(asked == 1)
        #expect(tunnel.isNew)
        #expect(tunnel.address?.contains(given.hostname) == true)
        print("replaced", isRefused, Int(-start.timeIntervalSinceNow), "s")
    }

    /// Through Cloudflare: YINGXIA_TUNNEL=<file>, which keeps the tunnel, as a new one can take 20 minutes to work.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["YINGXIA_TUNNEL"] != nil))
    func theScriptReachesTheAppThroughCloudflare() async throws {
        let kept = URL(filePath: try #require(ProcessInfo.processInfo.environment["YINGXIA_TUNNEL"])), key = AgentServer.newKey()
        let server = AgentServer(key: key, version: "1.0", guide: "guide", tools: {
            [AgentToolSpec(name: "app_state", description: "What is on screen", parameters: ["type": "object", "properties": [:]], effect: .read)]
        }, call: { name, arguments in .init("\(name) \(JSONValue.object(arguments).jsonText)") })
        let tunnel = AgentTunnel(kept: try? Data(contentsOf: kept), save: { try? ($0 ?? Data()).write(to: kept) }) { await server.reply(to: $0, isPrivate: true) }
        tunnel.start()
        defer { tunnel.stop() }
        for _ in 0..<15_000 where tunnel.state != .connected { try await Task.sleep(for: .milliseconds(100)) }
        #expect(tunnel.state == .connected && tunnel.step == nil)
        let address = try #require(tunnel.address)

        let file = FileManager.default.temporaryDirectory.appending(path: "yingxia-\(UUID().uuidString).py")
        try #require(ScriptAssets.bundled("assets://agent/yingxia.py")).write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process(), out = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/python3")
        process.arguments = [file.path, "call", "app_state", #"{"q":"庆余年"}"#]
        process.environment = ["YINGXIA_KEY": key, "YINGXIA_HOSTS": "127.0.0.1 " + address, "YINGXIA_PORT": "9", "YINGXIA_CABLE": "no"]
        process.standardOutput = out; process.standardError = out
        try process.run()
        let said = await Task.detached { String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }.value
        #expect(said.contains(#"app_state {"q":"庆余年"}"#), "\(said)")

        // As an MCP client that connects to the address itself.
        func post(_ given: String) async throws -> Int? {
            var request = URLRequest(url: try #require(URL(string: address)))
            request.httpMethod = "POST"
            request.setValue("Bearer " + given, forHTTPHeaderField: "Authorization")
            request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
            return (try await URLSession.shared.data(for: request).1 as? HTTPURLResponse)?.statusCode
        }
        #expect(try await post(key) == 200 && tunnel.isUsed)
        #expect(try await post("wrong") == 401)
    }
    #endif
}
