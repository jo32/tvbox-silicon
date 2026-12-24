import Foundation
import Testing
@testable import TVCore

struct ComicBytesTests {
    @Test func cachedReadsNearLargestFileOffsetClampBeforeAdding() async throws {
        // An advertised file size need not fit in memory, and its final block may be short.
        // The range fetch below constructs only one small block at a time.
        let bytes = CachedBytes(size: Int64.max) { offset, count in
            #expect(offset == Int64.max - (CachedBytes.blockSize - 1))
            #expect(count == Int(CachedBytes.blockSize - 1))
            return Data(repeating: 0x41, count: count)
        }
        #expect(try await bytes.read(at: Int64.max - 3, count: Int.max) == Data(repeating: 0x41, count: 3))
        // Nearby reads must not overflow the read-ahead distance calculation either.
        #expect(try await bytes.read(at: Int64.max - 2, count: 2) == Data(repeating: 0x41, count: 2))
        #expect(await bytes.requests == 1)
        #expect(try await bytes.read(at: Int64.max, count: 1).isEmpty)
    }

    @Test func largeReadsBypassingCacheClampAtEndOfFile() async throws {
        let bytes = CachedBytes(size: Int64.max, capacity: Int(CachedBytes.blockSize)) { offset, count in
            #expect(offset == Int64.max - 2)
            #expect(count == 2)
            return Data([0x31, 0x32])
        }
        #expect(try await bytes.read(at: Int64.max - 2, count: Int.max) == Data([0x31, 0x32]))
        #expect(await bytes.requests == 1)
    }
}
