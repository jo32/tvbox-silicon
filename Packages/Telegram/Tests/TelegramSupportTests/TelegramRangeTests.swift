// MockTDFileSource ported from iDuanJu 2fe0b49, GPL-3.0.
import Foundation
import Testing
@testable import TelegramSupport

final class MockTDFileSource: TDFileStreamSource, @unchecked Sendable {
    let data: Data
    let block: Int
    let delayNanos: UInt64
    private let lock = NSLock()
    private var have: [Bool]
    private var window: (offset: Int, limit: Int)?
    private var generation = 0
    private(set) var cancels = 0
    private(set) var requestLog: [(offset: Int, limit: Int, priority: Int)] = []

    init(_ data: Data, block: Int = 4096, delayNanos: UInt64 = 0) {
        self.data = data; self.block = block; self.delayNanos = delayNanos
        have = Array(repeating: false, count: (data.count + block - 1) / block)
    }

    func downloadedBlocks(in r: Range<Int>) -> Int { lock.withLock { r.filter { have.indices.contains($0 / block) && have[$0 / block] }.count / block } }
    func isDownloaded(byte o: Int) -> Bool { lock.withLock { have[o / block] } }
    var requests: [(offset: Int, limit: Int, priority: Int)] { lock.withLock { requestLog } }
    var cancelCount: Int { lock.withLock { cancels } }

    func fileState(_ id: Int32) async throws -> TDFileState {
        TDFileState(size: data.count, expectedSize: data.count, completed: lock.withLock { have.allSatisfy { $0 } }, path: "")
    }

    func requestDownload(_ id: Int32, offset: Int, limit: Int, priority: Int) async throws {
        let gen: Int = lock.withLock {
            window = (offset, limit); requestLog.append((offset, limit, priority)); generation += 1; return generation
        }
        Task.detached { [self] in
            let end = limit == 0 ? data.count : min(data.count, offset + limit)
            var b = offset / block
            while b * block < end {
                if lock.withLock({ generation != gen }) { return }
                if delayNanos > 0, !lock.withLock({ have[b] }) { try? await Task.sleep(nanoseconds: delayNanos) }
                guard lock.withLock({ () -> Bool in guard generation == gen else { return false }; have[b] = true; return true }) else { return }
                b += 1
            }
        }
    }

    func downloadedPrefix(_ id: Int32, offset: Int) async throws -> Int {
        lock.withLock {
            var b = offset / block
            guard b < have.count, have[b] else { return 0 }
            while b < have.count, have[b] { b += 1 }
            return min(data.count, b * block) - offset
        }
    }

    func readPart(_ id: Int32, offset: Int, count: Int) async throws -> Data {
        let end = min(data.count, offset + count)
        let ok = lock.withLock { (offset / block...(max(offset, end - 1)) / block).allSatisfy { have[$0] } }
        guard ok else { throw NSError(domain: "td", code: 400, userInfo: [NSLocalizedDescriptionKey: "not downloaded"]) }
        return data.subdata(in: offset..<end)
    }

    func cancelDownload(_ id: Int32) async { lock.withLock { cancels += 1; generation += 1; window = nil } }
}


struct TelegramRangeTests {
    private func bytes(_ size: Int) -> Data { Data((0..<size).map { UInt8($0 % 251) }) }
    @Test func exactUnalignedReadTailAndSeekUseUpstreamScheduler() async throws {
        let data = bytes(2 << 20), source = MockTDFileSource(bytes(2 << 20))
        let session = TDStreamSession(ref: TDFileRef(id: 7), source: source, chunk: 16_384, readAhead: 65_536)
        session.pollNanos = 1_000_000
        #expect(try await session.read(123, 9000) == data.subdata(in: 123..<9123))
        #expect(try await session.read(data.count - 19, 200) == data.suffix(19))
        #expect(try await session.read(1 << 20, 16_384) == data.subdata(in: (1 << 20)..<((1 << 20) + 16_384)))
        #expect(source.requests.contains { $0.offset == data.count - 19 })
        #expect(source.requests.allSatisfy { $0.limit <= 65_536 })
        await session.cancel()
        #expect(source.cancelCount == 1)
        #expect(source.isDownloaded(byte: 123))
    }
    @Test func cancellationReleasesOldestWaiterForSeek() async throws {
        let source = MockTDFileSource(bytes(2 << 20), delayNanos: 20_000_000)
        let session = TDStreamSession(ref: TDFileRef(id: 8), source: source, chunk: 16_384, readAhead: 65_536)
        session.pollNanos = 1_000_000
        let first = Task { try await session.read(0, 65_536) }
        try await Task.sleep(for: .milliseconds(5))
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        let tail = try await session.read((2 << 20) - 4096, 4096)
        #expect(tail.count == 4096)
        await session.cancel()
    }
    @Test func queuedWindowIsNotRepeatedlyRestarted() async throws {
        let source = MockTDFileSource(bytes(1 << 20), delayNanos: 20_000_000)
        let session = TDStreamSession(ref: TDFileRef(id: 9), source: source, chunk: 16_384, readAhead: 65_536)
        session.pollNanos = 1_000_000
        #expect(try await session.read(0, 4096).count == 4096)
        #expect(source.requests.count == 1)
        await session.cancel()
    }
}
