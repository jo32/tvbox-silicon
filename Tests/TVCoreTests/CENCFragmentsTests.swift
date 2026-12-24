import Foundation
import Testing
@testable import TVCore

/// Every payload below is synthetic test data, not playable media.
struct CENCFragmentsTests {
    @Test(arguments: [8, 16]) func indexesAndDecryptsSyntheticFragments(ivSize: Int) throws {
        let fixture = makeFixture(ivSize: ivSize)
        let index = try CENCIndex(fragmentedMovie: fixture.movie, at: fixture.ftyp.count, length: fixture.data.count,
                                  segmentIndex: fixture.sidx, at: fixture.ftyp.count + fixture.movie.count)
        let tracks = try #require(index.fragmented)
        #expect(tracks.ivSizes == [1: ivSize])
        #expect(tracks.defaultSizes == [1: fixture.plain.count])
        #expect(index.movie == fixture.clearMovie)
        #expect(index.movieRange == fixture.ftyp.count..<fixture.ftyp.count + fixture.movie.count)
        #expect(index.samples.map(\.bytes) == [fixture.firstRange, fixture.secondRange])
        #expect(index.samples.map(\.time) == [0.5, 1.5])
        #expect(index.samples.map(\.endTime) == [1.5, 4.0])
        #expect(index.duration == 4.0)

        let part = try CENCIndex.parseFragment(fixture.moof, fragment: fixture.firstRange, tracks: tracks)
        let sample = try #require(part.samples.first)
        #expect(part.samples.count == 1)
        #expect(part.moof == fixture.clearMoof)
        #expect(part.range == fixture.firstRange.lowerBound..<fixture.firstRange.lowerBound + fixture.moof.count)
        #expect(sample.bytes == (fixture.firstRange.upperBound - fixture.plain.count)..<fixture.firstRange.upperBound)
        #expect(sample.iv == fixture.paddedIV)
        #expect(sample.encrypted == (ivSize == 8 ? [0..<32] : [3..<19, 21..<37]))

        var fragment = Data(fixture.data[fixture.firstRange])
        fragment.replaceSubrange(0..<fixture.moof.count, with: part.moof)
        try CENCIndex.decrypt(&fragment, at: fixture.firstRange.lowerBound, part: part, key: Data(count: 16))
        #expect(fragment == fixture.clearMoof + box("mdat", fixture.plain))

        let clearPart = try CENCIndex.parseFragment(fixture.secondMoof, fragment: fixture.secondRange, tracks: tracks)
        #expect(clearPart.samples.isEmpty)
        #expect(clearPart.moof == fixture.secondMoof)
        var clearLead = Data(fixture.data[fixture.secondRange])
        try CENCIndex.decrypt(&clearLead, at: fixture.secondRange.lowerBound, part: clearPart, key: Data(count: 16))
        #expect(clearLead == fixture.secondMoof + box("mdat", fixture.clearLead))
    }

