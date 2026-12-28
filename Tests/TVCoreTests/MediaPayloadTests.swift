import Foundation
import Testing
@testable import TVCore

private func transportStream(packets: Int = 6) -> Data {
    var ts = Data(repeating: 0, count: 188 * packets)
    for i in 0..<packets { ts[i * 188] = 0x47 }
    return ts
}

@Test func prefixedTransportStreamIsNormalized() {
    let prefix = Data([137,80,78,71,13,10,26,10] + Array(repeating: 0, count: 53))
    let ts = transportStream()
    #expect(MediaPayload.transportStream(prefix + ts) == ts)
    #expect(MediaPayload.transportStream(ts) == ts)
}
@Test func otherDisguisingPicturesAreDroppedToo() {
    let ts = transportStream(packets: 8)
    let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10] + Array("JFIF".utf8) + Array(repeating: 7, count: 600) + [0xFF, 0xD9])
    // A GIF starts with "G", the packet sync byte, which kept AVPlayer from ever starting such a segment.
    let gif = Data(Array("GIF89a".utf8) + Array(repeating: 1, count: 37))
    let bmp = Data(Array("BM".utf8) + Array(repeating: 2, count: 56))
    let webp = Data(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBP".utf8) + Array(repeating: 3, count: 30))
    // A large picture as well: up to 64 KB.
    let large = Data([137,80,78,71,13,10,26,10] + Array(repeating: 9, count: 40_000))
    for prefix in [jpeg, gif, bmp, webp, large] { #expect(MediaPayload.transportStream(prefix + ts) == ts) }
}
@Test func regularImagesAndUnrecognizedPayloadsArePreserved() {
    var png = Data([137,80,78,71,13,10,26,10] + Array(repeating: 0, count: 1200))
    png[61] = 0x47
    #expect(MediaPayload.transportStream(png) == png)
    #expect(MediaPayload.transportStream(Data()) == Data())
    // Something else before the packets (an ID3 tag, an HTML page) is not a picture: left as it was.
    let tagged = Data(Array("ID3".utf8) + Array(repeating: 0, count: 40)) + transportStream()
    #expect(MediaPayload.transportStream(tagged) == tagged)
}

private func videoPacket(_ payload: [UInt8]) -> Data {
    // A video PES starting after a short adaptation field.
    let header: [UInt8] = [0x47, 0x41, 0, 0x30, 1, 0, 0, 0, 1, 0xE0, 0, 0, 0x80, 0, 0]
    return Data(header + payload + [UInt8](repeating: 0xFF, count: 188 - header.count - payload.count))
}

@Test func repeatedVideoDelimitersKeepPacketOffsets() {
    let aud: [UInt8] = [0, 0, 0, 1, 9, 0xF0]
    let parameters: [UInt8] = [0, 0, 1, 0x67, 0x64, 1, 0, 0, 0, 1, 0x68, 0xEB]
    let slice: [UInt8] = [0, 0, 1, 0x65, 0x88]
    let padding = [UInt8](repeating: 0, count: aud.count)
    let normal = videoPacket(aud + slice)
    let input = normal + videoPacket(aud + aud + slice) + normal + videoPacket(aud + parameters + aud + slice)
    let expected = normal + videoPacket(aud + padding + slice) + normal + videoPacket(aud + parameters + padding + slice)
    for split in 564...input.count {
        var filter = HLSVideoDelimiters()
        var result = filter.filter(input.prefix(split))
        result.append(filter.filter(input.dropFirst(split), last: true))
        #expect(result == expected)
    }
}

@Test func leavesOtherPacketsAndTruncatedTailsAlone() {
    let aud: [UInt8] = [0, 0, 1, 9, 0xF0]
    let slice: [UInt8] = [0, 0, 1, 0x41, 0xAA]
    let packet = videoPacket(aud + aud + slice)
    var stream = videoPacket(aud + slice + aud + slice)
    for (index, value) in [(1, 1), (3, 0xB0), (4, 255), (9, 0xC0), (12, 0xA0), (14, 255)] {
        var other = packet
        other[index] = UInt8(value)
        stream.append(other)
    }
    stream.append(packet.prefix(85))
    var filter = HLSVideoDelimiters()
    let first = filter.filter(stream)
    #expect(first + filter.filter(Data(), last: true) == stream)
}
