import Foundation
import Testing
@testable import TVCore

/// No loopback listener or media request: inspect the saved plan and read synthetic local bytes only.
@Suite struct DownloadStreamingBoundaryTests {
    private func withPlan(_ plan: TransferPlan, _ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "stream-boundary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try JSONEncoder().encode(plan).write(to: folder.appending(path: "plan.json"))
        try await body(folder)
    }

    @Test func directPendingFileRequestsRespectPlanEligibility() async throws {
        let whole = TransferPlan.RemoteFile(urls: [], name: "media.part", length: 100, ranged: false)
        let ranged = TransferPlan.RemoteFile(urls: [], name: "media.part", length: 100, ranged: true)
        for files in [[whole], [ranged, ranged]] {
            let plan = TransferPlan(kind: .file, headers: [:], files: files, fileExtension: "mp4")
            try await withPlan(plan) { folder in
                #expect(DownloadStream.file(folder.appending(path: "play.mp4")) == nil)
            }
        }
    }

    @Test func theRangedAliasCanStillReadTheFinalFile() async throws {
        let bytes = Data([0, 1, 2, 3, 4])
        let ranged = TransferPlan.RemoteFile(urls: [], name: "media.part", length: Int64(bytes.count), ranged: true, done: [0])
        let plan = TransferPlan(kind: .file, headers: [:], files: [ranged], fileExtension: "mp4")
        try await withPlan(plan) { folder in
            let finished = folder.appending(path: "media.mp4")
            try bytes.write(to: finished)
            // The real completed file is not intercepted as a pending alias.
            #expect(DownloadStream.file(finished) == nil)
            let alias = try #require(DownloadStream.file(folder.appending(path: "play.mp4")))
            #expect(try await alias.read(1...3) == Data([1, 2, 3]))
        }
    }
}
