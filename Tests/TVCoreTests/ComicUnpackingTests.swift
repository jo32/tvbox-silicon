import Foundation
import Testing
@testable import TVCore

struct ComicUnpackingTests {
    /// A page being waited for keeps the unpacking going past the idle limit: stopping there restarted into the
    /// same stop at once, and the page never came out. With no idle grace at all the last page still arrives.
    @Test func aWaitedForPageUnpacksPastTheIdleLimit() async throws {
        let url = try #require(Bundle.module.url(forResource: "comic", withExtension: "cb7", subdirectory: "Fixtures/comics"))
        let bytes = try LocalFileBytes(url)
        let index = try await ComicLibArchive.index7z(bytes)
        let wanted = Set(index.entries.map(\.ordinal))
        let last = try #require(index.entries.map(\.ordinal).max())
        let folder = FileManager.default.temporaryDirectory.appending(path: "comic-unpacking-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let unpacking = ComicUnpacking(bytes: bytes, folder: folder, wanted: wanted, idle: 0)
        let file = try await unpacking.file(last)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}

private actor HeldArchive: RandomAccessBytes {
    nonisolated let size: Int64 = 1024
    private var held = true
    func release() { held = false }
    func read(at offset: Int64, count: Int) async throws -> Data {
        while held { try await Task.sleep(for: .milliseconds(5)) }
        throw ComicArchiveError.damaged
    }
}

@Test func cancellingAnArchiveWaitLeavesOnlyTheOtherReader() async throws {
    let bytes = HeldArchive()
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let unpacking = ComicUnpacking(bytes: bytes, folder: folder, wanted: [7], idle: 0)
    let first = Task { try await unpacking.file(7) }
    let other = Task { try await unpacking.file(7) }
    let deadline = ContinuousClock.now + .seconds(3)
    while await unpacking.waitingCount < 2, ContinuousClock.now < deadline { await Task.yield() }
    first.cancel()
    while await unpacking.waitingCount == 2, ContinuousClock.now < deadline { await Task.yield() }
    #expect(await unpacking.waitingCount == 1)
    await bytes.release()
    await #expect(throws: CancellationError.self) { try await first.value }
    _ = await other.result
    #expect(await unpacking.waitingCount == 0)
}
