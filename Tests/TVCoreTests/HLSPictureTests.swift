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

@Test func soundAloneListsNoPicture() {
    #expect(HLSPicture.transportStreamListsVideo(stream([0x0F])) == false)
    #expect(HLSPicture.transportStreamListsVideo(stream([0x03, 0x81])) == false)
}

@Test func segmentDressedAsAnImageIsStillRead() {
    let disguised = Data([0x89, 0x50, 0x4E, 0x47] + [UInt8](repeating: 0x11, count: 120)) + stream([0x24, 0x0F])
    #expect(HLSPicture.transportStreamListsVideo(disguised) == true)
}

@Test func bytesWithoutAProgramMapTellNothing() {
    #expect(HLSPicture.transportStreamListsVideo(Data(repeating: 0, count: 1000)) == nil)
    #expect(HLSPicture.transportStreamListsVideo(Data([0x47] + [UInt8](repeating: 0, count: 187)) + Data([0x47] + [UInt8](repeating: 0, count: 187))) == nil)
}

@Test func packedAudioIsSoundAlone() {
    // A radio stream's `.aac` / `.mp3` segments (#5172): known to list no picture, so its sound isn't held.
    #expect(HLSPicture.isPackedAudio(Data([0x49, 0x44, 0x33, 0x04, 0x00])))  // ID3 tag first
    #expect(HLSPicture.isPackedAudio(Data([0xFF, 0xF1, 0x50, 0x80])))  // ADTS
    #expect(HLSPicture.isPackedAudio(Data([0xFF, 0xFB, 0x90, 0x64])))  // MP3 frame
    #expect(!HLSPicture.isPackedAudio(stream([0x0F])))  // MPEG-TS starts with 0x47
    #expect(!HLSPicture.isPackedAudio(Data([0xFF, 0xD8, 0xFF, 0xE0])))  // a JPEG (a segment dressed as an image)
    #expect(!HLSPicture.isPackedAudio(Data([0x89, 0x50, 0x4E, 0x47])))  // a PNG
    #expect(!HLSPicture.isPackedAudio(Data([0x49, 0x44])))
}

/// HEVC alone in MPEG-TS is repackaged before AVPlayer's picture is waited for (#6681); H.264 beside it, or another
/// picture, is left to AVPlayer.
@Test func hevcAloneInTransportStreamIsRepackagedAhead() {
    #expect(HLSPicture.transportStreamVideoTypes(stream([0x24, 0x0F])) == [0x24])
    #expect(HLSPicture.onlyHEVC(HLSPicture.transportStreamVideoTypes(stream([0x24, 0x0F, 0x81])) ?? []))
    #expect(!HLSPicture.onlyHEVC(HLSPicture.transportStreamVideoTypes(stream([0x1B, 0x0F])) ?? []))
    #expect(!HLSPicture.onlyHEVC(HLSPicture.transportStreamVideoTypes(stream([0x1B, 0x24, 0x0F])) ?? []))
    #expect(!HLSPicture.onlyHEVC(HLSPicture.transportStreamVideoTypes(stream([0x0F])) ?? []))
    #expect(HLSPicture.transportStreamVideoTypes(Data(repeating: 0, count: 1000)) == nil)
}
