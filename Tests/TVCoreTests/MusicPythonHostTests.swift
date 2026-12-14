import Foundation
import Testing
@testable import TVCore

@Test func musicPythonHostIsolatesScriptsAndKeepsProfiles() {
    let source = MusicPythonHost.Source(id: "extension/one", script: "first")
    let update = MusicPythonHost.Source(id: "extension/one", script: "second")
    let other = MusicPythonHost.Source(id: "extension/two", script: "first")
    #expect(source.session == MusicPythonHost.Source(id: "extension/one", script: "first").session)
    #expect(source.profile == update.profile)
    #expect(source.profile != other.profile)
    #expect(source.session != update.session)
    #expect(source.session != other.session)
    #expect(source.session.hasPrefix(source.profile + "-"))
    #expect(!source.profile.contains("/"))

    let root = FileManager.default.temporaryDirectory
    let job = root.appendingPathComponent("session")
    let input = source.input(root: root, job: job)
    #expect(input["kind"] == .string("musicdl"))
    #expect(input["source"] == .string("first"))
    #expect(input["script"] == .string(job.appendingPathComponent("plugin.py").path))
    #expect(input["session"] == .string(source.session))
    #expect(input["profile"] == .string(root.appendingPathComponent("Profiles/" + source.profile).path))
    #expect(input["drives"] == nil)
    #expect(input["cloudAccounts"] == nil)
}

@Test func musicPythonHostReturnsUnmodifiedTextOrThrows() throws {
    let answer = #"{ "list": [{"name":"晴天"}] }"#
    #expect(try MusicPythonHost.result(["result": .string(answer)]) == answer)
    #expect(throws: TVError.self) { try MusicPythonHost.result(["result": .number(7)]) }
    #expect(throws: TVError.self) { try MusicPythonHost.result(["result": .string("")]) }
    #expect(throws: TVError.self) { try MusicPythonHost.result(["error": .string("failed"), "result": .string(answer)]) }
    #expect(throws: CancellationError.self) {
        try MusicPythonHost.result(["errorCode": .string("request_cancelled")])
    }
    #expect(throws: MusicProviderError.timeout) {
        try MusicPythonHost.result(["error": .string("expired"), "errorCode": .string("source_timeout")])
    }
}

@Test func musicPythonHostSkipsExpiredOrCancelledRequests() async {
    let host = MusicPythonHost.shared
    await #expect(throws: MusicProviderError.timeout) {
        try await host.request(id: "expired", script: "", function: "search", argument: "{}", seconds: 0)
    }
    let call = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await host.request(id: "cancelled", script: "", function: "describe", argument: "{}", seconds: 10)
    }
    await #expect(throws: CancellationError.self) { try await call.value }
}
