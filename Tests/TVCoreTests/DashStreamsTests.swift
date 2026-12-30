import Foundation
import Testing
import VideoToolbox
@testable import TVCore

/// One at a time: some set the files `DashFileProtocol` serves.
@Suite(.serialized) struct DashStreamsTests {
    @Test func segmentIndexListsFragmentsAfterTheBox() throws {
        // sidx v0: timescale 1000, first_offset 0, two references of 100 and 50 bytes.
        var box: [UInt8] = []
        func u32(_ value: Int) { box += [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        u32(56); box += Array("sidx".utf8); u32(0); u32(1); u32(1000); u32(0); u32(0); box += [0, 0, 0, 2]
        u32(100); u32(2000); u32(0x9000_0000)
        u32(50); u32(1500); u32(0x9000_0000)
        let index = try SegmentIndex(sidx: Data(box), at: 900, initialization: 0...899, url: URL(string: "https://cdn.example/v.m4s")!)
        #expect(index.references.map(\.offset) == [956, 1056])
        #expect(index.references.map(\.size) == [100, 50])
        #expect(index.bitRates.peak == 400)
        #expect(index.bitRates.average == 342)
    }

    /// HDR10 episodes whose play result or manifest names no range were declared SDR, which AVPlayer refuses with
    /// -12927 (#7092). The range comes from the file's initialization section: its `colr` box, else its HEVC parameter sets.
    @Test func initializationSectionsNameTheirTransfer() {
        let fixture = HDRFixture()
        #expect(DashStreams.transfer(initialization: fixture.initialization(fixture.hvcC + fixture.colr(16))) == 16)
        #expect(DashStreams.transfer(initialization: fixture.initialization(fixture.colr(18))) == 18)
        #expect(DashStreams.transfer(initialization: fixture.initialization(fixture.colr(1))) == 1)
        // No colr box, or one that says "unspecified": the parameter sets' VUI says PQ.
        #expect(DashStreams.transfer(initialization: fixture.initialization(fixture.hvcC)) == 16)
        #expect(DashStreams.transfer(initialization: fixture.initialization(fixture.colr(2) + fixture.hvcC)) == 16)
        #expect(DashStreams.transfer(initialization: fixture.initialization([])) == nil)
        #expect(DashStreams.transfer(initialization: Data([0, 0, 0, 200] + Array("moov".utf8) + [0, 0])) == nil)
    }

    /// The highest-bandwidth audio's index failing used to leave the stream with no audio group at
    /// all, even when a lower rendition was reachable. It falls back in descending order.
    @Test func unreachableBestAudioFallsBackToTheNextRendition() async throws {
        let fixture = HDRFixture()
        let head = fixture.initialization(fixture.colr(1))
        let file = head + fixture.sidx
        DashFileProtocol.files = ["/video.m4s": file, "/audio-low.m4s": file]
        func item(_ id: Int, _ codecs: String, _ bandwidth: Int, _ path: String, video: Bool = false) -> JSONValue {
            var fields: [String: JSONValue] = ["id": .number(Double(id)), "codecs": .string(codecs), "bandwidth": .number(Double(bandwidth)),
                                               "urls": .array([.string("https://dash.example\(path)")]),
                                               "initialization": .string("0-\(head.count - 1)"),
                                               "indexRange": .string("\(head.count)-\(file.count - 1)")]
            if video { fields["width"] = .number(1920); fields["height"] = .number(1080) }
            return .object(fields)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DashFileProtocol.self]
        let master = try #require(try await DashStreams.stream(
            ["video": .array([item(80, "avc1.640032", 5_000_000, "/video.m4s", video: true)]),
             "audio": .array([item(30280, "mp4a.40.2", 192_000, "/audio-missing.m4s"),
                              item(30232, "mp4a.40.5", 64_000, "/audio-low.m4s")])],
            headers: [:], danmaku: nil, session: URLSession(configuration: configuration)))
        let text = try #require(PlaylistStore.shared.playlist(master.deletingLastPathComponent().appendingPathComponent("master.m3u8")))
        #expect(text.contains("TYPE=AUDIO"))
        #expect(text.contains("mp4a.40.5") && !text.contains("mp4a.40.2"))
        #expect(PlaylistStore.shared.sources(master).first?.audio.map(\.path) == ["/audio-low.m4s"])
    }

