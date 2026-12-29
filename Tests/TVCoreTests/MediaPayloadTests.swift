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
@Test func regularImagesAndUnrecognizedPayloadsArePreserved() {
    var png = Data([137,80,78,71,13,10,26,10] + Array(repeating: 0, count: 1200))
    png[61] = 0x47
    #expect(MediaPayload.transportStream(png) == png)
    #expect(MediaPayload.transportStream(Data()) == Data())
    // Something else before the packets (an ID3 tag, an HTML page) is not a picture: left as it was.
    let tagged = Data(Array("ID3".utf8) + Array(repeating: 0, count: 40)) + transportStream()
    #expect(MediaPayload.transportStream(tagged) == tagged)
}
