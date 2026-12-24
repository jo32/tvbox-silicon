import Foundation
import Testing
@testable import TVCore

/// Structurally synthetic metadata only: no media payload, source, key or decryption.
struct CENCIndexTests {
    @Test(arguments: [false, true]) func variableSamplesAndChunksKeepTheirFileRangesAndTimes(use64BitOffsets: Bool) throws {
        let movie = metadata(use64BitOffsets: use64BitOffsets)
        let index = try CENCIndex(movie: movie, at: 1024, length: 4096, media: [100..<120, 300..<320])
        #expect(index.movieRange == 1024..<1024 + movie.count)
        #expect(index.length == 4096)
        #expect(index.fragmented == nil)
        // Chunks are listed in playback order, but their offsets here run backwards.
        // File-range lookup must sort by position without losing the original times.
        #expect(index.samples.map(\.bytes) == [100..<108, 300..<304, 304..<310])
        #expect(index.samples.map(\.time) == [1.5, 0, 0.5])
        #expect(index.samples.map(\.endTime) == [3, 0.5, 1.5])
        #expect(index.duration == 3)
        #expect(index.samples(in: 303..<306).map(\.bytes) == [300..<304, 304..<310])
        #expect(index.samples(in: 304..<310).map(\.bytes) == [304..<310])
        #expect(index.samples(in: 108..<300).isEmpty)
        #expect(index.expanded(303..<306) == 300..<310)
        #expect(index.expanded(108..<300) == 108..<300)
    }

    @Test func rejectsInconsistentSampleTablesAndOverlappingOrOutOfBoundsSamples() {
        let invalidMovies = [
            metadata(offsets: [300, 304]), // two chunks overlap
            metadata(offsets: [300, 116]), // second sample range crosses its media bound
            metadata(sizes: [4, 0, 8]), // a zero-size sample
            metadata(timing: [1, 500, 1, 1000]), // runs cover only two of three samples
            metadata(timing: [1, 500, 1, 1000, 1, 0]), // zero duration
            metadata(mapping: [2, 2, 1, 2, 1, 1]), // first chunk is not 1
            metadata(mapping: [1, 1, 1, 2, 1, 1]), // chunk map covers only two samples
        ]
        for movie in invalidMovies {
            #expect(throws: CENCBoxes.Failure.self) {
                try CENCIndex(movie: movie, at: 1024, length: 4096, media: [100..<120, 300..<320])
            }
        }
    }

    private func metadata(use64BitOffsets: Bool = false, offsets: [Int] = [300, 100],
                          sizes: [Int] = [4, 6, 8], timing: [Int] = [1, 500, 1, 1000, 1, 1500],
                          mapping: [Int] = [1, 2, 1, 2, 1, 1]) -> Data {
        let tenc = box("tenc", words([0]) + Data([0, 0, 1, 8]) + Data(count: 16))
        let protection = box("frma", Data("avc1".utf8)) + box("schm", words([0]) + Data("cenc".utf8) + words([0x10000])) + box("schi", tenc)
        let stsd = box("stsd", words([0, 1]) + box("encv", Data(count: 78) + box("sinf", protection)))
        let stsz = box("stsz", words([0, 0, sizes.count] + sizes))
        let stsc = box("stsc", words([0, mapping.count / 3] + mapping))
        let stts = box("stts", words([0, timing.count / 2] + timing))
        let addresses = use64BitOffsets ? offsets.flatMap { [0, $0] } : offsets
        let stco = box(use64BitOffsets ? "co64" : "stco", words([0, offsets.count] + addresses))
        // Dummy sample metadata, never interpreted as a key or decrypted.
        let senc = box("senc", words([0, sizes.count]) + Data(count: sizes.count * 8))
        let mdhd = box("mdhd", words([0, 0, 0, 1000, 3000, 0]))
        let table = box("stbl", stsd + stsz + stsc + stts + stco + senc)
        return box("moov", box("trak", box("mdia", mdhd + box("minf", table))))
    }

    private func box(_ type: String, _ bytes: Data) -> Data {
        words([bytes.count + 8]) + Data(type.utf8) + bytes
    }

    private func words(_ values: [Int]) -> Data {
        Data(values.flatMap { value in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } })
    }
}
