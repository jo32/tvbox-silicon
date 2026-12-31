import Foundation
import AVFoundation
import Testing
@testable import TVCore

@Suite struct MusicStartupTests {
    @Test(arguments: [kAudioFormatMPEG4AAC, kAudioFormatAppleLossless])
    func actualM4aAgreesWithTheSystemDecoder(_ codec: AudioFormatID) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.writeAudio(to: url, codec: codec)
        let bytes = try Data(contentsOf: url)
        let header = try #require(MusicProber.sniff(bytes, totalLength: bytes.count))
        let decoder = try await AVFoundationMusicInspector.inspect(ResolvedMusicStream(url: url))
        #expect(header.format.codec == decoder.format.codec)
        #expect(header.format.sampleRate == decoder.format.sampleRate)
        #expect(abs((header.duration ?? 0) - (decoder.duration ?? 0)) < 0.1)
        if codec == kAudioFormatAppleLossless { #expect(header.format.bitDepth == 24) }
    }

    @Test func truncatedM4aStillUsesTheDecoder() async throws {
        let bytes = Self.m4a(seconds: 240)
        let result = try await MusicProber(transport: HeaderTransport(data: Data(bytes.prefix(32))), inspector: { _ in
            MusicProbeResult(format: MusicAudioFormat(codec: .alac), duration: 120, evidence: [.decoder])
        }).probe(Self.stream, expected: 240)
        #expect(result.format.codec == .alac)
        #expect(result.duration == 120)
        #expect(result.completeness == .preview)
        #expect(result.evidence.contains(.decoder))
    }

    static let stream = ResolvedMusicStream(url: URL(string: "https://example.com/song.m4a")!)

    static func writeAudio(to url: URL, codec: AudioFormatID) throws {
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: codec, AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1, AVEncoderBitDepthHintKey: 24])
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 88200))
        buffer.frameLength = 88200
        if let samples = buffer.floatChannelData?[0] {
            for index in 0..<88200 { samples[index] = Float(sin(Double(index) * 2 * .pi * 440 / 44100) * 0.1) }
        }
        try file.write(from: buffer)
    }

    /// ISO BMFF v0 audio sample entry: 2 channels, 16 bits, 44.1 kHz; mdhd's timescale is 1,000.
    static func m4a(codec: String = "mp4a", seconds: UInt32, extraTrack: Data = Data()) -> Data {
        var entry = Data(count: 16)
        entry += Data([0, 2, 0, 16, 0, 0, 0, 0, 0xac, 0x44, 0, 0])
        let stsd = box("stsd", Data(count: 4) + be(1) + box(codec, entry))
        let audio = box("trak", box("mdia", mdhd(seconds: seconds) + box("hdlr", Data(count: 8) + Data("soun".utf8))
                                   + box("minf", box("stbl", stsd))))
        return box("ftyp", Data("M4A ".utf8) + Data(count: 4)) + box("moov", extraTrack + audio)
    }
    static func mdhd(seconds: UInt32) -> Data { box("mdhd", Data(count: 12) + be(1000) + be(seconds * 1000) + Data(count: 4)) }
    static func box(_ name: String, _ payload: Data) -> Data { be(UInt32(payload.count + 8)) + Data(name.utf8) + payload }
    static func be(_ value: UInt32) -> Data { Data((0..<4).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
}

private struct HeaderTransport: MusicTransport {
    let data: Data
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-262143")
        return MusicHTTPResponse(status: 206, headers: ["content-range": "bytes 0-\(data.count - 1)/\(data.count)"], body: Data(data.prefix(limit)))
    }
}
