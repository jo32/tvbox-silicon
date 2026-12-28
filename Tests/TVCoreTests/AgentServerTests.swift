import CryptoKit
import Foundation
import Network
import Testing
@testable import TVCore

// Connect Agents (Docs/agent.md "Other agents"): who gets in, what MCP answers, and the script of the prompt
// against a real server.

@MainActor private func makeServer(call: @escaping (String, [String: JSONValue]) async -> AgentServer.Answer = { name, arguments in .init("\(name) \(JSONValue.object(arguments).jsonText)") }) -> AgentServer {
    AgentServer(key: "test-key", version: "1.0", guide: "guide", tools: {
        [AgentToolSpec(name: "app_state", description: "What is on screen", parameters: ["type": "object", "properties": [:]], effect: .read),
         AgentToolSpec(name: "history_clear", description: "Clears", parameters: ["type": "object", "properties": [:]], effect: .destructive)]
    }, call: call)
}

private func post(_ body: String, _ headers: [String: String] = ["authorization": "Bearer test-key"]) -> AgentHTTPRequest {
    AgentHTTPRequest(method: "POST", path: "/mcp", headers: headers, body: Data(body.utf8))
}
private func read(_ reply: AgentHTTPReply) -> [String: JSONValue] { JSONValue.parse(String(decoding: reply.body, as: UTF8.self))?.object ?? [:] }
private let list = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
private func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
private func mark(_ words: String) -> String { hex(HMAC<SHA256>.authenticationCode(for: Data(words.utf8), using: SymmetricKey(data: Data("test-key".utf8)))) }

