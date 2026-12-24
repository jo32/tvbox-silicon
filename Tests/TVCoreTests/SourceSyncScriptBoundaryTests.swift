import Foundation
import Testing
@testable import TVCore

/// Test the script-ledger helpers without constructing any source library or requesting an address.
@Suite struct SourceSyncScriptBoundaryTests {
    @Test func sourceIdentityUsesOnlyFetchableOriginsBeforeChecksums() throws {
        let web = try #require(URL(string: "https://example.invalid/source.js"))
        let local = URL(fileURLWithPath: "/synthetic/fixture.js")
        #expect(SourceSync.fetchable(web) == web)
        #expect(SourceSync.fetchable(local) == nil)
        #expect(SourceSync.key(origin: web, checksum: "fake-sha", id: "local") == "url:" + web.absoluteString)
        #expect(SourceSync.key(origin: local, checksum: "fake-sha", id: "local") == "sha:fake-sha")
        #expect(SourceSync.key(origin: nil, checksum: nil, id: "local") == "id:local")
        #expect(SourceSync.localID(for: "id:local") == "local")
        #expect(SourceSync.checksum(in: "sha:fake-sha") == "fake-sha")
        #expect(SourceSync.checksum(in: "url:" + web.absoluteString) == nil)
    }

    @Test func rejectedScriptDoesNotConsumeAnotherScriptsBudget() {
        let first = SourceSync.ScriptFile(checksum: "first", text: "fixture one", compressed: 4)
        let second = SourceSync.ScriptFile(checksum: "second", text: "fixture two", compressed: 6)
        let tooBig = SourceSync.ScriptFile(checksum: "large", text: "fixture large", compressed: 7)
        let binary = SourceSync.ScriptFile(checksum: "binary", text: nil, compressed: .max)
        var used = 0
        #expect(SourceSync.take(first, used: &used, budget: 10) == first.text)
        #expect(used == 4)
        #expect(SourceSync.take(tooBig, used: &used, budget: 10) == nil)
        #expect(SourceSync.take(binary, used: &used, budget: 10) == nil)
        #expect(used == 4)
        #expect(SourceSync.take(second, used: &used, budget: 10) == second.text)
        #expect(used == 10)
        #expect(SourceSync.take(first, used: &used, budget: 10) == nil)
        #expect(used == 10)
    }

    @Test @MainActor func changedScriptInvalidatesTheFileStampAndBinaryStaysOutOfSync() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "source-sync-fixture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "fixture.txt")
        #expect(SourceSync.scriptFile(file) == nil)
        #expect(SourceSync.write("first", to: file))
        let original = try #require(SourceSync.scriptFile(file))
        #expect(original.text == "first")
        #expect(!SourceSync.write("first", to: file))
        #expect(SourceSync.scriptFile(file)?.checksum == original.checksum)

        // Different sizes ensure the cache invalidates without relying on filesystem time resolution.
        #expect(SourceSync.write("second fixture", to: file))
        let changed = try #require(SourceSync.scriptFile(file))
        #expect(changed.text == "second fixture" && changed.checksum != original.checksum)

        try Data([0xFF, 0xFE, 0xFD]).write(to: file, options: .atomic)
        let binary = try #require(SourceSync.scriptFile(file))
        #expect(binary.text == nil && binary.checksum != changed.checksum)
        #expect(binary.compressed == .max)
        var used = 0
        #expect(SourceSync.take(binary, used: &used, budget: 1000) == nil)
        #expect(used == 0)
    }
}
