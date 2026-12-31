import Foundation
import Testing
@testable import TVCore

/// Buffer Ahead (#7218, #6700, #1522, #6231): minutes of the video read ahead to disk, never to memory.
struct BufferAheadTests {
    private func served(_ name: String, size: Int) -> (url: URL, bytes: Data) {
        var bytes = Data(count: size)
        bytes.withUnsafeMutableBytes { raw in for i in 0..<size { raw[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i >> 9) } }
        return (RangeServer.add(name, bytes), bytes)
    }

    /// A chosen storage limit replaces the device's own; anything unknown falls back to it (#11014).
    @Test func chosenLimitReplacesTheStandardCap() throws {
        let name = "BufferAheadTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(BufferAhead.diskCap(for: BufferAhead.capGigabytes(defaults)) == BufferAhead.standardDiskCap)
        defaults.set(5, forKey: BufferAhead.capKey)
        #expect(BufferAhead.diskCap(for: BufferAhead.capGigabytes(defaults)) == Int64(5) << 30)
        defaults.set(7, forKey: BufferAhead.capKey)
        #expect(BufferAhead.capGigabytes(defaults) == 0)
        #expect(BufferAhead.diskCap(for: 7) == BufferAhead.standardDiskCap)
    }

    /// The iOS default follows the room left (#11531): full 2 GB only with room to spare, smaller tiers as
    /// the disk fills, and the middle tier when the volume can't be read.
    @Test func standardCapFollowsFreeSpace() {
        #expect(BufferAhead.standardDiskCap(freeSpace: nil) == Int64(1) << 30)
        #expect(BufferAhead.standardDiskCap(freeSpace: Int64(64) << 30) == Int64(2) << 30)
        #expect(BufferAhead.standardDiskCap(freeSpace: Int64(32) << 30) == Int64(2) << 30)
        #expect(BufferAhead.standardDiskCap(freeSpace: Int64(20) << 30) == Int64(1) << 30)
        #expect(BufferAhead.standardDiskCap(freeSpace: Int64(12) << 30) == Int64(1) << 30)
        #expect(BufferAhead.standardDiskCap(freeSpace: Int64(4) << 30) == Int64(512) << 20)
        #expect(BufferAhead.standardDiskCap(freeSpace: 0) == Int64(512) << 20)
    }

    /// The buffers share one cap and never take the disk's last gigabyte.
    @Test func roomIsSharedWithinTheCapAndTheFreeSpace() {
        let disk = BufferAheadDisk()
        disk.capOverride = 100
        disk.freeSpace = { BufferAhead.freeMargin + 1_000 }
        #expect(disk.reserve(60) == 60)
        #expect(disk.reserve(60) == 40)
        #expect(disk.reserve(1) == 0)
        disk.release(100)
        disk.freeSpace = { BufferAhead.freeMargin + 10 }
        #expect(disk.reserve(60) == 10)
        disk.release(10)
        #expect(disk.inUse == 0)
    }

    /// Five minutes of a slow file: the stretch past the memory window is fetched to disk, memory holds what it held
    /// before, and a skip into the stretch reads from disk instead of asking the drive again.
    @Test func aStreamReadsMinutesAheadToDiskNotMemory() async throws {
        let chunk = CloudByteStream.chunkSize
        let size = chunk * 32, name = "ahead.mkv"
        let (url, bytes) = served(name, size: size)
        let stream = CloudByteStream(source: .init(url: url, headers: [:], length: size, name: name), session: RangeServer.session,
                                     rewritesSampleEntries: false) { nil }
        // 100 kB/s: memory reads the fewest chunks ahead (8); five minutes is 15.
        await stream.setDuration(Double(size) / 100_000)
        await stream.openDisk(seconds: 300)
        #expect(await stream.diskSeconds >= 290)
        _ = try await stream.read(at: 0, count: 64)
        var waited = 0
        while await stream.diskChunkCount < 15, waited < 200 { try await Task.sleep(for: .milliseconds(50)); waited += 1 }
        #expect(await stream.diskChunkCount >= 15)
        #expect(await stream.memoryChunkCount <= CloudByteStream.diskBackedChunks)
        let offset = chunk * 12 + 100
        #expect(try await stream.read(at: offset, count: 64) == bytes[offset..<offset + 64])
        #expect(RangeServer.starts(name).filter { $0 == chunk * 12 }.count == 1)
        // The video stopped: the file goes.
        await stream.clear()
        #expect(await stream.diskChunkCount == 0)
    }

}
