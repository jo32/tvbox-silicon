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

    @Test func theSettingOffersMinutesAndFallsBackToAutomatic() throws {
        let defaults = try #require(UserDefaults(suiteName: "buffer-ahead-\(UUID().uuidString)"))
        #expect(BufferAhead.minutes(defaults) == 0)
        defaults.set(3, forKey: BufferAhead.key)
        #expect(BufferAhead.minutes(defaults) == 3)
        // A value no menu offers (an older build's, a hand edit) is Automatic.
        defaults.set(7, forKey: BufferAhead.key)
        #expect(BufferAhead.minutes(defaults) == 0)
        #expect(BufferAhead.label(0, language: "en") == "Automatic")
        #expect(BufferAhead.label(5, language: "en") == "5 min")
        #expect(BufferAhead.units(seconds: 60, bytesPerSecond: Double(1 << 20), unit: 2 << 20) == 30)
        #expect(BufferAhead.units(seconds: 0, bytesPerSecond: Double(1 << 20), unit: 2 << 20) == 0)
        // Apple TV's storage is tight: its cap is the lowest.
        #if os(tvOS)
        #expect(BufferAhead.diskCap < 1 << 30)
        #else
        #expect(BufferAhead.diskCap >= 2 << 30)
        #endif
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

    /// Chunks in fixed slots: the file never outgrows them, and a full one gives up what lies farthest behind.
    @Test func diskChunksKeepWhatIsNearThePlayer() throws {
        let disk = BufferAheadDisk()
        disk.capOverride = 14
        disk.freeSpace = { BufferAhead.freeMargin + 1_000 }
        let chunks = try #require(DiskChunks(chunkSize: 4, slots: 5, fewest: 1, disk: disk))
        // 14 bytes of room hold three whole chunks; the other two bytes go back.
        #expect(chunks.capacity == 3)
        #expect(disk.inUse == 12)
        for index in 0..<3 { #expect(chunks.write(index, Data(repeating: UInt8(index), count: 4), reading: 0)) }
        // Full, nothing behind the player, and the new chunk is farther than every kept one: not kept.
        #expect(!chunks.write(3, Data(repeating: 3, count: 4), reading: 0))
        // The player moved on: the chunk farthest behind makes room.
        #expect(chunks.write(3, Data(repeating: 3, count: 4), reading: 3))
        #expect(!chunks.has(0))
        #expect(chunks.read(3) == Data(repeating: 3, count: 4))
        #expect(chunks.read(1) == Data(repeating: 1, count: 4))
        // Jumping back: the farthest ahead goes for a nearer one.
        #expect(chunks.write(0, Data([9, 9]), reading: 0))
        #expect(chunks.read(0) == Data([9, 9]))
        #expect(!chunks.has(3))
        chunks.close()
        #expect(disk.inUse == 0)
        #expect(chunks.read(1) == nil)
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

    /// Automatic: nothing goes to disk.
    @Test func automaticKeepsEverythingAsBefore() async throws {
        let size = CloudByteStream.chunkSize * 16, name = "automatic.mkv"
        let (url, _) = served(name, size: size)
        let stream = CloudByteStream(source: .init(url: url, headers: [:], length: size, name: name), session: RangeServer.session,
                                     rewritesSampleEntries: false) { nil }
        await stream.setDuration(Double(size) / 100_000)
        await stream.openDisk(seconds: 0)
        _ = try await stream.read(at: 0, count: 64)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await stream.diskSeconds == 0)
        #expect(await stream.diskChunkCount == 0)
        await stream.clear()
    }

    /// The next episode's prefix in minutes (#4166), sized by the episode playing.
    @Test func precacheMinutesBecomeMegabytesAtTheEpisodesRate() throws {
        #expect(StreamPrecache.megabytes(minutes: 2, bytesPerSecond: nil) == 100)
        #expect(StreamPrecache.megabytes(minutes: 1, bytesPerSecond: Double(1 << 20)) == 60)
        // A 40 Mb/s 4K episode: capped.
        #expect(StreamPrecache.megabytes(minutes: 5, bytesPerSecond: 5_000_000) == StreamPrecache.largestMegabytes)
        // A tiny bitrate still fetches enough to open the file.
        #expect(StreamPrecache.megabytes(minutes: 1, bytesPerSecond: 1_000) == 20)
        let defaults = try #require(UserDefaults(suiteName: "precache-\(UUID().uuidString)"))
        #expect(StreamPrecache.minutes(defaults) == StreamPrecache.defaultMinutes)
        // The viewer's own ceiling, the old one until chosen; one not offered counts as none.
        #expect(StreamPrecache.limit(defaults) == StreamPrecache.largestMegabytes)
        defaults.set(200, forKey: StreamPrecache.limitKey)
        #expect(StreamPrecache.limit(defaults) == 200)
        #expect(StreamPrecache.megabytes(minutes: 5, bytesPerSecond: 5_000_000, limit: StreamPrecache.limit(defaults)) == 200)
        defaults.set(7, forKey: StreamPrecache.limitKey)
        #expect(StreamPrecache.limit(defaults) == StreamPrecache.largestMegabytes)
        defaults.set(5, forKey: StreamPrecache.minutesKey)
        #expect(StreamPrecache.minutes(defaults) == 5)
    }

    /// The network speed line (#2261): the info panel's wording, nothing before anything is measured.
    @Test func theSpeedLineSaysBitrateAndDownload() {
        #expect(NetworkSpeedReadout.text(bitrate: nil, download: nil, language: "en") == nil)
        let line = NetworkSpeedReadout.text(bitrate: 4_200_000, download: 1_300_000, language: "en")
        #expect(line?.hasPrefix("Bitrate ") == true)
        #expect(line?.contains("Download ") == true)
    }
}