    @Test func rejectsMalformedFragmentTablesAndPartialSamples() throws {
        let good = makeFixture(ivSize: 16)
        let tracks = CENCIndex.Fragmented(ivSizes: [1: 16], defaultSizes: [1: good.plain.count])
        // Each bad table is otherwise structurally valid: the senc sample count, then the
        // covered subsample byte count disagree with the trun's actual sample.
        for fixture in [makeFixture(ivSize: 16, sencCount: 2), makeFixture(ivSize: 16, encryptedTailSize: 15),
                        makeFixture(ivSize: 16, encryptedTailSize: 17)] {
            #expect(throws: CENCBoxes.Failure.self) {
                try CENCIndex.parseFragment(fixture.moof, fragment: fixture.firstRange, tracks: tracks)
            }
        }
        #expect(throws: CENCBoxes.Failure.self) {
            try CENCIndex.parseFragment(good.moof, fragment: good.firstRange.lowerBound..<good.firstRange.upperBound - 1, tracks: tracks)
        }
        let part = try CENCIndex.parseFragment(good.moof, fragment: good.firstRange, tracks: tracks)
        let sample = try #require(part.samples.first)
        var truncated = Data(good.data[sample.bytes.lowerBound..<sample.bytes.upperBound - 1])
        #expect(throws: CENCBoxes.Failure.self) {
            try CENCIndex.decrypt(&truncated, at: sample.bytes.lowerBound, part: part, key: Data(count: 16))
        }
    }

    @Test(arguments: [8, 16]) func rejectsMalformedSegmentIndex(ivSize: Int) throws {
        let fixture = makeFixture(ivSize: ivSize)
        let indexOffset = fixture.ftyp.count + fixture.movie.count
        // A hierarchical reference is unsupported, a zero timescale cannot describe
        // a duration, and a truncated sidx cannot supply all advertised entries.
        var zeroTimescale = fixture.sidx
        zeroTimescale.replaceSubrange(16..<20, with: u32(0))
        var hierarchical = fixture.sidx
        let firstReference = ivSize == 8 ? 32 : 40
        hierarchical.replaceSubrange(firstReference..<firstReference + 4, with: u32((1 << 31) | fixture.firstRange.count))
        for sidx in [zeroTimescale, hierarchical, Data(fixture.sidx.dropLast())] {
            #expect(throws: CENCBoxes.Failure.self) {
                try CENCIndex(fragmentedMovie: fixture.movie, at: fixture.ftyp.count, length: fixture.data.count,
                              segmentIndex: sidx, at: indexOffset)
            }
        }
    }

    private struct Fixture {
        let ftyp, movie, clearMovie, sidx, moof, clearMoof, secondMoof: Data
        let data, plain, paddedIV, clearLead: Data
        let firstRange, secondRange: Range<Int>
    }

    private func makeFixture(ivSize: Int, sencCount: Int = 1, encryptedTailSize: Int = 16) -> Fixture {
        let iv = Data((1...ivSize).map { UInt8($0) })
        let paddedIV = iv + Data(count: 16 - ivSize)
        let blocks = Data((0..<32).map { UInt8($0) })
        // Fixed independent AES-128-CTR answers for the two IVs and an all-zero test key.
        let cipher = hex(ivSize == 8 ? "0e033b05a5839b58d480e5faa7e839f7ec3ccb116fbfc6b1d3c9171743be4343"
                                    : "659e28bcc1b9010ff39fedaf46f4db9abf0e299441385cf5416faa5a26c30384")
        let subsamples = ivSize == 16
        let prefix = subsamples ? Data([0x41, 0x42, 0x43]) : Data()
        let middle = subsamples ? Data([0x51, 0x52]) : Data()
        let plain = prefix + Data(blocks.prefix(16)) + middle + Data(blocks.suffix(16))
        let encrypted = prefix + Data(cipher.prefix(16)) + middle + Data(cipher.suffix(16))
        let subsampleTable = subsamples ? Data([0, 2, 0, 3]) + u32(16) + Data([0, 2]) + u32(encryptedTailSize) : Data()

        let tenc = box("tenc", u32(0) + Data([0, 0, 1, UInt8(ivSize)]) + Data(count: 16))
        let protection = box("frma", Data("avc1".utf8)) + box("schm", u32(0) + Data("cenc".utf8) + u32(0x10000)) + box("schi", tenc)
        func movie(clear: Bool) -> Data {
            let stsd = box("stsd", u32(0, 1) + box(clear ? "avc1" : "encv", Data(count: 78) + box(clear ? "free" : "sinf", protection)))
            let track = box("trak", box("tkhd", u32(0, 0, 0, 1, 0, 0)) + box("mdia", box("minf", box("stbl", stsd))))
            return box("moov", track + box("mvex", box("trex", u32(0, 1, 1, 1000, plain.count, 0))))
        }
        func moof(offset: Int, clear: Bool, includeEncryption: Bool) -> Data {
            let tfhd = box("tfhd", u32(0x020000, 1))
            let trun = box("trun", u32(1, 1, offset))
            let senc = includeEncryption ? box(clear ? "free" : "senc", u32(subsamples ? 2 : 0, sencCount) + iv + subsampleTable) : Data()
            return box("moof", box("traf", tfhd + trun + senc))
        }
        let offset = moof(offset: 0, clear: false, includeEncryption: true).count + 8
        let firstMoof = moof(offset: offset, clear: false, includeEncryption: true)
        let clearMoof = moof(offset: offset, clear: true, includeEncryption: true)
        let secondOffset = moof(offset: 0, clear: true, includeEncryption: false).count + 8
        let secondMoof = moof(offset: secondOffset, clear: true, includeEncryption: false)
        let clearLead = Data(repeating: 0xab, count: plain.count)
        let first = firstMoof + box("mdat", encrypted), second = secondMoof + box("mdat", clearLead)
        // Version 0 and version 1 sidx; an eight-byte free box accounts for first_offset.
        let timing = ivSize == 8 ? u32(500, 8) : u32(0, 500, 0, 8)
        let sidx = box("sidx", u32(ivSize == 8 ? 0 : 1 << 24, 1, 1000) + timing + u32(2, first.count, 1000, 0, second.count, 2500, 0))
        let ftyp = box("ftyp", Data("isom".utf8) + u32(0))
        let originalMovie = movie(clear: false)
        let head = ftyp + originalMovie + sidx + box("free", Data())
        let firstRange = head.count..<head.count + first.count
        let secondRange = firstRange.upperBound..<firstRange.upperBound + second.count
        return Fixture(ftyp: ftyp, movie: originalMovie, clearMovie: movie(clear: true), sidx: sidx, moof: firstMoof,
                       clearMoof: clearMoof, secondMoof: secondMoof, data: head + first + second,
                       plain: plain, paddedIV: paddedIV, clearLead: clearLead, firstRange: firstRange, secondRange: secondRange)
    }

    private func u32(_ values: Int...) -> Data {
        Data(values.flatMap { value in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } })
    }

    private func box(_ type: String, _ data: Data) -> Data {
        u32(data.count + 8) + Data(type.utf8) + data
    }

    private func hex(_ text: String) -> Data {
        Data(stride(from: 0, to: text.count, by: 2).map { offset in
            let start = text.index(text.startIndex, offsetBy: offset)
            return UInt8(text[start..<text.index(start, offsetBy: 2)], radix: 16)!
        })
    }
}
