import Foundation
import Testing
@testable import TVCore

/// One 188-byte packet carrying a PSI section on `pid`, padded with 0xFF.
private func packet(pid: Int, section: [UInt8]) -> [UInt8] {
    var bytes: [UInt8] = [0x47, 0x40 | UInt8(pid >> 8), UInt8(pid & 0xFF), 0x10, 0x00] + section
    bytes += [UInt8](repeating: 0xFF, count: 188 - bytes.count)
    return bytes
}

/// A section of `table` with `body` after the 5 bytes every long section has, and a (dummy) CRC.
private func section(_ table: UInt8, _ body: [UInt8]) -> [UInt8] {
    let length = 5 + body.count + 4
    return [table, 0xB0 | UInt8(length >> 8), UInt8(length & 0xFF), 0x00, 0x01, 0xC1, 0x00, 0x00] + body + [0, 0, 0, 0]
}

/// PAT (program 1 at PID 0x1000), then a PMT listing streams of these types, then a payload packet.
private func stream(_ types: [UInt8]) -> Data {
    let pat = packet(pid: 0, section: section(0x00, [0x00, 0x01, 0xF0, 0x00]))
    var entries: [UInt8] = [0xE1, 0x00, 0xF0, 0x00]  // PCR PID, no program info
    for (index, type) in types.enumerated() { entries += [type, 0xE1, UInt8(index), 0xF0, 0x00] }
    let pmt = packet(pid: 0x1000, section: section(0x02, entries))
    let payload = [0x47, 0x01, 0x00, 0x10] + [UInt8](repeating: 0, count: 184)
    return Data(pat + pmt + payload)
}

@Test func hevcInTransportStreamListsAPicture() {
    #expect(HLSPicture.transportStreamListsVideo(stream([0x24, 0x0F])) == true)
    #expect(HLSPicture.transportStreamListsVideo(stream([0x1B, 0x03])) == true)
}

@Test func segmentDressedAsAnImageIsStillRead() {
    let disguised = Data([0x89, 0x50, 0x4E, 0x47] + [UInt8](repeating: 0x11, count: 120)) + stream([0x24, 0x0F])
    #expect(HLSPicture.transportStreamListsVideo(disguised) == true)
}

/// A channel whose only sound is AC-3 listed the DVB way plays silent in AVPlayer (#11171); with AAC beside it, it doesn't.
@Test func privateSoundAloneIsMissing() {
    func map(_ entries: [(UInt8, [UInt8])]) -> Data {
        let body: [UInt8] = [0xE1, 0x00, 0xF0, 0x00] + entries.flatMap { [$0.0, 0xE1, 0x01, 0xF0, UInt8($0.1.count)] + $0.1 }
        let bytes = packet(pid: 0, section: section(0x00, [0x00, 0x01, 0xE0 | 0x10, 0x00])) + packet(pid: 0x1000, section: section(0x02, body))
        return Data(bytes + packet(pid: 0x1FFF, section: section(0xFF, [])))
    }
    let dvb: [UInt8] = [0x0A, 0x04, 0x63, 0x68, 0x69, 0x00, 0x6A, 0x01, 0x00], registered: [UInt8] = [0x05, 0x04] + Array("AC-3".utf8)
    #expect(HLSPicture.missing(map([(0x1B, []), (0x06, dvb)])) == .sound)
    #expect(HLSPicture.missing(map([(0x1B, []), (0x06, registered)])) == .sound)
    #expect(HLSPicture.missing(map([(0x1B, []), (0x0F, []), (0x06, dvb)])) == nil)
    #expect(HLSPicture.missing(map([(0x1B, []), (0x06, [0x59, 0x00])])) == nil, "DVB subtitles")
    #expect(HLSPicture.missing(map([(0x1B, [])])) == nil)
    #expect(HLSPicture.missing(map([(0x24, []), (0x06, dvb)])) == .picture)
    #expect(HLSPicture.missing(map([(0x1B, []), (0x06, dvb)]), separateSound: true) == nil)
}
