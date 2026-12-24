import Foundation
import Testing
@testable import TVCore

@Suite struct LivePluginChatTests {
    @Test func messageTextUsesExplicitTextOrBoundedSegments() {
        let segments: [JSONValue] = [
            .object(["type": .string("text"), "text": .string(" Hello ")]),
            .object(["type": .string("image"), "text": .string("ignored"), "alt": .string("[icon]")]),
            .object(["type": .string("image")]),
            .object(["type": .string("text"), "text": .string(" world ")]),
            .number(42)
        ]
        #expect(LivePluginChat.text(["text": .string("  Direct\n"), "segments": .array(segments)]) == "Direct")
        #expect(LivePluginChat.text(["text": .string(""), "segments": .array(segments)]) == "Hello [icon] world")
        #expect(LivePluginChat.text(["segments": .array(segments)]) == "Hello [icon] world")
        #expect(LivePluginChat.text(["text": .string(" \n ")]) == nil)
        #expect(LivePluginChat.text([:]) == nil)

        let repeated = Array(repeating: JSONValue.object(["text": .string("x")]), count: 33)
        #expect(LivePluginChat.text(["segments": .array(repeated)]) == String(repeating: "x", count: 32))
        let long = String(repeating: "🧩", count: 201)
        #expect(LivePluginChat.text(["text": .string(long)]) == String(long.prefix(200)))
    }

    @Test func colorsAcceptRGBAndRejectInvalidValues() {
        #expect(LivePluginChat.color(.number(0x12AB34)) == 0x12AB34)
        #expect(LivePluginChat.color(.string("#12Ab34")) == 0x12AB34)
        #expect(LivePluginChat.color(.string("255")) == 255)
        #expect(LivePluginChat.color(.number(0xFFFFFF)) == 0xFFFFFF)

        let invalid: [JSONValue?] = [
            nil, .null, .bool(true), .number(0), .number(-1), .number(0x1000000),
            .number(.infinity), .number(.nan), .string("#GGGGGG"), .string("#000000"),
            .string("NaN"), .string("inf"), .string("")
        ]
        for color in invalid { #expect(LivePluginChat.color(color) == 0xFFFFFF) }
    }

    @Test func aClosedConnectionDoesNotDeliverLaterMessages() async {
        let recorder = Messages()
        let connection = PluginChatConnection(plugin: "fixture", id: "test") { recorder.append($0) }
        let first: [String: JSONValue] = ["text": .string("one")]
        let second: [String: JSONValue] = ["text": .string("two"), "color": .number(255)]
        await connection.apply(.string("not a reply object"))
        await connection.apply(.object([
            "messages": .array([.object(first), .null, .string("malformed"), .object(second)]),
            // These go through the hook-reply path only: no socket is opened and no polling is run.
            "writes": .array([.object(["kind": .string("text"), "text": .string("fixture")]),
                              .object(["kind": .string("binary"), "bytesBase64": .string("AQI")]),
                              .object(["kind": .string("binary"), "bytesBase64": .string("!!!")]),
                              .null]),
            "timer": .object(["mode": .string("off")])
        ]))
        #expect(recorder.values == [first, second])
        await connection.close()
        await connection.close()
        await connection.apply(.object(["messages": .array([.object(["text": .string("late")])])]))
        #expect(recorder.values == [first, second])
    }

    @Test(.timeLimit(.minutes(1))) func socketOpenWinsOverLaterCompletion() async throws {
        // Invoke delegate callbacks directly with a suspended task. It is never resumed.
        let session = URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: URL(string: "wss://example.invalid/chat")!)
        defer { session.invalidateAndCancel() }
        let opening = SocketOpening()
        opening.urlSession(session, webSocketTask: task, didOpenWithProtocol: nil)
        opening.urlSession(session, task: task, didCompleteWithError: URLError(.networkConnectionLost))
        try await opening.wait(seconds: 0)
        // A later wait reuses the result rather than installing another continuation.
        try await opening.wait(seconds: 0)
    }

    @Test(.timeLimit(.minutes(1))) func socketFailureWinsOverLaterOpen() async {
        let session = URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: URL(string: "wss://example.invalid/chat")!)
        defer { session.invalidateAndCancel() }
        let opening = SocketOpening()
        opening.urlSession(session, task: task, didCompleteWithError: URLError(.cannotConnectToHost))
        opening.urlSession(session, webSocketTask: task, didOpenWithProtocol: nil)
        await #expect(throws: URLError(.cannotConnectToHost)) { try await opening.wait(seconds: 0) }

        let closed = SocketOpening()
        closed.urlSession(session, task: task, didCompleteWithError: nil)
        await #expect(throws: URLError(.networkConnectionLost)) { try await closed.wait(seconds: 0) }
    }

    @Test(.timeLimit(.minutes(1))) func socketTimeoutCannotBeReplacedByLateOpen() async {
        let opening = SocketOpening()
        await #expect(throws: URLError(.timedOut)) { try await opening.wait(seconds: 0) }

        let session = URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: URL(string: "wss://example.invalid/chat")!)
        defer { session.invalidateAndCancel() }
        opening.urlSession(session, webSocketTask: task, didOpenWithProtocol: nil)
        opening.urlSession(session, task: task, didCompleteWithError: nil)
        await #expect(throws: URLError(.timedOut)) { try await opening.wait(seconds: 0) }
    }

    private final class Messages: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [[String: JSONValue]] = []
        var values: [[String: JSONValue]] { lock.withLock { stored } }
        func append(_ message: [String: JSONValue]) { lock.withLock { stored.append(message) } }
    }
}
