import Foundation
import Testing
@testable import TVCore

@Test func diagnosticRotationAndExportRemainBounded() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let logger = Diagnostics(directory: root, fileLimit: 16_384, fileCount: 3)
    for batch in 0..<8 {
        for index in 0..<30 { logger.record(.info, "test", "\(batch)-\(index) " + String(repeating: "x", count: 1800)) }
        _ = await logger.snapshot()
    }
    let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    #expect(files.count == 3)
    for file in files {
        let data = try Data(contentsOf: file)
        #expect(data.count <= 16_384)
        for line in data.split(separator: 10) { _ = try JSONDecoder().decode(LogEntry.self, from: Data(line)) }
    }
    let exported = try Data(contentsOf: await logger.export())
    #expect(exported.count <= 3 * 16_384)
    #expect(String(decoding: exported, as: UTF8.self).contains("7-29"))
}

@Test func diagnosticWritersSharingAFileKeepEveryLine() async throws {
    // The app, a second instance and TVBoxProbe all log to the same directory.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = Diagnostics(directory: root), second = Diagnostics(directory: root)
    for index in 0..<20 {
        first.record(.info, "test", "first-\(index) " + String(repeating: "a", count: 200 - index * 5))
        _ = await first.snapshot()
        second.record(.info, "test", "second-\(index)")
        _ = await second.snapshot()
    }
    let data = try Data(contentsOf: root.appendingPathComponent("runtime-0.jsonl"))
    let entries = try data.split(separator: 10).map { try JSONDecoder().decode(LogEntry.self, from: Data($0)) }
    #expect(entries.count == 40)
}

@Test func diagnosticOverloadAndRedaction() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let logger = Diagnostics(directory: root, capacity: 2)
    logger.record(.error, "test", "https://user:pass@example.com/path?token=sensitive\nAuthorization: Bearer abc\nCookie: session=xyz")
    logger.record(.info, "test", "second")
    for _ in 0..<100 { logger.record(.debug, "noise", "discard") }
    let snapshot = await logger.snapshot()
    #expect(snapshot.dropped == 100)
    let data = try Data(contentsOf: await logger.export())
    let output = try data.split(separator: 10).map { try JSONDecoder().decode(LogEntry.self, from: Data($0)).message }.joined(separator: "\n")
    for secret in ["user:pass", "sensitive", "Bearer abc", "session=xyz"] { #expect(!output.contains(secret)) }
    #expect(output.contains("example.com/path"))
}

@Test func scriptSyntaxErrorsStayReadableAfterRedaction() {
    let message = "source=咕咕 code=script_error SyntaxError: unexpected token: '<' at line 1"
    #expect(Diagnostics.redact(message) == message)
    for secret in ["token: abc123", "x-token=abc123", #""token": "abc123""#, "access token: abc123", "Token= abc123",
                   "openAppId=1, openAppSecret=abc123", "verify() - e189AccessToken=abc123", "session-cookie: abc123"] {
        #expect(!Diagnostics.redact(secret).contains("abc123"))
    }
}

@Test func diagnosticFileFailureDoesNotLoseViewerOrThrowToProducer() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data().write(to: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let logger = Diagnostics(directory: root.appendingPathComponent("invalid"))
    logger.record(.error, "test", "still visible")
    let snapshot = await logger.snapshot()
    #expect(snapshot.fileError != nil)
    #expect(snapshot.entries.first?.message == "still visible")
}

@Test func concurrentDiagnosticProducers() async {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let logger = Diagnostics(directory: root, capacity: 512)
    await withTaskGroup(of: Void.self) { group in
        for producer in 0..<8 {
            group.addTask { for index in 0..<50 { logger.record(.info, "concurrent", "\(producer):\(index)") } }
        }
    }
    let snapshot = await logger.snapshot()
    #expect(snapshot.entries.count == 400)
    #expect(snapshot.dropped == 0)
    #expect(Set(snapshot.entries.map(\.id)).count == 400)
}

@Test func pluginOutputReassemblesSecretsAcrossPipeReads() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let logger = Diagnostics(directory: root)
    let output = DiagnosticOutput(context: "session=test", logger: logger)
    output.accept(Data("Authorization: Bear".utf8))
    output.accept(Data("er secret\nhttps://example.com/?tok".utf8))
    output.accept(Data("en=private\nlast line".utf8), end: true)
    let snapshot = await logger.snapshot()
    #expect(snapshot.entries.count == 3)
    #expect(!snapshot.entries.map(\.message).joined().contains("secret"))
    #expect(!snapshot.entries.map(\.message).joined().contains("private"))
    #expect(snapshot.entries.last?.message.contains("last line") == true)
}

