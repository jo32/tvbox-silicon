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

    /// The Sources page leaves a copied prompt's address alone, and still takes a subscription's (fd35ffdc7592).
    @Test func anAgentAddressIsNotASource() throws {
        for address in [AgentRelay.address(for: "key"), "https://two-words.trycloudflare.com/mcp", AgentServerAddresses.url("192.168.1.5")] {
            #expect(AgentServerAddresses.isAgentAddress(try #require(URL(string: address))))
        }
        for address in ["https://example.com/tv.json", "https://example.com/mcp/tv.json", "https://example.com"] {
            #expect(!AgentServerAddresses.isAgentAddress(try #require(URL(string: address))))
        }
    }

    #if os(macOS)
    /// Against the real Worker: `node Services/agent-relay/test/serve.mjs 8796`, then YINGXIA_RELAY=http://127.0.0.1:8796.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["YINGXIA_RELAY"] != nil))
    func theScriptReachesTheAppThroughTheRelay() async throws {
        let base = try #require(URL(string: ProcessInfo.processInfo.environment["YINGXIA_RELAY"] ?? ""))
        let key = AgentServer.newKey()
        let server = AgentServer(key: key, version: "1.0", guide: "guide", tools: {
            [AgentToolSpec(name: "app_state", description: "What is on screen", parameters: ["type": "object", "properties": [:]], effect: .read)]
        }, call: { name, arguments in .init("\(name) \(JSONValue.object(arguments).jsonText)") })
        let relay = AgentRelay(base: base) { await server.reply(to: $0, isPrivate: true) }
        func wait(for state: AgentRelay.State) async throws {
            for _ in 0..<500 where relay.state != state { try await Task.sleep(for: .milliseconds(20)) }
            #expect(relay.state == state)
        }
        relay.start(key: key, session: "nobodys-session-at-all")
        try await wait(for: .signedOut)
        relay.stop()
        relay.start(key: key, session: "good-session-aaaaaaaa")
        try await wait(for: .connected)

        let file = FileManager.default.temporaryDirectory.appending(path: "yingxia-\(UUID().uuidString).py")
        try #require(ScriptAssets.bundled("assets://agent/yingxia.py")).write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        func run(_ arguments: [String], key: String) async throws -> (code: Int32, out: String) {
            let process = Process(), out = Pipe()
            process.executableURL = URL(filePath: "/usr/bin/python3")
            process.arguments = [file.path] + arguments
            // Nothing listens at the first: the way on another network.
            process.environment = ["YINGXIA_KEY": key, "YINGXIA_HOSTS": "127.0.0.1 " + AgentRelay.address(for: key, base: base), "YINGXIA_PORT": "9", "YINGXIA_CABLE": "no"]
            process.standardOutput = out; process.standardError = out
            try process.run()
            return await Task.detached {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return (process.terminationStatus, String(decoding: data, as: UTF8.self))
            }.value
        }
        let said = try await run(["call", "app_state", #"{"q":"庆余年"}"#], key: key)
        #expect(said.code == 0 && said.out.contains(#"app_state {"q":"庆余年"}"#), "\(said.out)")
        // As an MCP client that connects to the address itself.
        func post(_ given: String) async throws -> (Int, String) {
            var request = URLRequest(url: try #require(URL(string: AgentRelay.address(for: key, base: base))))
            request.httpMethod = "POST"
            request.setValue("Bearer " + given, forHTTPHeaderField: "Authorization")
            request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
            let (data, response) = try await URLSession.shared.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
        }
        let listed = try await post(key)
        #expect(listed.0 == 200 && listed.1.contains("app_state"))
        #expect(try await post("wrong").0 == 401)
        // The app comes back after the relay dropped it, as another device with the key would make it.
        let other = AgentRelay(base: base) { _ in AgentHTTPReply(status: 503) }
        other.start(key: key, session: "good-session-aaaaaaaa")
        for _ in 0..<500 where other.state != .connected { try await Task.sleep(for: .milliseconds(20)) }
        other.stop()
        try await Task.sleep(for: .seconds(3))
        try await wait(for: .connected)
        #expect(try await post(key).0 == 200)
        relay.stop()
        try await Task.sleep(for: .milliseconds(300))
        let shut = try await run([], key: key)
        #expect(shut.code == 1 && shut.out.contains("isn't connected"), "\(shut.out)")
    }
    #endif
}
