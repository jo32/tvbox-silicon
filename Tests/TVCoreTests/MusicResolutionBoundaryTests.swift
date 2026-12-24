import Foundation
import Testing
@testable import TVCore

@Test func wavProbeRejectsOverflowingHeaderFields() throws {
    // Header bytes only, no audio samples or external media. RIFF/WAVE with a fmt and data chunk.
    func header(rate: UInt32, channels: UInt16, depth: UInt16, count: UInt32, byteRate: UInt32 = 0, blockAlign: UInt16 = 0) -> Data {
        var bytes = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        append(UInt32(36) + count)
        bytes.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(channels)
        append(rate)
        append(byteRate)
        append(blockAlign)
        append(depth)
        bytes.append(contentsOf: "data".utf8)
        append(count)
        return bytes
    }

    let malformed = header(rate: .max, channels: .max, depth: .max, count: 16)
    #expect(MusicProber.sniff(malformed, totalLength: nil) == nil)

    let normal = header(rate: 48_000, channels: 2, depth: 16, count: 192_000, byteRate: 192_000, blockAlign: 4)
    let probe = try #require(MusicProber.sniff(normal, totalLength: nil))
    #expect(probe.format.codec == .wav)
    #expect(probe.format.sampleRate == 48_000)
    #expect(probe.format.bitDepth == 16)
    #expect(probe.duration == 1)
}
