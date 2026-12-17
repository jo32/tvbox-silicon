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

    @Test(arguments: ["mp4a", "alac"])
    func m4aHeaderAvoidsASecondRemoteInspection(_ codec: String) async throws {
        let data = Self.m4a(codec: codec, seconds: 240)
        let prober = MusicProber(transport: HeaderTransport(data: data), inspector: { _ in
            Issue.record("A complete M4A header must not open a second remote asset")
            return MusicProbeResult(format: MusicAudioFormat(codec: .unknown), duration: nil, evidence: [.decoder])
        })
        let result = try await prober.probe(Self.stream, expected: 240)
        #expect(result.format.codec == (codec == "alac" ? .alac : .aac))
        #expect(result.format.sampleRate == 44100)
        #expect(result.duration == 240)
        #expect(result.completeness == .complete)
        #expect(result.evidence == [.header])
    }

    @Test func m4aPreviewIsStillAPreview() async throws {
        let result = try await MusicProber(transport: HeaderTransport(data: Self.m4a(seconds: 30)), inspector: nil)
            .probe(Self.stream, expected: 240)
        #expect(result.format.codec == .aac)
        #expect(result.duration == 30)
        #expect(result.completeness == .preview)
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

    @Test func videoDurationCannotHideAShortAudioTrack() throws {
        let video = Self.box("trak", Self.box("mdia", Self.mdhd(seconds: 240) + Self.box("hdlr", Data(count: 8) + Data("vide".utf8))))
        let data = Self.m4a(seconds: 30, extraTrack: video)
        let result = try #require(MusicProber.sniff(data, totalLength: data.count))
        #expect(result.format.codec == .aac)
        #expect(result.duration == 30)
    }

    @Test func malformedAndUnsupportedSampleEntriesNeedInspection() throws {
        for data in [Self.m4a(codec: "enca", seconds: 240), Self.m4a(codec: "zzzz", seconds: 240),
                     Self.box("ftyp", Data("M4A ".utf8)) + Data([0, 0, 0, 1]) + Data("moov".utf8) + Data(repeating: 255, count: 8)] {
            let result = try #require(MusicProber.sniff(data, totalLength: data.count))
            #expect(result.format.codec == .unknown)
        }
    }

    @Test func nextSongPreparationStartsDuringOrdinaryPlayback() {
        #expect(!MusicPreparedSelection.isDue(position: 0, duration: 240))
        #expect(MusicPreparedSelection.isDue(position: 3, duration: 240))
        #expect(MusicPreparedSelection.isDue(position: 3, duration: nil))
        #expect(!MusicPreparedSelection.isDue(position: .nan, duration: 240))
        #expect(!MusicPreparedSelection.isDue(position: 240, duration: 240))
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