@MainActor struct AgentServerTests {
    @Test func onlyPrivateNetworksComeIn() {
        func peer(_ host: String) -> NWEndpoint { .hostPort(host: NWEndpoint.Host(host), port: 1) }
        for host in ["127.0.0.1", "100.100.3.4", "::1", "fd7a:115c:a1e0::5", "::ffff:100.64.0.1"] {
            #expect(AgentServer.mayEnter(peer(host)) && AgentServer.isPrivate(peer(host)), "\(host)")
        }
        for host in ["192.168.1.5", "10.0.0.2", "172.20.1.1", "fe80::1", "fd00::1"] {
            #expect(AgentServer.mayEnter(peer(host)) && !AgentServer.isPrivate(peer(host)), "\(host)")
        }
        for host in ["8.8.8.8", "100.128.0.1", "100.63.0.1", "2001:db8::1"] { #expect(!AgentServer.mayEnter(peer(host)), "\(host)") }
    }

    @Test func theKeyIsNotTakenOverWiFiUnlessAllowed() async {
        let server = makeServer()
        #expect(await server.reply(to: post(list), isPrivate: true).status == 200)
        #expect(await server.reply(to: post(list), isPrivate: false).status == 401)
        server.takesKeyOnWiFi = true
        #expect(await server.reply(to: post(list), isPrivate: false).status == 200)
        #expect(await server.reply(to: post(list, ["authorization": "Bearer wrong"]), isPrivate: true).status == 401)
        #expect(await server.reply(to: post(list, [:]), isPrivate: true).status == 401)
        // A web page, even with the key.
        #expect(await server.reply(to: post(list, ["authorization": "Bearer test-key", "origin": "http://evil.example"]), isPrivate: true).status == 403)
        server.key = ""
        #expect(await server.reply(to: post(list, ["authorization": "Bearer "]), isPrivate: true).status == 401)
    }

    @Test func aSignatureIsGoodForOneRequest() async throws {
        let server = makeServer()
        func word() async throws -> String {
            let header = try #require(await server.reply(to: post("", ["authorization": "Signed"]), isPrivate: false).headers["WWW-Authenticate"])
            return String(header.dropFirst("Signed ".count))
        }
        let total = hex(SHA256.hash(data: Data(list.utf8))), first = try await word()
        let signed = ["authorization": "Signed \(first).\(total).\(mark("ask \(first) \(total)"))"]
        let reply = await server.reply(to: post(list, signed), isPrivate: false)
        #expect(reply.status == 200)
        #expect(reply.headers["X-Signed"] == mark("reply \(first) \(hex(SHA256.hash(data: reply.body)))"))
        #expect(await server.reply(to: post(list, signed), isPrivate: false).status == 401, "repeated")
        let second = try await word()
        #expect(await server.reply(to: post(list + " ", ["authorization": "Signed \(second).\(total).\(mark("ask \(second) \(total)"))"]), isPrivate: false).status == 401, "another body")
        #expect(await server.reply(to: post(list, ["authorization": "Signed made-up.\(total).\(mark("ask made-up \(total)"))"]), isPrivate: false).status == 401, "a word it never gave")
    }

    @Test func itSpeaksMCP() async throws {
        let server = makeServer()
        let hello = read(await server.reply(to: post(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#), isPrivate: true))
        #expect(hello["result"]?.object?["protocolVersion"] == "2025-06-18")
        #expect(hello["result"]?.object?["instructions"] == "guide")
        #expect(await server.reply(to: post(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#), isPrivate: true).status == 202)
        let tools = try #require(read(await server.reply(to: post(list), isPrivate: true))["result"]?.object?["tools"]?.array)
        #expect(tools.count == 2)
        #expect(tools[0].object?["annotations"]?.object?["readOnlyHint"] == true)
        #expect(tools[1].object?["annotations"]?.object?["destructiveHint"] == true)
        let said = read(await server.reply(to: post(#"{"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"app_state","arguments":{"x":1}}}"#), isPrivate: true))
        #expect(said["id"] == "a")
        #expect(said["result"]?.object?["content"]?.array?.first?.object?["text"] == #"app_state {"x":1}"#)
        #expect(read(await server.reply(to: post(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"nope"}}"#), isPrivate: true))["error"]?.object?["code"] == -32602)
        #expect(await server.reply(to: post("[]"), isPrivate: true).status == 400)
        #expect(await server.reply(to: AgentHTTPRequest(method: "GET", path: "/mcp", headers: ["authorization": "Bearer test-key"]), isPrivate: true).status == 405)
        #expect(await server.reply(to: AgentHTTPRequest(method: "GET", path: "/connect"), isPrivate: true).status == 404, "no page unless the app has one")
    }

    @Test func callsWaitForEachOther() async {
        var running = 0, most = 0
        let server = makeServer { _, _ in
            running += 1; most = max(most, running)
            try? await Task.sleep(for: .milliseconds(20))
            running -= 1
            return .init("ok")
        }
        let call = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"app_state"}}"#
        async let one = server.reply(to: post(call), isPrivate: true)
        async let two = server.reply(to: post(call), isPrivate: true)
        async let three = server.reply(to: post(call), isPrivate: true)
        #expect(await [one.status, two.status, three.status] == [200, 200, 200])
        #expect(most == 1)
    }

    /// Coming back to the app and New Key both close it and open it again on the same port.
    @Test func itOpensAgainRightAfterClosing() async throws {
        func ready(_ server: AgentServer) async throws -> UInt16? {
            for _ in 0..<200 {
                if case .ready(let port) = server.state { return port }
                try await Task.sleep(for: .milliseconds(20))
            }
            return nil
        }
        let server = makeServer()
        server.start(port: 0)
        let port = try #require(try await ready(server))
        for _ in 0..<5 {
            server.stop()
            server.start(port: port)
            #expect(try await ready(server) == port, "\(server.state)")
        }
        server.stop(); server.start(port: port); server.stop()
        try await Task.sleep(for: .milliseconds(200))
        #expect(server.state == .off, "stopped while it waited for the port")
    }

    @Test func cardsStayOut() {
        let result = AgentCard.attach([AgentCard(id: "v", title: "T", play: [:])], to: ["found": 1])
        #expect(AgentServer.Answer(result: result).text == #"{"found":1}"#)
    }

    @Test func addressesAreSorted() {
        let found = AgentServerAddresses.sort([("lo0", "127.0.0.1"), ("utun3", "10.8.0.2"), ("bridge100", "172.20.10.1"), ("en5", "169.254.3.3"),
                                               ("en1", "192.168.1.9"), ("utun4", "100.90.1.2"), ("en0", "192.168.1.8"), ("pdp_ip0", "100.70.0.1")])
        #expect(found == AgentServerAddresses(tailnet: "100.90.1.2", local: ["192.168.1.8", "192.168.1.9", "172.20.10.1"]))
    }

    @Test func thePromptIsFilledInAndThePageHoldsNoKey() {
        let prompt = AgentServerPrompt.text(device: "iPhone", key: "secret-key", hosts: ["192.168.1.8", "100.90.1.2"], cable: true)
        #expect(prompt.contains(#""YINGXIA_KEY", "secret-key""#) && prompt.contains(#""192.168.1.8 100.90.1.2""#) && prompt.contains("on my iPhone"))
        #expect(!prompt.contains("{{"))
        let page = AgentServerPrompt.page(device: "Apple TV")
        #expect(page.contains("on my Apple TV") && page.contains("{{key}}") && !page.contains("{{title}}") && !page.contains("{{prompt}}"))
        #expect(page.components(separatedBy: "</script>").count == 2)
    }

    #if os(macOS)
    @Test func theScriptReachesARealServer() async throws {
        let server = makeServer { name, arguments in name == "history_clear" ? .init("The person said no", isError: true) : .init("\(name) \(JSONValue.object(arguments).jsonText)") }
        server.start(port: 0)
        defer { server.stop() }
        var port: UInt16?
        for _ in 0..<200 where port == nil {
            if case .ready(let at) = server.state { port = at } else { try await Task.sleep(for: .milliseconds(20)) }
        }
        let ready = try #require(port)
        let file = FileManager.default.temporaryDirectory.appending(path: "yingxia-\(UUID().uuidString).py")
        try #require(ScriptAssets.bundled("assets://agent/yingxia.py")).write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        func run(_ arguments: [String], key: String = "test-key", input: String = "") async throws -> (code: Int32, out: String) {
            let process = Process(), out = Pipe(), into = Pipe()
            process.executableURL = URL(filePath: "/usr/bin/python3")
            process.arguments = [file.path] + arguments
            process.environment = ["YINGXIA_KEY": key, "YINGXIA_HOSTS": "127.0.0.1", "YINGXIA_PORT": "\(ready)", "YINGXIA_CABLE": "no"]
            process.standardOutput = out; process.standardError = out; process.standardInput = into
            try process.run()
            into.fileHandleForWriting.write(Data(input.utf8))
            try into.fileHandleForWriting.close()
            // Off the main actor, where the server answers.
            return await Task.detached {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return (process.terminationStatus, String(decoding: data, as: UTF8.self))
            }.value
        }
        let tools = try await run([])
        #expect(tools.code == 0 && tools.out.contains("app_state: What is on screen"), "\(tools.out)")
        let said = try await run(["call", "app_state", #"{"q":"庆余年"}"#])
        #expect(said.code == 0 && said.out.contains(#"app_state {"q":"庆余年"}"#), "\(said.out)")
        let refused = try await run(["call", "history_clear"])
        #expect(refused.code == 1 && refused.out.contains("said no"), "\(refused.out)")
        let wrong = try await run([], key: "other")
        #expect(wrong.code == 1 && wrong.out.contains("no longer right"), "\(wrong.out)")
        // As an MCP client talks to it.
        let session = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"# + "\n"
            + #"{"jsonrpc":"2.0","method":"notifications/initialized"}"# + "\n" + #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"# + "\n"
        let lines = try await run(["stdio"], input: session).out.split(separator: "\n").compactMap { JSONValue.parse(String($0))?.object }
        #expect(lines.count == 2 && lines.allSatisfy { $0["result"] != nil })
        server.stop()
        let shut = try await run([])
        #expect(shut.code == 1 && shut.out.contains("doesn't answer"), "\(shut.out)")
    }
    #endif
}
