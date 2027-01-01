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

@Test func diagnosticClearDeletesKeptLogsAndKeepsNewOnes() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let logger = Diagnostics(directory: root, fileLimit: 16_384, fileCount: 3)
    for index in 0..<40 { logger.record(.info, "test", "before-\(index) " + String(repeating: "x", count: 900)) }
    _ = await logger.snapshot()
    _ = try await logger.export()
    try await logger.clear()
    let cleared = await logger.snapshot()
    #expect(cleared.entries.isEmpty)
    #expect(cleared.dropped == 0)
    #expect(try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).isEmpty)
    logger.record(.error, "test", "after-clear")
    let snapshot = await logger.snapshot()
    #expect(snapshot.entries.map(\.message) == ["after-clear"])
    let exported = String(decoding: try Data(contentsOf: await logger.export()), as: UTF8.self)
    #expect(exported.contains("after-clear"))
    #expect(!exported.contains("before-"))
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
    logger.record(.error, "test", "https://user:pass@example.com/path?token=sensitive\nAuthorization: Bearer abc\nCookie: session=xyz\nplugin printed Bearer abcdef123456\nBDUSS=baidu-secret; STOKEN=stoken-secret\nSESSDATA=bili-secret\n__pus=quark-secret\nsecret_key=key-secret\npasswd=pw-secret\nsession=job-1 host=example.com")
    logger.record(.info, "test", "second")
    for _ in 0..<100 { logger.record(.debug, "noise", "discard") }
    let snapshot = await logger.snapshot()
    #expect(snapshot.dropped == 100)
    let data = try Data(contentsOf: await logger.export())
    let output = try data.split(separator: 10).map { try JSONDecoder().decode(LogEntry.self, from: Data($0)).message }.joined(separator: "\n")
    for secret in ["user:pass", "sensitive", "Bearer abc", "session=xyz", "abcdef123456", "baidu-secret", "stoken-secret",
                   "bili-secret", "quark-secret", "key-secret", "pw-secret"] { #expect(!output.contains(secret)) }
    #expect(output.contains("example.com/path"))
    // A plugin context line's job id is not a credential, and the line after it stays readable.
    #expect(output.contains("session=job-1 host=example.com"))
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

#endif
