import Foundation
import Testing
@testable import TVCore

/// The clear copies downloads of encrypted episodes are read from (`CENCFiles`), which stayed as large as the downloads (#9514).
@Suite struct DownloadCopiesTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "yx-copies-\(UUID().uuidString)")
    private var root: URL { folder.appending(path: "copies") }
    private var download: URL { folder.appending(path: "download") }
    private let data = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    private func copy() throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: UUID().uuidString + ".mp4")
        try data.write(to: file)
        return file
    }
    private func copiesLeft() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: root.path).count) ?? 0 }
    private func transfer(_ copies: CENCFiles, resolve: @escaping @Sendable () async throws -> Channel) -> Transfer {
        Transfer(folder: download, meter: DownloadMeter(), session: .shared, resolve: resolve, note: { _ in }, copies: copies)
    }
    /// A download the app quit on: its plan names the address an earlier run read `file` at.
    private func savePlan(reading file: URL) throws {
        try FileManager.default.createDirectory(at: download.appending(path: "parts"), withIntermediateDirectories: true)
        let old = try #require(URL(string: "http://127.0.0.1:9/old/\(file.lastPathComponent)"))
        let plan = TransferPlan(kind: .file, headers: [:], files: [.init(urls: [old], name: "media.part", length: Int64(data.count), ranged: true)], fileExtension: "mp4")
        try JSONEncoder().encode(plan).write(to: download.appending(path: "plan.json"))
    }

    @Test func theCopyGoesOnceTheDownloadHasIt() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try copy(), copies = CENCFiles(root: root)
        let address = try #require(await copies.address(for: URL(string: "http://127.0.0.1:9/old/\(file.lastPathComponent)")!))
        #expect(try await transfer(copies) { Channel(name: "Test", url: address) }.run() == "media.mp4")
        #expect(try Data(contentsOf: download.appending(path: "media.mp4")) == data)
        #expect(copiesLeft() == 0)
    }

    @Test func aDownloadGoesOnFromTheCopyOfAnEarlierRun() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try savePlan(reading: try copy())
        #expect(try await transfer(CENCFiles(root: root)) { throw CancellationError() }.run() == "media.mp4")
        #expect(try Data(contentsOf: download.appending(path: "media.mp4")) == data)
        #expect(copiesLeft() == 0)
    }

    @Test func aDownloadWhoseCopyIsGoneResolvesTheEpisodeAgain() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let gone = try copy()
        try savePlan(reading: gone)
        try FileManager.default.removeItem(at: gone)
        let file = try copy(), copies = CENCFiles(root: root)
        let address = try #require(await copies.address(for: URL(string: "http://127.0.0.1:9/old/\(file.lastPathComponent)")!))
        #expect(try await transfer(copies) { Channel(name: "Test", url: address) }.run() == "media.mp4")
        #expect(copiesLeft() == 0)
    }

    @Test func aRemovedDownloadTakesItsCopyAlong() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try savePlan(reading: try copy())
        Transfer.discardCopies(of: download, in: CENCFiles(root: root))
        #expect(copiesLeft() == 0)
    }

    @Test func onlyCopiesOfEarlierRunsAreCleared() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try copy()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: old.path)
        let copies = CENCFiles(root: root), new = try copy()
        await copies.clearEarlier()
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: new.path))
    }

    @Test func otherAddressesAreNoCopies() throws {
        let copies = CENCFiles(root: root)
        for text in ["https://example.com/\(UUID().uuidString).mp4", "http://127.0.0.1:80/token/media.mp4"] {
            #expect(!copies.isCopy(try #require(URL(string: text))))
        }
    }
}