@Test func pluginStackTracesKeepTheirFirstFrames() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let logger = Diagnostics(directory: root)
    let output = DiagnosticOutput(context: "host=test", logger: logger)
    var text = "java.net.ConnectException: Failed to connect\n"
    for index in 0..<20 { text += "\tat okhttp3.Frame.call\(index)(Frame.kt:1)\n" }
    text += "Caused by: java.net.ConnectException: Connection refused\n\tat sun.nio.ch.Net.pollConnect(Native Method)\n\t... 62 more\nHTTP_RESULT 200\n"
    output.accept(Data(text.utf8), end: true)
    let messages = await logger.snapshot().entries.map(\.message)
    #expect(messages.count == 1 + DiagnosticOutput.framesKept + 1 + 1 + 2 + 1)
    #expect(messages.contains("host=test \t... 14 more frames not logged"))
    #expect(messages.contains { $0.contains("Frame.call5(") })
    #expect(!messages.contains { $0.contains("Frame.call6(") })
    #expect(messages.contains { $0.contains("... 62 more") })
    #expect(messages.last == "host=test HTTP_RESULT 200")
}

@Test func diagnosticOverloadPreservesErrors() async {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let logger = Diagnostics(directory: root, capacity: 2)
    logger.record(.debug, "test", "noise")
    logger.record(.info, "test", "noise")
    logger.record(.error, "test", "critical failure")
    let snapshot = await logger.snapshot()
    #expect(snapshot.dropped == 1)
    #expect(snapshot.entries.contains { $0.message == "critical failure" })
}

#if os(macOS)
@Test func pluginOutputFloodDoesNotBlockProcessExit() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let job = root.appendingPathComponent("job")
    try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("node")
    try Data("""
    #!/bin/sh
    i=0
    while [ "$i" -lt 5000 ]; do
      printf 'diagnostic flood line %s abcdefghijklmnopqrstuvwxyz0123456789\\n' "$i"
      i=$((i + 1))
    done
    exit 7
    """.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let process = try LocalJarProcess(host: root, job: job, request: job.appendingPathComponent("request.json"), cacheRoot: root, profile: root.appendingPathComponent("profile"), context: "test flood", timeout: 5, runtime: .javascript)
    do {
        _ = try await process.request([:], trace: "flood")
        Issue.record("Expected plugin exit error")
    } catch {
        #expect(error.localizedDescription.contains("stopped unexpectedly"))
    }
    #expect(!process.isRunning)
}

/// A CatPawOpen bundle answers its sources side by side (Global Search's Node lane): five calls that each take a second
/// come back together, not in five seconds, and a call that never comes back times out alone while the bundle goes on.
@Test func bundleCallsAreAwaitedSideBySide() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let job = root.appendingPathComponent("job")
    try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("node")
    try Data("""
    #!/bin/sh
    mkdir -p responses
    echo '{"ready":true}' > ready.json
    # The first five calls are answered only once all five are in: sent one after another, they would never be.
    count=0; held=""
    while IFS= read -r line; do
      id=$(printf '%s' "$line" | sed 's/.*"id":"\\([^"]*\\)".*/\\1/')
      case "$line" in *never*) continue;; esac
      count=$((count + 1)); held="$held $id"
      [ "$count" -lt 5 ] && continue
      for id in $held; do
        printf '{"result":"%s"}' "$id" > "responses/$id.tmp"; mv "responses/$id.tmp" "responses/$id.json"
      done
      held=""
    done
    """.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let process = try LocalJarProcess(host: root, job: job, request: job.appendingPathComponent("request.json"), cacheRoot: root, profile: root.appendingPathComponent("profile"), context: "test bundle", timeout: 5, runtime: .javascript, concurrent: true)
    defer { process.stop() }
    try await withThrowingTaskGroup(of: String?.self) { group in
        for n in 0..<5 { group.addTask { try await process.request(["wd": "q\(n)"], trace: "t\(n)")["result"]?.string } }
        for try await answer in group { #expect(answer?.isEmpty == false) }
    }
    // The bundle keeps answering its other calls while one waits on a site that never answers.
    let lost = Task { try await process.request(["wd": "never"], trace: "never") }
    for n in 0..<4 { _ = try await process.request(["wd": "more\(n)"], trace: "more\(n)") }
    do { _ = try await lost.value; Issue.record("Expected a timeout") }
    catch { #expect(error.localizedDescription.contains("timed out")) }
    #expect(process.isRunning)
    #expect(try await process.request(["wd": "after"], trace: "after")["result"]?.string?.isEmpty == false)
}
#endif