    @Test func representationsReadThePlayResultAndKeepOneCodecPerQuality() throws {
        func stream(_ quality: Int, _ codecs: String, range: String = "SDR") -> Representation? {
            Representation(["id": .number(Double(quality)), "label": .string("Q\(quality)"), "codecs": .string(codecs), "width": .number(1920), "height": .number(1080),
                            "bandwidth": .number(1000), "frameRate": .string("30000/1001"), "range": .string(range),
                            "urls": .array([.string("https://a.example/v.m4s"), .string("ftp://b.example/v")]),
                            "initialization": .string("0-999"), "indexRange": .string("1000-1500")])
        }
        let item = try #require(stream(80, "avc1.640032"))
        #expect(item.urls.map(\.absoluteString) == ["https://a.example/v.m4s"] && item.label == "Q80")
        #expect(item.index == 1000...1500 && item.initialization == 0...999)
        #expect(abs((item.frameRate ?? 0) - 29.97) < 0.01)
        #expect(stream(80, "") == nil)
        // AVC labelled HDR is left out; HEVC and AV1 only where hardware decodes them.
        let chosen = DashStreams.choose([item, stream(80, "hev1.1.6.L150.90")!, stream(64, "avc1.64001F")!, stream(125, "avc1.640033", range: "PQ")!, stream(32, "mp4a")!])
        #expect(chosen.map(\.quality) == [80, 64])
    }

    @Test func segmentBaseOnAnAdaptationSetIsInheritedAndOwnRangesOverride() throws {
        let manifest = """
        <MPD mediaPresentationDuration="PT60S"><Period>
          <AdaptationSet mimeType="video/mp4" codecs="avc1.640032">
            <SegmentBase indexRange="1000-1500"><Initialization range="0-999"/></SegmentBase>
            <Representation id="80" bandwidth="1000" width="1920" height="1080"><BaseURL>https://cdn.example/v80.m4s</BaseURL></Representation>
            <Representation id="64" bandwidth="500" width="1280" height="720">
              <BaseURL>https://cdn.example/v64.m4s</BaseURL>
              <SegmentBase indexRange="2000-2500"><Initialization range="0-499"/></SegmentBase>
            </Representation>
            <Representation id="32" bandwidth="250" width="640" height="360">
              <BaseURL>https://cdn.example/v32.m4s</BaseURL>
              <SegmentBase><Initialization range="0-249"/></SegmentBase>
            </Representation>
          </AdaptationSet>
        </Period></MPD>
        """
        let dash = try #require(DashManifest.dash(Data(manifest.utf8), url: URL(string: "https://cdn.example/manifest.mpd")!))
        let video = try #require(dash["video"]?.array?.compactMap { $0.object })
        #expect(video.count == 3)
        // Inherited whole, overridden whole, and overridden in one range only.
        #expect(video[0]["indexRange"]?.string == "1000-1500" && video[0]["initialization"]?.string == "0-999")
        #expect(video[1]["indexRange"]?.string == "2000-2500" && video[1]["initialization"]?.string == "0-499")
        #expect(video[2]["indexRange"]?.string == "1000-1500" && video[2]["initialization"]?.string == "0-249")
    }
}

/// An HEVC initialization section, as a 10-bit HDR10 encode writes it (parameter sets from x265 with
/// transfer=smpte2084), with or without a `colr` box, and a one-fragment `sidx` to follow it.
private struct HDRFixture {
    func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: (body.count + 8) >> $0) } + Array(type.utf8) + body
    }
    func hex(_ text: String) -> [UInt8] {
        stride(from: 0, to: text.count, by: 2).map { UInt8(text.dropFirst($0).prefix(2), radix: 16)! }
    }
    func colr(_ transfer: UInt8) -> [UInt8] { box("colr", Array("nclx".utf8) + [0, 9, 0, transfer, 0, 9, 0]) }
    var hvcC: [UInt8] {
        let sets = [(32, "40010c01ffff02200000030090000003000003003c959809"),
                    (33, "42010102200000030090000003000003003ca00a080f1365959a4932bc05a84880482000000300200000030321"),
                    (34, "4401c172b46240")]
        return box("hvcC", hex("0102200000009000000000003cf000fcfdfafa00000f") + [UInt8(sets.count)] + sets.flatMap { type, text in
            let nal = hex(text)
            return [UInt8(0x80 | type), 0, 1, UInt8(nal.count >> 8), UInt8(nal.count & 0xff)] + nal
        })
    }
    func initialization(_ entry: [UInt8]) -> Data {
        let stsd = box("stsd", [0, 0, 0, 0, 0, 0, 0, 1] + box("hvc1", [UInt8](repeating: 0, count: 78) + entry))
        return Data(box("ftyp", Array("isom".utf8) + [0, 0, 2, 0]) + box("moov", box("trak", box("mdia", box("minf", box("stbl", stsd))))))
    }
    var sidx: Data {
        var box: [UInt8] = []
        func u32(_ value: Int) { box += [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        u32(44); box += Array("sidx".utf8); u32(0); u32(1); u32(1000); u32(0); u32(0); box += [0, 0, 0, 1]
        u32(100_000); u32(2000); u32(0x9000_0000)
        return Data(box)
    }
}

/// Answers range requests from `files`, by path.
private final class DashFileProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var files: [String: Data] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let file = Self.files[url.path],
              let match = (request.value(forHTTPHeaderField: "Range") ?? "").firstMatch(of: /bytes=(\d+)-(\d+)/),
              let start = Int(match.1), let end = Int(match.2), start <= end, end < file.count else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: ["Content-Range": "bytes \(start)-\(end)/\(file.count)"])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: file.subdata(in: start..<end + 1))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
