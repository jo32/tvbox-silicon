import AVFoundation
import CommonCrypto
import Foundation
import Network
import os
import Testing
import VideoToolbox
@testable import TVCore

// The repackager keeps three files open; tests opening more at once would close each other's.
@Suite(.serialized) struct RemuxTests {
    private typealias Stream = RemuxPlan.Stream

    @Test func containersAreKnownByTheirFirstBytes() {
        #expect(Remux.handles(Data([0x1A, 0x45, 0xDF, 0xA3, 0, 0, 0, 0])))
        #expect(Remux.handles(Data("RIFF\0\0\0\0AVI LIST".utf8)))
        #expect(Remux.handles(Data("FLV\u{1}\u{5}".utf8)))
        #expect(Remux.handles(Data([0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11])))
        #expect(Remux.handles(Data(".RMF\0\0\0\u{12}".utf8)))
        #expect(Remux.handles(Data([0, 0, 1, 0xBA, 0x44, 0, 4, 0])))
        // MP4, WAV and MPEG-TS play without it.
        #expect(!Remux.handles(Data([0, 0, 0, 0x20, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D])))
        #expect(!Remux.handles(Data("RIFF\0\0\0\0WAVEfmt ".utf8)))
        #expect(!Remux.handles(Data(repeating: 0x47, count: 16)))
        #expect(Remux.handles(name: "第1集.MKV") && Remux.handles(name: "a.rmvb") && !Remux.handles(name: "a.mp4"))
        #expect(CloudFile.playsOriginal("a.mkv") && CloudFile.playsOriginal("a.mp4") && !CloudFile.playsOriginal("a.ape"))
    }

    /// Memory short, a 4K film's pictures go before its sound, and one played doesn't come back for a subtitle (#10328).
    @Test func picturesGoFirstAndAreMadeOnce() {
        let order = [(true, false, 3), (true, false, 40), (true, true, 40), (false, false, 5), (false, true, 5)]
            .map { RemuxSession.evictionOrder(served: $0.0, sound: $0.1, distance: $0.2) }
        #expect(order.indices.sorted { order[$0] < order[$1] } == [1, 0, 2, 3, 4])
        #expect(RemuxSession.makesWhole(7, pictured: [], asked: false))
        #expect(!RemuxSession.makesWhole(7, pictured: [7], asked: false))
        #expect(RemuxSession.makesWhole(7, pictured: [7], asked: true))
    }

    @Test func segmentsHandOutTheirBytesInBoundedReads() async throws {
        let segment = RemuxSegment()
        let pieces = (0..<100).map { piece in Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0 * 7 + piece) }) }
        let whole = pieces.reduce(into: Data()) { $0.append($1) }
        // A reader waiting for bytes gets them as they are written.
        let waiting = Task { try await segment.next(after: 0, cancelled: { false }) }
        try await Task.sleep(for: .milliseconds(50))
        segment.append(pieces[0])
        let early = try await waiting.value
        #expect(early == pieces[0])
        for piece in pieces.dropFirst() { segment.append(piece) }
        segment.finish()
        #expect(segment.count == whole.count)
        #expect(segment.bytes == whole)
        // A segment made ahead is read in bounded parts, never copied whole, from wherever a request starts.
        for start in [0, 12_345, 40_000, whole.count - 1] {
            var offset = start, read = Data()
            while let bytes = try await segment.next(after: offset, cancelled: { false }) {
                #expect(bytes.count <= RemuxSegment.readSize + 40_000)
                read.append(bytes)
                offset += bytes.count
            }
            #expect(read == whole[start...])
        }
    }

    @Test func whatAppleDevicesDecodeIsCopied() throws {
        let streams = [
            Stream(index: 0, kind: .video, codec: "h264", width: 1920, height: 1080, frameRate: 23.976),
            Stream(index: 1, kind: .audio, codec: "aac", profile: 1, channels: 2),
            Stream(index: 2, kind: .audio, codec: "ac3", channels: 6),
            Stream(index: 3, kind: .audio, codec: "dts", channels: 6),
            Stream(index: 4, kind: .audio, codec: "mp3", channels: 2),
            Stream(index: 5, kind: .audio, codec: "opus", channels: 1),
            Stream(index: 6, kind: .subtitle, codec: "subrip", isText: true),
            Stream(index: 7, kind: .subtitle, codec: "hdmv_pgs_subtitle"),
            Stream(index: 8, kind: .other, codec: "ttf"),
        ]
        let plan = try #require(RemuxPlan.make(streams: streams, keyframes: [], start: 0, duration: 60_000_000, size: 0, device: .init()))
        #expect(plan.tracks.map(\.stream.index) == [0, 1, 2, 3, 4, 5, 6])
        #expect(plan.tracks.map(\.mode) == [.copy, .copy, .copy, .aac, .aac, .aac, .copy])
        #expect(plan.tracks.map(\.channels) == [0, 0, 0, 6, 2, 1, 0])
        #expect(plan.tracks[3].bitRate == 384_000 && plan.tracks[4].bitRate == 160_000)
        // Where the AAC encoder refuses 5.1 (iOS 17: "fmt?"), surround is converted to stereo instead of failing (#1299).
        #expect(RemuxPlan.surroundAAC)
        let stereo = RemuxPlan.audioTrack(streams[3], surround: false)
        #expect(stereo.mode == .aac && stereo.channels == 2 && stereo.bitRate == 160_000 && RemuxPlan.channels(stereo) == "2")
        #expect(RemuxPlan.audioTrack(streams[2], surround: false).mode == .copy)
        // Lossless sound stays lossless and keeps its channels (FLAC); DTS is lossless as DTS-HD Master Audio only.
        let trueHD = RemuxPlan.audioTrack(Stream(index: 1, kind: .audio, codec: "truehd", channels: 8))
        #expect(trueHD.mode == .flac && trueHD.channels == 8 && RemuxPlan.channels(trueHD) == "8" && RemuxPlan.format(trueHD) == "TrueHD 7.1")
        #expect(RemuxPlan.audioTrack(Stream(index: 1, kind: .audio, codec: "dts", profile: 60, channels: 6)).mode == .flac)
        #expect(RemuxPlan.audioTrack(Stream(index: 1, kind: .audio, codec: "pcm_bluray", channels: 2)).mode == .flac)
        #expect(RemuxPlan.audioTrack(Stream(index: 1, kind: .audio, codec: "dts", profile: 50, channels: 8)).channels == 6)
        let folded = RemuxPlan.audioTrack(Stream(index: 1, kind: .audio, codec: "truehd", channels: 8), lossless: false)
        #expect(folded.mode == .aac && folded.channels == 6)
        // A sound of a codec FFmpeg doesn't know is left out instead of failing every segment (#4832).
        let unknown = [streams[0], Stream(index: 1, kind: .audio, codec: "none", channels: 6), streams[2]]
        let kept = try #require(RemuxPlan.make(streams: unknown, keyframes: [], start: 0, duration: 60_000_000, size: 0, device: .init()))
        #expect(kept.tracks.map(\.stream.index) == [0, 2])
        // No picture, nothing to play.
        #expect(RemuxPlan.make(streams: [streams[1]], keyframes: [], start: 0, duration: 1, size: 0, device: .init()) == nil)
    }

    @Test func onlyPicturesTheDeviceCantDecodeAreConverted() {
        let device = RemuxPlan.Device(hevc: true, av1: false, hevcEncoder: true)
        func mode(_ stream: Stream, _ device: RemuxPlan.Device = device) -> RemuxPlan.Mode { RemuxPlan.videoTrack(stream, device: device).mode }
        #expect(mode(Stream(index: 0, kind: .video, codec: "hevc", width: 3840, height: 2160, bitDepth: 10, colorTransfer: 16)) == .copy)
        #expect(mode(Stream(index: 0, kind: .video, codec: "h264", width: 1920, height: 1080, bitDepth: 10)) == .hevc)
        #expect(mode(Stream(index: 0, kind: .video, codec: "h264", width: 1920, height: 1080, chroma: 422)) == .h264)
        #expect(mode(Stream(index: 0, kind: .video, codec: "vp9", width: 1920, height: 1080)) == .h264)
        #expect(mode(Stream(index: 0, kind: .video, codec: "vp9", width: 3840, height: 2160, bitDepth: 10, colorTransfer: 16)) == .hevc)
        #expect(mode(Stream(index: 0, kind: .video, codec: "av1", width: 1920, height: 1080)) == .h264)
        #expect(mode(Stream(index: 0, kind: .video, codec: "av1", width: 1920, height: 1080), .init(hevc: true, av1: true)) == .copy)
        // Without HEVC hardware (Apple TV HD), HEVC is converted and 10-bit pictures become 8-bit H.264.
        #expect(mode(Stream(index: 0, kind: .video, codec: "hevc", width: 1920, height: 1080, bitDepth: 10), .init(hevc: false, hevcEncoder: false)) == .h264)
        // Dolby Vision 5 keeps its own sample entry, 8 its HDR10 base with the configuration, 7 becomes 8.1.
        let vision = { (profile: Int) in RemuxPlan.videoTrack(Stream(index: 0, kind: .video, codec: "hevc", width: 3840, height: 2160, bitDepth: 10, doviProfile: profile), device: device).dolbyVision }
        #expect(vision(5) == .dvh1 && vision(8) == .hvc1 && vision(7) == .profile81 && vision(4) == .drop && vision(-1) == .drop)
        // Where AVPlayer shows no HDR, HDR10 and HLG pictures are converted to SDR and declared so.
        let sdr = RemuxPlan.Device(hevc: true, av1: false, hevcEncoder: true, hdr: false)
        let hdr10 = Stream(index: 0, kind: .video, codec: "hevc", width: 3840, height: 1608, bitDepth: 10, frameRate: 25, colorTransfer: 16)
        let mapped = RemuxPlan.videoTrack(hdr10, device: sdr)
        #expect(mapped.mode == .hevc && mapped.toneMap && mapped.bitRate > 0 && mapped.width == 0)
        var small = sdr
        (small.toneMapWidth, small.toneMapHeight) = (1920, 1080)
        let shrunk = RemuxPlan.videoTrack(hdr10, device: small)
        #expect(shrunk.width == 1920 && shrunk.height == 804 && shrunk.bitRate < mapped.bitRate)
        #expect(RemuxPlan(tracks: [shrunk], bounds: [0, 1_000_000]).masterPlaylist(codecs: [:]).contains("RESOLUTION=1920x804"))
        #expect(RemuxPlan(tracks: [mapped], bounds: [0, 1_000_000]).videoRange == "SDR")
        #expect(RemuxPlan(tracks: [RemuxPlan.videoTrack(hdr10, device: device)], bounds: [0, 1_000_000]).videoRange == "PQ")
        #expect(!RemuxPlan.videoTrack(Stream(index: 0, kind: .video, codec: "hevc", width: 3840, height: 2160, bitDepth: 10), device: sdr).toneMap)
        // Dolby Vision 5 is reshaped and converted to SDR as well, whether its stream says PQ or nothing: it's no
        // longer Dolby Vision, nor HDR. Where HDR shows, it's served as it is.
        for transfer in [16, 2] {
            let stream = Stream(index: 0, kind: .video, codec: "hevc", width: 3840, height: 2160, bitDepth: 10, frameRate: 59.94, colorTransfer: transfer, doviProfile: 5)
            let track = RemuxPlan.videoTrack(stream, device: small)
            let plan = RemuxPlan(tracks: [track], bounds: [0, 1_000_000])
            #expect(track.toneMap && track.mode == .hevc && track.dolbyVision == .drop && track.width == 1920 && track.height == 1080)
            #expect(plan.videoRange == "SDR" && !plan.isDolbyVision && plan.masterPlaylist(codecs: [:]).contains("VIDEO-RANGE=SDR"))
            let kept = RemuxPlan(tracks: [RemuxPlan.videoTrack(stream, device: device)], bounds: [0, 1_000_000])
            #expect(!kept.tracks[0].toneMap && kept.tracks[0].mode == .copy && kept.isDolbyVision && kept.videoRange == "PQ")
            // A device that refused Dolby Vision converts it, and still shows HDR10 as it is.
            var noVision = device
            noVision.dolbyVision = false
            #expect(RemuxPlan.videoTrack(stream, device: noVision).toneMap && !RemuxPlan.videoTrack(hdr10, device: noVision).toneMap)
        }
        #expect(!RemuxPlan(tracks: [mapped], bounds: [0, 1_000_000]).isDolbyVision)
        let converted = RemuxPlan.videoTrack(Stream(index: 0, kind: .video, codec: "mpeg4", width: 720, height: 404, frameRate: 25, bitRate: 1_200_000), device: device)
        #expect(converted.bitRate == 1_500_000)
    }

    @Test func segmentsRunFromKeyframeToKeyframe() {
        let keys = stride(from: Int64(0), to: 20_000_000, by: 2_000_000).map { $0 }
        #expect(RemuxPlan.segmentBounds(keyframes: keys, start: 0, duration: 20_000_000, copied: true)
                == [0, 4_000_000, 8_000_000, 12_000_000, 16_000_000, 20_000_000])
        // A last second joins the segment before it.
        #expect(RemuxPlan.segmentBounds(keyframes: keys, start: 0, duration: 17_000_000, copied: true)
                == [0, 4_000_000, 8_000_000, 12_000_000, 17_000_000])
        // An index that stops early (FLV, Matroska without Cues): even segments a GOP and a half long.
        let early = RemuxPlan.segmentBounds(keyframes: [0, 10_000_000], start: 0, duration: 180_000_000, copied: true)
        #expect(early.first == 0 && early.last == 180_000_000 && zip(early.dropFirst(), early).allSatisfy { $0 - $1 == 12_000_000 })
        #expect(RemuxPlan.segmentBounds(keyframes: [], start: 1_400_000, duration: 13_000_000, copied: false) == [1_400_000, 7_400_000, 14_400_000])
        // A Blu-ray title's transport stream lists a few keyframes at the start and one near the end: that is no index,
        // and the title gets even segments, not a single 45-minute one that a resume reads from the start.
        let sparse: [Int64] = [0, 1_001_000, 2_002_000, 2_721_000_000]
        #expect(!RemuxPlan.startsAtKeyframes(keyframes: sparse, start: 0, duration: 2_722_000_000))
        let title = RemuxPlan.segmentBounds(keyframes: sparse, start: 0, duration: 2_722_000_000, copied: true)
        #expect(title.count == 228 && title.last == 2_722_000_000 && zip(title.dropFirst(), title).allSatisfy { $0 - $1 <= 12_000_000 })
    }

    @Test func playlistsDescribeEveryTrack() throws {
        let streams = [
            Stream(index: 0, kind: .video, codec: "h264", width: 1920, height: 1080, frameRate: 23.976),
            Stream(index: 1, kind: .audio, codec: "aac", profile: 1, channels: 2, language: "chi", isDefault: true),
            Stream(index: 2, kind: .audio, codec: "eac3", channels: 6, language: "eng", title: "English"),
            Stream(index: 3, kind: .audio, codec: "eac3", profile: 30, channels: 6, language: "eng", title: "English"),
            Stream(index: 4, kind: .subtitle, codec: "ass", language: "chi", title: "简体", isForced: true, isText: true),
        ]
        let plan = try #require(RemuxPlan.make(streams: streams, keyframes: [0, 5_000_000, 10_000_000], start: 0, duration: 12_000_000, size: 9_000_000, device: .init()))
        let master = plan.masterPlaylist(codecs: [0: "avc1.640028", 1: "mp4a.40.2", 2: "ec-3", 3: "ec-3"])
        #expect(master.contains(#"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="#))
        #expect(master.contains(#"LANGUAGE="zh",DEFAULT=YES,AUTOSELECT=YES,CHANNELS="2",URI="1.m3u8""#))
        #expect(master.contains(#"NAME="English",LANGUAGE="en",DEFAULT=NO,AUTOSELECT=YES,CHANNELS="6",URI="2.m3u8""#))
        #expect(master.contains(#"NAME="English (2)""#))
        // Dolby Atmos (E-AC-3 JOC) is "16/JOC", as Apple's HLS authoring spec has it.
        #expect(master.contains(#"DEFAULT=NO,AUTOSELECT=YES,CHANNELS="16/JOC",URI="3.m3u8""#))
        #expect(RemuxPlan.displayName(.init(stream: Stream(index: 3, kind: .audio, codec: "eac3", profile: 30, channels: 6))) == "E-AC-3 5.1 Atmos")
        #expect(RemuxPlan.displayName(.init(stream: Stream(index: 2, kind: .audio, codec: "eac3", channels: 6))) == "E-AC-3 5.1")
        #expect(master.contains(#"TYPE=SUBTITLES,GROUP-ID="subtitles",NAME="简体",LANGUAGE="zh",DEFAULT=NO,AUTOSELECT=YES,FORCED=YES,URI="4.m3u8""#))
        #expect(master.contains(#"CODECS="avc1.640028,mp4a.40.2,ec-3",RESOLUTION=1920x1080,FRAME-RATE=23.976,VIDEO-RANGE=SDR,AUDIO="audio",SUBTITLES="subtitles""#))
        #expect(master.contains("AVERAGE-BANDWIDTH=6000000"))
        // A failure report carries the picture's attributes, and only those (#769).
        #expect(RemuxPlan.variantSummary(master) == #"CODECS="avc1.640028,mp4a.40.2,ec-3",RESOLUTION=1920x1080,FRAME-RATE=23.976,VIDEO-RANGE=SDR"#)
        #expect(RemuxPlan.variantSummary("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,CODECS=\"dvh1.05.09,ec-3\",FRAME-RATE=59.940,VIDEO-RANGE=PQ\n0.m3u8\n")
                == #"CODECS="dvh1.05.09,ec-3",FRAME-RATE=59.940,VIDEO-RANGE=PQ"#)
        #expect(RemuxPlan.variantSummary("#EXTM3U\n") == nil)
        #expect(master.hasSuffix("\n0.m3u8\n"))
        let video = plan.mediaPlaylist(track: 0)
        #expect(video.contains("#EXT-X-TARGETDURATION:5\n") && video.contains(#"#EXT-X-MAP:URI="0.mp4""#))
        #expect(plan.bounds == [0, 5_000_000, 10_000_000, 12_000_000])
        #expect(video.contains("#EXTINF:5.000000,\n0-0.m4s\n#EXTINF:5.000000,\n0-1.m4s\n#EXTINF:2.000000,\n0-2.m4s\n#EXT-X-ENDLIST\n"))
        let subtitles = plan.mediaPlaylist(track: 4)
        #expect(!subtitles.contains("EXT-X-MAP") && subtitles.contains("\n4-1.vtt\n"))
    }

    @Test func codecStringsComeFromTheDecoderConfiguration() {
        #expect(RemuxPlan.avcCodec(Data([1, 0x64, 0x00, 0x28, 0xFF])) == "avc1.640028")
        let main10 = Data([1, 0x02, 0x20, 0, 0, 0, 0xB0, 0, 0, 0, 0, 0, 123])
        #expect(RemuxPlan.hevcCodec(main10) == "hvc1.2.4.L123.B0")
        let main = Data([1, 0x01, 0x60, 0, 0, 0, 0x90, 0, 0, 0, 0, 0, 93])
        #expect(RemuxPlan.hevcCodec(main) == "hvc1.1.6.L93.90")
        // Dolby Vision 8.1 at level 6: profile 8, level 6, compatibility 1.
        let vision = Data([1, 0, 8 << 1, 6 << 3 | 0b101, 1 << 4])
        #expect(RemuxPlan.doviCodec(vision)?.codec == "dvh1.08.06" && RemuxPlan.doviCodec(vision)?.compatibility == 1)
        #expect(RemuxPlan.av1Codec(Data([0x81, 0x08, 0x40])) == "av01.0.08M.10")
        // A box is found by its type after a plausible size.
        let initialization = Data([0, 0, 0, 12]) + Data("avcC".utf8) + Data([1, 0x4D, 0x40, 0x1F])
        #expect(RemuxPlan.box("avcC", in: Data("junk".utf8) + initialization) == Data([1, 0x4D, 0x40, 0x1F]))
    }

    @Test func subtitlesBecomeWebVTT() {
        #expect(RemuxPlan.cueText(Data("<i>Hello</i> & <font color=\"red\">you</font>\r\n{\\an8}<B>there</B> 1 < 2".utf8), codec: "subrip")
                == "<i>Hello</i> &amp; you\n<b>there</b> 1 &lt; 2")
        #expect(RemuxPlan.cueText(Data("3,0,Default,,0,0,0,,{\\an8\\b1}你好\\N世界, 再见".utf8), codec: "ass") == "你好\n世界, 再见")
        #expect(RemuxPlan.cueText(Data("3,0,Default,,0,0,0,,{\\p1}m 0 0 l 100 0".utf8), codec: "ass") == nil)
        #expect(RemuxPlan.cueText(Data([0, 5]) + Data("Hi <3".utf8), codec: "mov_text") == "Hi &lt;3")
        #expect(RemuxPlan.cueText(Data("  \n ".utf8), codec: "subrip") == nil)
        let text = RemuxPlan.webVTT([.init(start: 61_500_000, end: 63_000_000, text: "B"), .init(start: 500_000, end: 2_000_000, text: "A")], offset: 10_000_000)
        #expect(text == "WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:900000,LOCAL:00:00:00.000\n\n00:00:00.500 --> 00:00:02.000\nA\n\n00:01:01.500 --> 00:01:03.000\nB\n")
        #expect(RemuxPlan.languageTag("chi") == "zh" && RemuxPlan.languageTag("und") == nil && RemuxPlan.languageTag("") == nil && RemuxPlan.languageTag("en") == "en")
    }

    @Test func subtitleFilesBecomeCues() throws {
        // SubRip in GB 18030, as Chinese subtitle files often are, with a cue number and a timing without hours.
        let srt = "1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>你好</i>\r\n世界\r\n\r\n2\r\n01:02,250 --> 01:04,000\r\nA & B\r\n"
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let gb = try #require(srt.data(using: encoding))
        #expect(String(data: gb, encoding: .utf8) == nil)
        #expect(SubtitleFile.cues(gb) == [.init(start: 1_500_000, end: 3_000_000, text: "<i>你好</i>\n世界"),
                                         .init(start: 62_250_000, end: 64_000_000, text: "A &amp; B")])
        let vtt = "WEBVTT\n\nNOTE made by hand\n\nintro\n00:00:00.250 --> 00:00:01.000 line:90%\n<c.yellow>Hi</c>\n"
        #expect(SubtitleFile.cues(Data([0xEF, 0xBB, 0xBF]) + Data(vtt.utf8)) == [.init(start: 250_000, end: 1_000_000, text: "<c.yellow>Hi</c>")])
        let ass = """
        [Script Info]
        ScriptType: v4.00+

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:05.10,0:00:07.00,Default,,0,0,0,,{\\an8}第二句\\N, 还有
        Dialogue: 0,0:00:02.00,0:00:04.00,Default,,0,0,0,,第一句
        Dialogue: 0,0:00:03.00,0:00:04.00,Sign,,0,0,0,,{\\p1}m 0 0 l 100 0
        """
        #expect(SubtitleFile.cues(Data(ass.utf8), format: "text/x-ssa") == [.init(start: 2_000_000, end: 4_000_000, text: "第一句"),
                                                                            .init(start: 5_100_000, end: 7_000_000, text: "第二句\n, 还有")])
        #expect(SubtitleFile.cues(Data("not a subtitle".utf8)).isEmpty)
        // A play result's `subs`: entries without an HTTP address are left out.
        let subs = JSONValue.array([
            .object(["name": .string("末世行者.chs.srt"), "url": .string("http://127.0.0.1:9978/proxy?do=quark&type=sub"), "lang": .string("chs"),
                     "format": .string("application/x-subrip")]),
            .object(["url": .string("https://cdn.example.com/a.ass")]),
            .object(["name": .string("bad"), "url": .string("file:///etc/passwd")]),
        ])
        let parsed = ExternalSubtitle.parse(subs)
        #expect(parsed.map(\.name) == ["末世行者.chs.srt", "a.ass"] && parsed[0].language == "chs" && parsed[0].format == "application/x-subrip")
    }

    /// A streaming service's file with every language: its Chinese subtitles came after the sixteenth and were left out (#9595).
    @Test func everyLanguageOfAStreamingFileIsOffered() throws {
        var streams = [Stream(index: 0, kind: .video, codec: "hevc", width: 3840, height: 2160), Stream(index: 1, kind: .audio, codec: "eac3", channels: 6)]
        let languages = ["eng", "spa", "fre", "ger", "ita", "por", "pol", "tur", "ara", "heb", "hin", "tam", "tel", "ind", "may", "fil", "tha", "kor", "chi", "chi", "jpn"]
        for (offset, language) in languages.enumerated() {
            streams.append(Stream(index: offset + 2, kind: .subtitle, codec: "subrip", language: language, isText: true))
        }
        let plan = try #require(RemuxPlan.make(streams: streams, keyframes: [0, 4_000_000], start: 0, duration: 8_000_000, size: 0, device: .init()))
        #expect(plan.tracks.filter { $0.kind == .subtitle }.map(\.stream.language) == languages)
        // Each has a name of its own in the player's menu.
        #expect(Set(plan.subtitleNames().values).count == languages.count)
    }

    @Test func subtitleFilesJoinThePlan() throws {
        let streams = [Stream(index: 0, kind: .video, codec: "h264", width: 1920, height: 1080), Stream(index: 1, kind: .audio, codec: "aac", channels: 2)]
        var plan = try #require(RemuxPlan.make(streams: streams, keyframes: [0, 4_000_000, 8_000_000], start: 0, duration: 12_000_000, size: 0, device: .init()))
        let cue = { (start: Int64) in RemuxPlan.Cue(start: start, end: start + 500_000, text: "\(start)") }
        let added = plan.addSubtitles([.init(name: "末世行者.chs.srt", language: "chs", cues: [cue(1_000_000)]),
                                       .init(name: "末世行者.英文.srt", language: "英文", cues: [cue(1_000_000)])])
        #expect(added == [2, 3] && plan.tracks[2].stream.index < 0 && plan.tracks[2].kind == .subtitle)
        let master = plan.masterPlaylist(codecs: [:])
        // The file has no subtitles of its own, so the first file's are on; a language HLS can't take is left out.
        #expect(master.contains(#"TYPE=SUBTITLES,GROUP-ID="subtitles",NAME="末世行者.chs.srt",LANGUAGE="zh-Hans",DEFAULT=YES"#))
        #expect(master.contains(#"NAME="末世行者.英文.srt",DEFAULT=NO"#) && master.contains(#"SUBTITLES="subtitles""#))
        #expect(plan.mediaPlaylist(track: 2).contains("2-0.vtt"))
        // Each cue goes to every segment it shows in (3.9 s runs into the second); the first and last take what lies
        // outside the picture.
        let cues = [cue(-2_000_000), cue(3_900_000), cue(4_000_000), cue(11_000_000), cue(20_000_000)]
        #expect(plan.segments == 3)
        #expect(plan.cues(cues, segment: 0).map(\.start) == [-2_000_000, 3_900_000])
        #expect(plan.cues(cues, segment: 1).map(\.start) == [3_900_000, 4_000_000])
        #expect(plan.cues(cues, segment: 2).map(\.start) == [11_000_000, 20_000_000])
        // A long line from 2 s to 13 s shows in all three, whole.
        let long = RemuxPlan.Cue(start: 2_000_000, end: 13_000_000, text: "long")
        #expect((0..<3).allSatisfy { plan.cues([long], segment: $0) == [long] })
        // One ending exactly where a segment begins isn't in it.
        #expect(plan.cues([RemuxPlan.Cue(start: 3_000_000, end: 4_000_000, text: "x")], segment: 1).isEmpty)
    }

    // MARK: - Playing through FFmpeg

    private func fixture(_ name: String) throws -> URL {
        let ext = (name as NSString).pathExtension
        return try #require(Bundle.module.url(forResource: (name as NSString).deletingPathExtension, withExtension: ext, subdirectory: "Fixtures"))
    }

    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200, "\(url.lastPathComponent)")
        return data
    }

    private func ready(_ url: URL) async -> (status: AVPlayerItem.Status, duration: Double) {
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        for _ in 0..<100 where item.status == .unknown { try? await Task.sleep(for: .milliseconds(100)) }
        let result = (item.status, item.duration.seconds)
        player.replaceCurrentItem(with: nil)
        return result
    }

    /// Automatic can still play the source directly if AVPlayer rejects the master playlist (#8023).
    @Test func refusedMasterLeavesTheOriginalFileReadableForMPV() async throws {
        let file = try fixture("remux-copy.mkv")
        let url = try await Remux.open(try Remux.fileSource(file))
        defer { Remux.stop(url) }
        _ = try await fetch(url)
        let source = try #require(Remux.handOff(url))
        #expect(!Remux.isRemuxed(url))
        #expect(Remux.handOff(url) == nil)
        let head = try await source.read(at: 0, count: 256)
        await source.close()
        let original = try Data(contentsOf: file)
        #expect(head == original.prefix(256))
    }

    @Test func matroskaPlaysCopiedThroughHLS() async throws {
        let url = try await Remux.open(try Remux.fileSource(fixture("remux-copy.mkv")))
        defer { Remux.stop(url) }
        #expect(Remux.isRemuxed(url) && url.lastPathComponent == "master.m3u8")
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        #expect(master.contains("CODECS=\"avc1.4d400a,mp4a.40.2,ac-3\""))
        #expect(master.contains(#"NAME="Commentary",LANGUAGE="en""#) && master.contains(#"TYPE=SUBTITLES"#))
        let video = String(decoding: try await fetch(url.deletingLastPathComponent().appending(path: "0.m3u8")), as: UTF8.self)
        #expect(video.components(separatedBy: ".m4s").count - 1 == 2)
        let initialization = try await fetch(url.deletingLastPathComponent().appending(path: "0.mp4"))
        #expect(initialization.subdata(in: 4..<8) == Data("ftyp".utf8) && RemuxPlan.box("avcC", in: initialization) != nil)
        for file in ["0-0.m4s", "1-0.m4s", "2-1.m4s", "0-1.m4s"] {
            let segment = try await fetch(url.deletingLastPathComponent().appending(path: file))
            #expect(segment.count > 500 && segment.subdata(in: 4..<8) == Data("moof".utf8), "\(file)")
        }
        let cues = String(decoding: try await fetch(url.deletingLastPathComponent().appending(path: "3-0.vtt")), as: UTF8.self)
        #expect(cues.contains("00:00:00.500 --> 00:00:02.000\n<i>Hello</i> &amp; welcome"))
        let later = String(decoding: try await fetch(url.deletingLastPathComponent().appending(path: "3-1.vtt")), as: UTF8.self)
        #expect(later.contains("Second") && !later.contains("Hello"))
        let played = await ready(url)
        #expect(played.status == .readyToPlay && abs(played.duration - 8) < 0.2)
    }

    /// A segment whose bytes find no memory fails instead of trapping (TestFlight build 91 crashed in the write), and is
    /// made whole when asked for again.
    @Test func aSegmentWithoutMemoryFailsAndIsMadeAgain() async throws {
        let url = try await Remux.open(try Remux.fileSource(fixture("remux-copy.mkv")))
        defer { Remux.stop(url) }
        let session = try #require(Remux.session(url))
        let address = url.deletingLastPathComponent().appending(path: "0-0.m4s")
        session.allocator = { _ in nil }
        let (_, refused) = try await URLSession.shared.data(from: address)
        #expect((refused as? HTTPURLResponse)?.statusCode == 500)
        session.allocator = { malloc($0) }
        let segment = try await fetch(address)
        #expect(segment.count > 500 && segment.subdata(in: 4..<8) == Data("moof".utf8))
    }

    /// The segments kept stay within a quarter of the memory the app may still use, and the device's ceiling.
    @Test func theSegmentBudgetFollowsTheMemoryLeft() {
        let ceiling = 384 << 20
        #expect(RemuxSession.budget(ceiling: ceiling, available: nil) == ceiling)
        #expect(RemuxSession.budget(ceiling: ceiling, available: 4 << 30) == ceiling)
        #expect(RemuxSession.budget(ceiling: ceiling, available: 600 << 20) == 150 << 20)
        #expect(RemuxSession.budget(ceiling: ceiling, available: 100 << 20) == 48 << 20)
    }

    /// A line of the file's own subtitles that runs from one segment into the next (0.5 s to 6 s here) shows after a
    /// seek straight into the second: the segment carries it with its whole timing (#576).
    @Test func embeddedLinesCrossingSegmentsSurviveASeek() async throws {
        let url = try await Remux.open(try Remux.fileSource(fixture("remux-crossing.mkv")))
        defer { Remux.stop(url) }
        let folder = url.deletingLastPathComponent()
        // The second segment first, as a seek asks for it: the first was never made.
        let later = String(decoding: try await fetch(folder.appending(path: "3-1.vtt")), as: UTF8.self)
        #expect(later.contains("00:00:00.500 --> 00:00:06.000\n<i>Hello</i> &amp; welcome"), "\(later)")
        #expect(later.contains("Second"))
        let first = String(decoding: try await fetch(folder.appending(path: "3-0.vtt")), as: UTF8.self)
        #expect(first.contains("00:00:00.500 --> 00:00:06.000") && !first.contains("Second"))
        // The picture is untouched by the look back.
        for file in ["0-1.m4s", "0-0.m4s"] {
            let segment = try await fetch(folder.appending(path: file))
            #expect(segment.count > 500 && segment.subdata(in: 4..<8) == Data("moof".utf8), "\(file)")
        }
    }

    @Test func cuesReadTwiceCountOnce() {
        let a = RemuxPlan.Cue(start: 1, end: 2, text: "a"), b = RemuxPlan.Cue(start: 3, end: 9, text: "b")
        #expect(RemuxPlan.merged([b], [a, b]) == [a, b])
        #expect(RemuxPlan.merged([a], []) == [a])
    }

    /// iOS and tvOS take back a suspended app's listening sockets, and the address AVPlayer holds then refuses.
    @Test func aServerThatStoppedListeningListensAgain() async throws {
        let url = try await Remux.open(try Remux.fileSource(fixture("remux-copy.mkv")))
        let id = url.deletingLastPathComponent().lastPathComponent
        // Its own server, so files other tests play on the shared one keep their address.
        let server = RemuxServer()
        let stale = try await server.base()
        let fresh = try await server.base(replacing: stale)
        #expect(fresh.port != stale.port)
        // Another address that failed with it shares the new listener.
        #expect(try await server.base(replacing: stale) == fresh)
        await #expect(throws: URLError.self) { try await URLSession.shared.data(from: stale.appending(path: "\(id)/master.m3u8")) }
        let master = String(decoding: try await fetch(fresh.appending(path: "\(id)/master.m3u8")), as: UTF8.self)
        #expect(master.contains("#EXTM3U"))
        // A file closed meanwhile has no address to come back to.
        Remux.stop(url)
        #expect(try await Remux.relisten(url) == nil)
    }

    /// The listener iOS took back can still say it is ready: a stream opened then got an address that refuses (#9470).
    @Test func aNewStreamIsNotGivenAPortThatRefuses() async throws {
        let dead = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let server = RemuxServer(refuses: { url in dead.withLock { $0 == url.port } })
        let first = try await server.base()
        #expect(try await server.base() == first)
        dead.withLock { $0 = first.port }
        async let one = server.base()
        async let two = server.base()
        let (a, b) = try await (one, two)
        #expect(a.port != first.port && a == b)
        #expect(try await server.base() == a)
    }

    @Test func subtitleFilesPlayAsSubtitlesOfTheStream() async throws {
        let srt = RangeServer.add("film-\(UUID().uuidString).srt", Data("1\n00:00:07,000 --> 00:00:07,500\n从文件来的字幕\n".utf8))
        let missing = URL(string: "https://cloud.test/missing.srt")!
        let url = try await Remux.open(try Remux.fileSource(fixture("remux-copy.mkv")),
                                       subtitles: [ExternalSubtitle(name: "Chinese", url: srt, language: "chi"), ExternalSubtitle(name: "Gone", url: missing)],
                                       headers: [:], session: RangeServer.session)
        defer { Remux.stop(url) }
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        // After the file's own subtitles, which stay the default; a file that can't be read is left out.
        #expect(master.contains(#"NAME="Chinese",LANGUAGE="zh",DEFAULT=NO,AUTOSELECT=YES,FORCED=NO,URI="4.m3u8""#) && !master.contains("Gone"))
        let playlist = String(decoding: try await fetch(url.deletingLastPathComponent().appending(path: "4.m3u8")), as: UTF8.self)
        #expect(playlist.contains("4-1.vtt"))
        let first = String(decoding: try await fetch(url.deletingLastPathComponent().appending(path: "4-0.vtt")), as: UTF8.self)
        let second = String(decoding: try await fetch(url.deletingLastPathComponent().appending(path: "4-1.vtt")), as: UTF8.self)
        #expect(first.hasPrefix("WEBVTT") && !first.contains("字幕"))
        #expect(second.contains("\n从文件来的字幕\n"))
        // AVFoundation lists it with the file's own, where the player's Subtitles menu finds it.
        let group = try await AVURLAsset(url: url).loadMediaSelectionGroup(for: .legible)
        #expect(group?.options.map(\.displayName).contains("Chinese") == true && group?.options.count == 2)
    }

    @Test func foreignSubtitlesGetATranslatedTwin() async throws {
        let srt = RangeServer.add("film-\(UUID().uuidString).srt", Data("1\n00:00:07,000 --> 00:00:07,500\nWe have to leave before dawn, nobody knows the way.\n".utf8))
        let url = try await Remux.open(try Remux.fileSource(fixture("remux-copy.mkv")), subtitles: [ExternalSubtitle(name: "film.srt", url: srt)],
                                       headers: [:], session: RangeServer.session, translator: FakeTranslator())
        defer { Remux.stop(url) }
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        // The file's English track gets one. The untagged file is English by its words, so it adds none.
        let twins = master.components(separatedBy: "\n").filter { $0.contains("AUTOSELECT=NO") }
        #expect(twins.count == 1 && twins.first?.contains(#"URI="5.m3u8""#) == true)
        let first = String(decoding: try await fetch(url.deletingLastPathComponent().appending(path: "5-0.vtt")), as: UTF8.self)
        #expect(first.contains("00:00:00.500 --> 00:00:02.000\n译&lt;Hello &amp; welcome&gt;"))
        let second = String(decoding: try await fetch(url.deletingLastPathComponent().appending(path: "5-1.vtt")), as: UTF8.self)
        #expect(second.contains("译&lt;Second") && !second.contains("Hello"))
        // The track it translates is served as it was, and AVFoundation lists the twin with the others.
        let original = String(decoding: try await fetch(url.deletingLastPathComponent().appending(path: "3-0.vtt")), as: UTF8.self)
        #expect(original.contains("<i>Hello</i> &amp; welcome"))
        let group = try await AVURLAsset(url: url).loadMediaSelectionGroup(for: .legible)
        #expect(group?.options.count == 3)
        // Without a translator nothing changes.
        let plain = try await Remux.open(try Remux.fileSource(fixture("remux-copy.mkv")), subtitles: [], headers: [:], session: RangeServer.session, translator: nil)
        defer { Remux.stop(plain) }
        #expect(!String(decoding: try await fetch(plain), as: UTF8.self).contains("AUTOSELECT=NO"))
    }

    @Test func mp4FilesAreKnownByTheirFirstBytes() throws {
        #expect(Remux.isMP4(Data([0, 0, 0, 0x20, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D])))
        #expect(Remux.isMP4(try Data(contentsOf: fixture("remux-hev1.mp4")).prefix(16)))
        #expect(!Remux.isMP4(try Data(contentsOf: fixture("remux-copy.mkv")).prefix(16)))
        #expect(!Remux.isMP4(Data(repeating: 0x47, count: 16)) && !Remux.isMP4(Data("ftyp".utf8)))
    }

    /// An MP4 repackaged only for AirPlay (#2072) opens when its picture is copied, and fails, to play as it is, when
    /// the picture would be converted.
    @Test func copyingThePictureOnlyOpensWhatItCopies() async throws {
        let copied = try await Remux.open(try Remux.fileSource(fixture("remux-hev1.mp4")), copyingPicture: true)
        defer { Remux.stop(copied) }
        #expect(String(decoding: try await fetch(copied), as: UTF8.self).contains("CODECS=\"hvc1."))
        await #expect(throws: TVError.self) {
            let url = try await Remux.open(try Remux.fileSource(fixture("remux-bvc2.mp4")), copyingPicture: true)
            Remux.stop(url)
        }
    }

    @Test func picturesAVPlayerCantDecodeAreRepackagedWhenThatShowsThem() {
        #expect(Remux.showsPicture(["hev1"]) && Remux.showsPicture(["dvhe"]) && Remux.showsPicture(["vp09"]) && Remux.showsPicture(["bvc2"])
                && Remux.showsPicture(["avc3"]))
        #expect(!Remux.showsPicture([]) && !Remux.showsPicture(["av01"]) && !Remux.showsPicture(["hev1", "av01"]))
    }

    @Test func hevcTaggedHev1PlaysRepackaged() async throws {
        // AVPlayer plays this MP4's sound alone: it can't decode the picture's sample entry.
        let file = try fixture("remux-hev1.mp4")
        let track = try #require(try await AVURLAsset(url: file).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.isPlayable) == false)
        let url = try await Remux.open(try Remux.fileSource(file))
        defer { Remux.stop(url) }
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        #expect(master.contains("CODECS=\"hvc1.") && master.contains("RESOLUTION=320x180"))
        let played = await ready(url)
        #expect(played.status == .readyToPlay && abs(played.duration - 4) < 0.2)
    }

    /// H.264 that an MP4 tags `avc3` (parameter sets carried in the stream): AVPlayer played its sound over a black
    /// picture (#6633). Repackaged, it plays as `avc1` with its picture. 320x180, 4 s, made with FFmpeg's
    /// `-tag:v avc3`.
    @Test func h264TaggedAvc3PlaysRepackaged() async throws {
        let file = try fixture("remux-avc3.mp4")
        let track = try #require(try await AVURLAsset(url: file).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.isPlayable) == false)
        let url = try await Remux.open(try Remux.fileSource(file))
        defer { Remux.stop(url) }
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        #expect(master.contains("CODECS=\"avc1.") && master.contains("RESOLUTION=320x180"), "\(master)")
        let played = await picture(url)
        #expect(played.status == .readyToPlay && abs(played.duration - 4) < 0.2)
        #expect(played.size == CGSize(width: 320, height: 180) && played.video)
    }

    /// An MP4 tagged `hev1` whose hvcC lists no parameter sets, as Dolby's packager writes them (the sets are in the
    /// stream). Its initialization segment gets them from the first keyframe; copied empty, AVPlayer failed at once
    /// with CoreMedia error -4 (#769, #1644).
    @Test func hevcWhoseSettingsAreOnlyInTheStreamPlaysRepackaged() async throws {
        let file = try fixture("remux-hev1-bare.mp4")
        #expect(CloudStreams.lacksParameterSets(try Data(contentsOf: file)))
        let url = try await Remux.open(try Remux.fileSource(file))
        defer { Remux.stop(url) }
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        #expect(master.contains("CODECS=\"hvc1.") && master.contains("RESOLUTION=320x180"))
        let initialization = try await fetch(url.deletingLastPathComponent().appending(path: "0.mp4"))
        #expect(RemuxPlan.box("hvcC", in: initialization) != nil && !CloudStreams.lacksParameterSets(initialization))
        let played = await picture(url)
        #expect(played.status == .readyToPlay && abs(played.duration - 4) < 0.2)
        #expect(played.size == CGSize(width: 320, height: 180) && played.video)
    }

    /// Dolby Vision 5 in an MKV that left out its configuration (one written from a transport stream, as these are, or by
    /// tools that don't know Dolby Vision) was copied as plain HEVC, and AVPlayer showed Dolby's IPT colours as YCbCr:
    /// green and purple. The fixtures are x265's 128x72 profile 5 picture, 3 frames at 59.94 fps, Dolby's metadata in
    /// each: `-bare` with its colours unspecified, as Dolby's own files have them, `-ipt` naming IPT-C2, as x265 writes,
    /// `-pq` tagged PQ and BT.2020 instead, as a remux that dropped the configuration and named HDR10 colours leaves it.
    @Test func dolbyVisionWithoutItsConfigurationKeepsItsColours() async throws {
        for name in ["remux-dv5-bare.mkv", "remux-dv5-ipt.mkv", "remux-dv5-pq.mkv"] {
            let url = try await Remux.open(try Remux.fileSource(fixture(name)), subtitles: [], headers: [:], session: .shared, device: .init())
            defer { Remux.stop(url) }
            let master = String(decoding: try await fetch(url), as: UTF8.self)
            #expect(master.contains("CODECS=\"dvh1.05.01\"") && master.contains("VIDEO-RANGE=PQ"), "\(name): \(master)")
            let initialization = try await fetch(url.deletingLastPathComponent().appending(path: "0.mp4"))
            let dovi = try #require(RemuxPlan.box("dvcC", in: initialization), "\(name)")
            #expect(RemuxPlan.doviCodec(dovi)?.codec == "dvh1.05.01" && Remux.isDolbyVision(url), "\(name)")
            #expect(Remux.hdrPicture(url)?.dolbyVision == true, "\(name)")
            #expect(Remux.dolbyVisionSource(url)?.isDeclared == false, "\(name)")
        }
    }

    /// Dolby Vision 7 (Blu-ray: an HDR10 base, an enhancement layer Apple devices don't decode, an RPU per frame) played
    /// as its HDR10 base alone. It is served as 8.1 instead: the configuration says 8.1 on an hvc1 entry, the enhancement
    /// layer is left out, and every RPU is rewritten as dovi_tool's mode 2 does it.
    @Test func dolbyVision7IsServedAs81() async throws {
        let url = try await Remux.open(try Remux.fileSource(fixture("remux-dv7.mkv")), subtitles: [], headers: [:], session: .shared, device: .init())
        defer { Remux.stop(url) }
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        #expect(master.contains("CODECS=\"hvc1.") && master.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.01/db1p\"") && master.contains("VIDEO-RANGE=PQ"), "\(master)")
        let initialization = try await fetch(url.deletingLastPathComponent().appending(path: "0.mp4"))
        let dovi = try #require(RemuxPlan.box("dvvC", in: initialization))   // FFmpeg names a profile 8 configuration dvvC
        #expect(PlaybackInfo.dolbyVisionProfile(config: dovi) == 8 && dovi[4] >> 4 == 1 && dovi[3] & 0b111 == 0b101)
        #expect(Remux.droppedDolbyVision(url) == 7 && !Remux.isDolbyVision(url))
        // Its RPUs (a minimal layer's and a full one's by turns) carry a residual: a full enhancement layer.
        #expect(Remux.dolbyVisionSource(url).map { [$0.profile, $0.isFEL ? 1 : 0] } == [7, 1])
        // The TV is asked for Dolby Vision, not HDR10, before AVPlayer opens it (#4390).
        #expect(Remux.hdrPicture(url)?.dolbyVision == true)
        let video = String(decoding: try await fetch(url.deletingLastPathComponent().appending(path: "0.m3u8")), as: UTF8.self)
        var pictures = Data()
        for name in video.split(separator: "\n").filter({ !$0.hasPrefix("#") }) {
            pictures += try await fetch(url.deletingLastPathComponent().appending(path: String(name)))
        }
        try expect81(pictures, frames: 24)
        // AVPlayer refuses every HDR variant where it shows no HDR (a Mac without an HDR display).
        if AVPlayer.eligibleForHDRPlayback { #expect(await ready(url).status == .readyToPlay) }
    }

    /// Dolby Vision 7 whose enhancement layer, RPUs included, is a stream of its own: a UHD Blu-ray's M2TS (PID 0x1015,
    /// no record on either layer), two tracks of an MKV, Dolby's MP4 (a plain HEVC base track). The layer is found and
    /// read, so a full one plays in AetherEngine; through AVPlayer the base layer, which carries no RPUs, plays as HDR10.
    @Test(arguments: ["remux-dv7-bd.m2ts", "remux-dv7-tracks.mkv", "remux-dv7-dolby.mp4"])
    func dolbyVision7WithItsLayerApartIsFound(_ name: String) async throws {
        let url = try await Remux.open(try Remux.fileSource(fixture(name)), subtitles: [], headers: [:], session: .shared, device: .init())
        defer { Remux.stop(url) }
        #expect(Remux.dolbyVisionSource(url).map { [$0.profile, $0.isFEL ? 1 : 0] } == [7, 1])
        #expect(Remux.droppedDolbyVision(url) == 7 && !Remux.isDolbyVision(url))
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        #expect(master.contains("CODECS=\"hvc1.") && !master.contains("SUPPLEMENTAL-CODECS") && master.contains("RESOLUTION=128x72"), "\(master)")
    }

    /// A Blu-ray's base layer without its enhancement layer is HDR10: no Dolby Vision is claimed for it.
    @Test func aBluRayBaseLayerAloneIsNoDolbyVision() async throws {
        let url = try await Remux.open(try Remux.fileSource(fixture("remux-dv7-base.m2ts")), subtitles: [], headers: [:], session: .shared, device: .init())
        defer { Remux.stop(url) }
        #expect(Remux.dolbyVisionSource(url) == nil && Remux.droppedDolbyVision(url) == nil)
    }

    /// A profile 7 record kept on a base layer whose RPUs and enhancement layer were stripped (a remux that dropped the
    /// NAL units but copied the record): no RPU in its first frames, so it is the HDR10 it is, never 8.1 or Dolby Vision.
    @Test func aStaleDolbyVisionRecordWithoutRPUsIsNoDolbyVision() async throws {
        let url = try await Remux.open(try Remux.fileSource(fixture("remux-dv7-norpu.mkv")), subtitles: [], headers: [:], session: .shared, device: .init())
        defer { Remux.stop(url) }
        #expect(Remux.dolbyVisionSource(url) == nil && Remux.droppedDolbyVision(url) == nil && !Remux.isDolbyVision(url))
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        #expect(master.contains("CODECS=\"hvc1.") && !master.contains("SUPPLEMENTAL-CODECS") && !master.contains("dvh1"), "\(master)")
    }

    /// A download of Dolby Vision 7 in MKV becomes an MP4 of profile 8.1, as the repackager serves it.
    /// A download with picture subtitles alone stays an MKV where HDR is shown: the MP4 would lose them (#10484).
    @Test func aDownloadWithOnlyPictureSubtitlesKeepsThem() {
        var video = RemuxPlan.Stream(index: 0, kind: .video, codec: "hevc")
        video.width = 3840; video.height = 1600; video.colorTransfer = 16; video.bitDepth = 10; video.chroma = 420
        let pictured = RemuxPlan.Stream(index: 1, kind: .subtitle, codec: "hdmv_pgs_subtitle")
        var text = RemuxPlan.Stream(index: 2, kind: .subtitle, codec: "subrip")
        text.isText = true
        #expect(Rewrap.select([video, pictured], hevc: true, showsHDR: true) == nil)
        #expect(Rewrap.select([video, pictured], hevc: true, showsHDR: false)?.dropped == [pictured])
        #expect(Rewrap.select([video, pictured, text], hevc: true, showsHDR: true)?.streams == [video, text])
        #expect(Rewrap.select([video], hevc: true, showsHDR: true)?.streams == [video])
    }

    @Test func dolbyVision7IsRewrappedAs81() async throws {
        let target = FileManager.default.temporaryDirectory.appending(path: "rewrap-dv7-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: target) }
        let selection = try await Rewrap.run(try fixture("remux-dv7.mkv"), to: target)
        #expect(selection?.dolbyVision == .profile81)
        let file = try Data(contentsOf: target)
        let dovi = try #require(RemuxPlan.box("dvvC", in: file))
        #expect(PlaybackInfo.dolbyVisionProfile(config: dovi) == 8 && RemuxPlan.box("hvc1", in: file) != nil)
        try expect81(file, frames: 24)
        // VideoToolbox decodes every picture.
        let asset = AVURLAsset(url: target)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
        reader.add(output)
        #expect(reader.startReading())
        var pictures = 0
        while let sample = output.copyNextSampleBuffer() { if CMSampleBufferGetImageBuffer(sample) != nil { pictures += 1 } }
        #expect(pictures == 24 && reader.status == .completed)
    }

    /// `data` holds the fixture's pictures with profile 8.1 RPUs (dovi_tool's conversion of its two, by turns) and no
    /// enhancement layer or profile 7 RPU.
    private func expect81(_ data: Data, frames: Int) throws {
        func rpu(_ name: String) throws -> Data {
            let file = try #require(Bundle.module.url(forResource: name, withExtension: "bin", subdirectory: "Fixtures/dovi-rpu"))
            return Data([0x7c, 0x01]) + (try Data(contentsOf: file)).dropFirst(4)
        }
        func count(_ part: Data) -> Int {
            var found = 0, from = data.startIndex
            while let range = data.range(of: part, in: from..<data.endIndex) { found += 1; from = range.upperBound }
            return found
        }
        let converted = [try rpu("mel-p81"), try rpu("fel-p81")].map(count), original = [try rpu("mel-p7"), try rpu("fel-p7")].map(count)
        #expect(converted == [frames / 2, frames / 2] && original == [0, 0])
        #expect(count(Data([0x7e, 0x01, 0x40, 0x01, 0x0c, 0x01, 0xff, 0xff])) == 0)
    }

    @Test func aviIsConvertedForAVPlayer() async throws {
        let url = try await Remux.open(try Remux.fileSource(fixture("remux-convert.avi")))
        defer { Remux.stop(url) }
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        #expect(master.contains("CODECS=\"avc1.") && master.contains("mp4a.40.2"))
        let segment = try await fetch(url.deletingLastPathComponent().appending(path: "0-0.m4s"))
        #expect(segment.subdata(in: 4..<8) == Data("moof".utf8))
        let played = await ready(url)
        #expect(played.status == .readyToPlay && abs(played.duration - 4) < 0.2)
    }

    /// Without AV1 hardware (Macs before the M3, iPhones before the 15 Pro, Apple TV), dav1d decodes AV1 for the
    /// conversion; FFmpeg alone has no AV1 decoder. With the hardware the picture is copied.
    @Test func av1PlaysWithOrWithoutAV1Hardware() async throws {
        let url = try await Remux.open(try Remux.fileSource(fixture("remux-av1.mkv")))
        defer { Remux.stop(url) }
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        #expect(master.contains(VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) ? "CODECS=\"av01." : "CODECS=\"avc1."))
        let video = String(decoding: try await fetch(url.deletingLastPathComponent().appending(path: "0.m3u8")), as: UTF8.self)
        for name in video.split(separator: "\n").filter({ !$0.hasPrefix("#") }) {
            let segment = try await fetch(url.deletingLastPathComponent().appending(path: String(name)))
            #expect(segment.count > 500 && segment.subdata(in: 4..<8) == Data("moof".utf8), "\(name)")
        }
        let played = await ready(url)
        #expect(played.status == .readyToPlay && abs(played.duration - 8) < 0.2)
    }

    /// ByteVC2, the VVC (H.266) that Hongguo sends some episodes in (#957), under an MP4 sample entry neither AVPlayer
    /// nor FFmpeg names (`bvc2`): VVC NAL units with 4-byte lengths, the parameter sets in every keyframe. FFmpeg's VVC
    /// decoder decodes it for the conversion. The fixture is vvenc 1.14's 160x96 all-intra picture, 20 frames at 10 fps,
    /// in a `bvc2` entry; `remux-bvc2-cenc.mp4` is the same file encrypted as Hongguo's are (CENC, each whole sample
    /// AES-CTR with an 8-byte IV), key 000102…0f.
    @Test func byteVC2IsConverted() async throws {
        let file = try fixture("remux-bvc2.mp4")
        let track = try #require(try await AVURLAsset(url: file).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.isPlayable) == false)
        let url = try await Remux.open(try Remux.fileSource(file))
        defer { Remux.stop(url) }
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        #expect(master.contains("CODECS=\"avc1.") && master.contains("RESOLUTION=160x96"))
        let played = await ready(url)
        #expect(played.status == .readyToPlay && abs(played.duration - 2) < 0.2)
    }

    /// Hongguo's files are encrypted: the repackager reads the clear file through the decrypting stream.
    @Test func encryptedByteVC2IsConvertedThroughItsDecryptingStream() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "episode.mp4")
        try FileManager.default.copyItem(at: try fixture("remux-bvc2-cenc.mp4"), to: file)
        let server = LocalMediaServer()
        let remote = try await server.address(of: file, root: root)
        let stream = try CENCStreams.register(url: remote, key: "000102030405060708090a0b0c0d0e0f", headers: [:], http: HTTPClient())
        let source = try #require(await CENCStreams.remuxSource(for: stream))
        #expect(source.length == Int64(try Data(contentsOf: file).count))
        #expect(try await source.read(at: source.length, count: 16).isEmpty)
        let url = try await Remux.open(source)
        defer { Remux.stop(url) }
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        #expect(master.contains("CODECS=\"avc1."))
        let played = await ready(url)
        #expect(played.status == .readyToPlay && abs(played.duration - 2) < 0.2)
        _ = server
    }

    // MARK: - Links

    /// A server on this Mac that answers a range with the rest of a large file (or the bytes asked for) as fast as it
    /// can, as a drive's server on a fast line does. A real connection: `RangeServer` (a URLProtocol) never showed the
    /// response running on while paused.
    final class FastFileServer: @unchecked Sendable {
        let port: UInt16
        /// The bytes sent so far, over every connection.
        var sent: Int64 { counter.value }
        private let listener: NWListener
        private let counter: CloudCounter
        private init(_ listener: NWListener, port: UInt16, counter: CloudCounter) { self.listener = listener; self.port = port; self.counter = counter }

        /// A request with no range gets the whole file as a 200 that says ranges are fine.
        /// `stallAfter`: each response sends that many bytes and then nothing more, the connection left open, as a drive
        /// that stopped sending does.
        static func start(size: Int64, stallAfter: Int64? = nil) async throws -> FastFileServer {
            let counter = CloudCounter()
            let listener = try NWListener(using: .tcp)
            let queue = DispatchQueue(label: "fast.file.server")
            let piece = Data(repeating: 0x5A, count: 1 << 20)
            listener.newConnectionHandler = { connection in
                connection.start(queue: queue)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { request, _, _, _ in
                    let text = String(decoding: request ?? Data(), as: UTF8.self)
                    let range = text.firstMatch(of: /[Rr]ange: bytes=(\d+)-(\d*)/)
                    let from = range.flatMap { Int64($0.1) } ?? 0
                    let through = range.flatMap { Int64($0.2) }.map { min($0, size - 1) } ?? size - 1
                    let head = Data(("HTTP/1.1 \(range == nil ? "200 OK" : "206 Partial Content")\r\nContent-Type: video/mp4\r\nContent-Length: \(through - from + 1)\r\n"
                        + (range == nil ? "Accept-Ranges: bytes" : "Content-Range: bytes \(from)-\(through)/\(size)") + "\r\nConnection: close\r\n\r\n").utf8)
                    let stop = stallAfter.map { through - from + 1 - $0 } ?? 0
                    func send(_ data: Data, left: Int64) {
                        connection.send(content: data, completion: .contentProcessed { error in
                            if error == nil { counter.add(data.count) }
                            guard error == nil, connection.state == .ready, left > 0 else { connection.cancel(); return }
                            guard left > stop else { return }
                            let count = min(Int64(piece.count), left - stop)
                            send(piece.prefix(Int(count)), left: left - count)
                        })
                    }
                    send(head, left: through - from + 1)
                }
            }
            let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
                final class Flag: @unchecked Sendable { var done = false }
                let resumed = Flag()
                listener.stateUpdateHandler = { state in
                    guard !resumed.done else { return }
                    if case .ready = state, let port = listener.port?.rawValue { resumed.done = true; continuation.resume(returning: port) }
                    if case .failed(let error) = state { resumed.done = true; continuation.resume(throwing: error) }
                }
                listener.start(queue: queue)
            }
            return FastFileServer(listener, port: port, counter: counter)
        }

        var url: URL { URL(string: "http://127.0.0.1:\(port)/film.mp4")! }
        func stop() { listener.cancel() }
    }

    /// A link read slowly from a fast server keeps only a few megabytes ahead of its reader, however often it was paused
    /// and went on: URLSession let a resumed task's `suspend()` pass, and the rest of the file came into memory at the
    /// line's speed (an Apple TV quit for memory repackaging a 4.7 GB episode, #7715). The bytes all read right.
    @Test(.timeLimit(.minutes(1))) func aLinkReadSlowlyStaysAFewMegabytesAhead() async throws {
        let size: Int64 = 2 << 30
        let server = try await FastFileServer.start(size: size)
        defer { server.stop() }
        let source = try await Remux.httpSource(server.url, headers: [:], configuration: RangeConnection.configuration)
        #expect(source is StreamingRemuxSource)
        var offset: Int64 = 0
        // Each round reads the window down past half, which lets the response go on, and gives it time to run ahead.
        for _ in 0..<24 {
            try await Task.sleep(for: .milliseconds(60))
            let target = offset + Int64(RangeConnection.ahead)
            while offset < target {
                let data = try await source.read(at: offset, count: 65536)
                try #require(!data.isEmpty)
                #expect(data.allSatisfy { $0 == 0x5A })
                offset += Int64(data.count)
            }
        }
        try await Task.sleep(for: .milliseconds(300))
        let received = source.transfer?.received ?? 0
        await source.close()
        #expect(received < offset + 3 * Int64(RangeConnection.cutAhead), "received \(received >> 20) MB for \(offset >> 20) MB read")
    }

    /// A read that skipped ahead of what arrived, and was let go before the bytes came (a seek, a closed player), left
    /// the reader's place past the end of the bytes kept. The next read further back dropped more than was kept, and
    /// the app stopped on the out-of-range removal (RangeConnection.read, b94 iPhone and Mac, crash a124dfb8c617).
    @Test(.timeLimit(.minutes(1))) func aReadAheadThatWasLetGoLeavesTheKeptBytesReadable() async throws {
        let size: Int64 = 64 << 20
        let server = try await FastFileServer.start(size: size, stallAfter: 1 << 20)
        defer { server.stop() }
        let source = try await Remux.httpSource(server.url, headers: [:], configuration: RangeConnection.configuration)
        defer { Task { await source.close() } }
        #expect(source is StreamingRemuxSource)
        var first = Data()
        while first.count < 65536 { first.append(try await source.read(at: Int64(first.count), count: 65536 - first.count)) }
        // Within the eight megabytes a response is waited for past what arrived, and more than `behind` past it.
        let ahead = Task { try await source.read(at: 17 << 19, count: 65536) }
        try await Task.sleep(for: .milliseconds(200))
        ahead.cancel()
        _ = try? await ahead.value
        let data = try await source.read(at: 65536, count: 65536)
        #expect(data.count == 65536 && data.allSatisfy { $0 == 0x5A })
        #expect(try await source.read(at: 0, count: 16).count == 16)
    }

    /// A link a source reads on several connections (#10081) streams like a drive file once it told its length; a playlist
    /// behind such a link is no file to read in pieces.
    @Test func aRevealedLinkIsAFileUnlessItIsAPlaylist() async throws {
        let file = RangeServer.add("revealed-\(UUID().uuidString).mkv", Data([0x1A, 0x45, 0xDF, 0xA3]) + Data(count: 5000))
        let source = try #require(await EmbeddedJarHost.probeDirect(file, headers: ["X-Test": "1"], configuration: RangeServer.configuration))
        #expect(source.length == 5004 && source.url == file && source.headers == ["X-Test": "1"])
        let list = RangeServer.add("revealed-\(UUID().uuidString)", Data("#EXTM3U\n#EXT-X-VERSION:3\n#EXTINF:4,\na.ts\n".utf8))
        #expect(await EmbeddedJarHost.probeDirect(list, headers: [:], configuration: RangeServer.configuration) == nil)
    }

    @Test func aLinkThatSendsTheRestOfTheFileIsReadThroughOneResponse() async throws {
        let size = 12 << 20
        var bytes = Data(count: size)
        bytes.withUnsafeMutableBytes { raw in for i in 0..<size { raw[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i >> 9) } }
        let name = "rest-of-file-\(UUID().uuidString).bin"
        let url = RangeServer.add(name, bytes, restOfFile: true)
        let source = try await Remux.httpSource(url, headers: [:], configuration: RangeServer.configuration)
        defer { Task { await source.close() } }
        #expect(source is StreamingRemuxSource && source.length == Int64(size))
        // Reads in order, a jump back and jumps forward all come from the probe's own response.
        var copy = Data()
        while copy.count < 1 << 20 { copy.append(try await source.read(at: Int64(copy.count), count: 65536)) }
        #expect(copy == bytes.prefix(copy.count))
        #expect(try await source.read(at: 1000, count: 16) == bytes[1000..<1016])
        #expect(try await source.read(at: 3 << 20, count: 16) == bytes[(3 << 20)..<(3 << 20) + 16])
        #expect(try await source.read(at: Int64(size - 100), count: 100) == bytes.suffix(100))
        #expect(RangeServer.requests(name) == 1)
        // A jump back past the bytes it kept opens one more response.
        #expect(try await source.read(at: 5, count: 5) == bytes[5..<10])
        #expect(RangeServer.requests(name) == 2)
        // The first response stays open for a return to where it was.
        #expect(try await source.read(at: Int64(size - 50), count: 50) == bytes.suffix(50))
        #expect(RangeServer.requests(name) == 2)
        #expect(try await source.read(at: Int64(size), count: 1).isEmpty)
    }

    /// A link that sends the bytes asked for is read the way a player reads it too, through one response, not in
    /// parallel chunks: the source chose how its link plays, and some servers allow a connection or two (115 behind an
    /// Emby server answered HTTP 500 past two, #7471).
    @Test func aLinkThatSendsWhatWasAskedIsReadThroughOneResponse() async throws {
        let size = 12 << 20
        var bytes = Data(count: size)
        bytes.withUnsafeMutableBytes { raw in for i in 0..<size { raw[i] = UInt8(truncatingIfNeeded: i &* 7 &+ i >> 11) } }
        let name = "exact-\(UUID().uuidString).bin"
        let url = RangeServer.add(name, bytes, connections: 2)
        let source = try await Remux.httpSource(url, headers: [:], configuration: RangeServer.configuration)
        defer { Task { await source.close() } }
        #expect(source is StreamingRemuxSource && source.length == Int64(size))
        var copy = Data()
        while copy.count < size {
            let data = try await source.read(at: Int64(copy.count), count: 65536)
            if data.isEmpty { break }
            copy.append(data)
        }
        #expect(copy == bytes)
        // The two bytes that said it answers ranges, then the rest of the file in one response.
        #expect(RangeServer.requests(name) == 2 && RangeServer.refusals(name) == 0)
        let matroska = RangeServer.add("exact-\(UUID().uuidString).mkv", try Data(contentsOf: fixture("remux-copy.mkv")))
        #expect(Remux.handles(try await Remux.httpSource(matroska, headers: [:], configuration: RangeServer.configuration).read(at: 0, count: 4)))
    }

    /// AVPlayer's read-ahead is capped only for a file on this device (#8261's cap, kept local): a file read from a
    /// link keeps the system's read-ahead, which rides out the network's slow stretches.
    @Test func onlyAFileOnThisDeviceReadsOnDevice() async throws {
        let local = try await Remux.open(try Remux.fileSource(fixture("remux-copy.mkv")))
        defer { Remux.stop(local) }
        #expect(Remux.isRemuxed(local) && Remux.readsOnDevice(local))
        let link = RangeServer.add("on-device-\(UUID().uuidString).mkv", try Data(contentsOf: fixture("remux-copy.mkv")))
        let remote = try await Remux.open(try await Remux.httpSource(link, headers: [:], configuration: RangeServer.configuration),
                                          subtitles: [], headers: [:], session: RangeServer.session, translator: nil)
        defer { Remux.stop(remote) }
        #expect(Remux.isRemuxed(remote) && !Remux.readsOnDevice(remote))
        #expect(!Remux.readsOnDevice(URL(string: "http://127.0.0.1:1/none/master.m3u8")!))
    }

    @Test func aPluginServerThatNamesNoFileIsRepackagedByItsFirstBytes() async throws {
        #expect(Remux.hidesName(URL(string: "http://127.0.0.1:19981/chunk?id=139f76bf")!))
        #expect(!Remux.hidesName(URL(string: "http://127.0.0.1:19981/film.mkv")!))
        #expect(!Remux.hidesName(URL(string: "http://127.0.0.1:19981/live/index.m3u8?id=1")!))
        #expect(!Remux.hidesName(URL(string: "https://example.com/chunk?id=1")!))
        let matroska = try Data(contentsOf: fixture("remux-copy.mkv"))
        // One that sends the bytes asked for, and one that sends the rest of the file whatever is asked.
        let exact = RangeServer.add("chunk-\(UUID().uuidString)", matroska)
        #expect(await Remux.sniffedSource(exact, headers: [:], configuration: RangeServer.configuration) is StreamingRemuxSource)
        let rest = RangeServer.add("chunk-\(UUID().uuidString)", matroska, restOfFile: true)
        let source = try #require(await Remux.sniffedSource(rest, headers: [:], configuration: RangeServer.configuration))
        #expect(source is StreamingRemuxSource && source.length == Int64(matroska.count))
        let master = try await Remux.open(source)
        defer { Remux.stop(master) }
        let played = await ready(master)
        #expect(played.status == .readyToPlay && abs(played.duration - 8) < 0.2)
        // An MP4, a playlist or a server without byte ranges is left to AVPlayer.
        let mp4 = RangeServer.add("chunk-\(UUID().uuidString)", Data([0, 0, 0, 0x20]) + Data("ftypisom".utf8) + Data(count: 64))
        #expect(await Remux.sniffedSource(mp4, headers: [:], configuration: RangeServer.configuration) == nil)
        let playlist = RangeServer.add("chunk-\(UUID().uuidString)", Data("#EXTM3U\n".utf8))
        #expect(await Remux.sniffedSource(playlist, headers: [:], configuration: RangeServer.configuration) == nil)
        let missing = URL(string: "https://cloud.test/chunk-\(UUID().uuidString)")!
        #expect(await Remux.sniffedSource(missing, headers: [:], configuration: RangeServer.configuration) == nil)
    }

    /// #9489: a plugin's own server took 5 to 10 s for each request, and opening an MKV made four. The first is read on,
    /// and one near the end of the file also serves the jump back to the index.
    @Test func aPluginServerIsAskedOnceForTheStartAndOnceForTheEnd() async throws {
        #expect(Remux.asksWholeFile(URL(string: "http://127.0.0.1:19979/chunk?id=1")!))
        #expect(!Remux.asksWholeFile(URL(string: "https://example.com/film.mkv")!))
        let head = try Data(contentsOf: fixture("remux-copy.mkv")).prefix(4096)
        let size = 24 << 20, bytes = head + Data(count: size - 4096)
        let name = "chunk-\(UUID().uuidString)", link = RangeServer.add(name, bytes, trickle: true, pause: 20)
        let source = try #require(await Remux.sniffedSource(link, headers: [:], configuration: RangeServer.configuration, wholeFile: true))
        #expect(try await source.read(at: 0, count: 4096) == head)
        #expect(RangeServer.requests(name) == 1)
        #expect(try await source.read(at: Int64(size - 6000), count: 100).count == 100)
        #expect(try await source.read(at: Int64(size - 250_000), count: 100).count == 100)
        #expect(RangeServer.requests(name) == 2)
        await source.close()
    }

    /// A drive's slow stretch uses up AVPlayer's own buffer, and segments made one at a time as it asked then came
    /// too late (issue #437). They are made ahead, and AVPlayer catching up with them doesn't start the one being
    /// made again, which would read its part of the file twice.
    @Test func segmentsAreMadeAheadOfAVPlayer() async throws {
        let source = TricklingSource(try Remux.fileSource(fixture("remux-long.mkv")))
        let url = try await Remux.open(source)
        defer { Remux.stop(url) }
        let folder = url.deletingLastPathComponent()
        #expect(try await playlist(url, track: 0).segments.count >= 8)
        _ = try await fetch(folder.appending(path: "0-0.m4s"))
        source.watch()
        // AVPlayer asks for the next segments while later ones are being made.
        for _ in 0..<100 where source.furthest < source.length * 4 / 10 { try await Task.sleep(for: .milliseconds(20)) }
        for index in 1...3 { _ = try await fetch(folder.appending(path: "0-\(index).m4s")) }
        for _ in 0..<100 where source.furthest < source.length * 9 / 10 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(source.furthest >= source.length * 9 / 10)
        #expect(Remux.session(url)?.abandoned == 0)
    }

    /// A read given up for another segment (a seek) left its error on the reader, and FFmpeg reports a reader's old
    /// error in place of the end of the file. The last segment then failed every time it was asked for, and the
    /// film never reached its end (#5148).
    @Test func theLastSegmentIsMadeAfterAnAbandonedRead() async throws {
        // The last segment as it is made with no read given up before it.
        let plain = try await Remux.open(try Remux.fileSource(fixture("remux-long.mkv")))
        let count = try await playlist(plain, track: 0).segments.count
        #expect(count >= 8)
        let whole = try await fetch(plain.deletingLastPathComponent().appending(path: "0-\(count - 1).m4s"))
        Remux.stop(plain)
        #expect(!whole.isEmpty)

        let source = TricklingSource(try Remux.fileSource(fixture("remux-long.mkv")))
        let url = try await Remux.open(source)
        defer { Remux.stop(url) }
        let folder = url.deletingLastPathComponent()
        _ = try await fetch(folder.appending(path: "0-0.m4s"))
        // The next segment is being made ahead, in the middle of a read, when AVPlayer jumps to the end.
        source.watch()
        for _ in 0..<100 where source.furthest == 0 { try await Task.sleep(for: .milliseconds(20)) }
        let last = try? await fetch(folder.appending(path: "0-\(count - 1).m4s"))
        #expect(Remux.session(url)?.abandoned == 1)
        #expect(last == whole)
    }

    @Test func segmentsAreMadeAheadForAMinute() {
        let bounds = (0...600).map { Int64($0) * 6_000_000 }
        #expect(RemuxSession.makesAhead(1, latest: 0, bounds: bounds))
        #expect(RemuxSession.makesAhead(10, latest: 0, bounds: bounds))
        #expect(!RemuxSession.makesAhead(11, latest: 0, bounds: bounds))
        #expect(RemuxSession.makesAhead(110, latest: 100, bounds: bounds) && !RemuxSession.makesAhead(111, latest: 100, bounds: bounds))
        #expect(RemuxSession.makesAhead(600, latest: 599, bounds: bounds))
    }

    /// #4332: sound converted to AAC lost what the encoder still held (~45 ms) whenever the repackager jumped (a seek,
    /// or AVPlayer asking ahead), so the segment made before the jump ended short of the next one, and the sound ran
    /// ahead of the picture by that much more each time. However the segments are made, each one's sound now runs from
    /// where the one before it ends to its own end, and no frames are left in the encoder. The fixture is the first 42 s
    /// of remux-long.mkv with a tone in MPEG-1 Layer II (24 kHz), which is converted; read slowly, so that asking
    /// out of order makes the repackager jump.
    @Test func convertedSoundRunsOnAcrossJumps() async throws {
        let began = Date()
        let source = TricklingSource(try Remux.fileSource(fixture("remux-long-mp2.mkv")))
        let master = try await Remux.open(source)
        defer { Remux.stop(master) }
        let folder = master.deletingLastPathComponent()
        let session = try #require(Remux.session(master))
        let audio = try #require(session.plan.tracks.firstIndex { $0.kind == .audio })
        #expect(session.plan.tracks[audio].mode == .aac)
        let text = String(decoding: try await fetch(folder.appending(path: "\(audio).m3u8")), as: UTF8.self)
        let map = try #require(text.firstMatch(of: /URI="([^"]+)"/)?.1)
        let header = MP4Boxes(try await fetch(folder.appending(path: String(map))))
        let rate = try #require(header.timescale)
        let names = try await playlist(master, track: audio).segments
        try #require(names.count >= 6, "\(text)")
        // Asked out of order, as AVPlayer does around a seek: the repackager jumps ahead, back, and ahead again.
        var spans: [Int: (start: Int64, end: Int64)] = [:]
        for index in [0, 4, 1, 5] + Array(names.indices) where spans[index] == nil {
            spans[index] = try #require(MP4Boxes(try await fetch(folder.appending(path: names[index]))).span(defaultDuration: header.defaultDuration))
        }
        Remux.stop(master)
        let bounds = session.plan.bounds
        func sample(_ time: Int64) -> Int64 { (time + RemuxSession.offset) * Int64(rate) / 1_000_000 }
        for index in names.indices {
            let span = try #require(spans[index])
            // It ends past the next segment's start by less than one AAC frame, as one made straight through does.
            if index + 1 < names.count {
                let end = sample(bounds[index + 1])
                #expect(span.end >= end && span.end < end + 1024, "segment \(index) ends at \(span.end - end) samples from its end")
            }
            if index > 0 { #expect(span.start == spans[index - 1]!.end, "segment \(index) starts \(span.start - spans[index - 1]!.end) samples after the one before") }
        }
        // Closing the session empties the encoder too.
        try await Task.sleep(for: .milliseconds(600))
        let left = await Diagnostics.shared.snapshot().entries.filter { $0.date >= began && $0.message.contains("left in the queue") }
        #expect(left.isEmpty, "\(left.map(\.message))")
    }

    /// The segments a track's playlist lists, and how long they run together.
    private func playlist(_ master: URL, track: Int) async throws -> (segments: [String], seconds: Double) {
        let text = String(decoding: try await fetch(master.deletingLastPathComponent().appending(path: "\(track).m3u8")), as: UTF8.self)
        let lines = text.split(separator: "\n")
        let seconds = lines.compactMap { $0.wholeMatch(of: /#EXTINF:([0-9.]+),/).flatMap { Double($0.1) } }.reduce(0, +)
        return (lines.filter { !$0.hasPrefix("#") }.map(String.init), seconds)
    }

    /// A Matroska file written as a stream (FFmpeg's `-live`, a recording, a pipe) has no Duration and no Cues. The
    /// end of the file says how long it is, from a drive and from a plugin's proxy alike.
    @Test func matroskaWithoutADurationPlays() async throws {
        for proxy in [false, true] {
            let url = RangeServer.add("live-\(UUID().uuidString).mkv", try Data(contentsOf: fixture("remux-live.mkv")), restOfFile: proxy)
            let source = try await Remux.httpSource(url, headers: [:], configuration: RangeServer.configuration)
            let master = try await Remux.open(source)
            defer { Remux.stop(master) }
            let video = try await playlist(master, track: 0)
            #expect(abs(video.seconds - 8) < 0.3, "proxy=\(proxy) \(video.seconds)")
            let last = try await fetch(master.deletingLastPathComponent().appending(path: try #require(video.segments.last)))
            #expect(last.count > 500 && last.subdata(in: 4..<8) == Data("moof".utf8))
            let played = await ready(master)
            #expect(played.status == .readyToPlay && abs(played.duration - 8) < 0.3, "proxy=\(proxy)")
        }
    }

    /// FFmpeg writes the time a file ends as its Duration. One whose clock starts at 10 s is 8 s long, not 18 s
    /// with 10 s of nothing at the end, where a seek never finished.
    @Test func matroskaWhoseClockStartsLaterKeepsItsLength() async throws {
        let master = try await Remux.open(try Remux.fileSource(fixture("remux-offset.mkv")))
        defer { Remux.stop(master) }
        let video = try await playlist(master, track: 0)
        #expect(abs(video.seconds - 8) < 0.3, "\(video.seconds)")
        for name in video.segments {
            let segment = try await fetch(master.deletingLastPathComponent().appending(path: name))
            #expect(segment.count > 500 && segment.subdata(in: 4..<8) == Data("moof".utf8), "\(name)")
        }
    }

    /// x264's intra refresh marks recovery points as keyframes; AVPlayer starts no picture there, so after a seek
    /// it showed none. The picture is converted, which gives every segment a real keyframe.
    @Test func intraRefreshIsConverted() async throws {
        let master = try await Remux.open(try Remux.fileSource(fixture("remux-intra-refresh.mkv")))
        defer { Remux.stop(master) }
        let id = try #require(master.pathComponents.dropLast().last)
        #expect(RemuxStore.shared.session(id)?.plan.tracks.first?.mode == .h264)
        let video = try await playlist(master, track: 0)
        let later = try await fetch(master.deletingLastPathComponent().appending(path: try #require(video.segments.last)))
        #expect(later.subdata(in: 4..<8) == Data("moof".utf8))
        // A file without intra refresh is copied as before.
        let plain = try await Remux.open(try Remux.fileSource(fixture("remux-live.mkv")))
        defer { Remux.stop(plain) }
        #expect(RemuxStore.shared.session(try #require(plain.pathComponents.dropLast().last))?.plan.tracks.first?.mode == .copy)
    }

    @Test func aFileFFmpegCantReadFailsToOpen() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "remux-\(UUID().uuidString).mkv")
        try (Data([0x1A, 0x45, 0xDF, 0xA3]) + Data(repeating: 0x55, count: 4096)).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: (any Error).self) { try await Remux.open(try Remux.fileSource(file)) }
    }

    // MARK: - HLS whose MPEG-TS segments carry HEVC (#292)

    @Test func liveRecoveryDropsOnlyEarlyAudioWithoutSeekingOrChangingVideoTime() async throws {
        let data = try Data(contentsOf: fixture("remux-hevc-ts-0.ts"))
        let original = try HLSRemux.repackage(data)
        func firstDecodeTime(_ output: HLSRemux.Output) throws -> UInt64 {
            let bytes = try #require(output.media[1])
            let box = try #require(bytes.range(of: Data("tfdt".utf8)))
            let version = bytes[box.upperBound]
            let count = version == 1 ? 8 : 4
            let start = box.upperBound + 4
            return bytes[start..<start + count].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
        // This fixture starts its audio at 1.458667 s. The 600 ms floor is deliberately far enough that
        // changing the cursor start would seek and could drop the video's first keyframe.
        let aligned = try HLSRemux.repackage(data, audioNotBefore: 2_058_667)
        #expect(try firstDecodeTime(aligned) > firstDecodeTime(original) + 27_000) // 48 kHz audio clock
        #expect(aligned.media[0] == original.media[0])

        // Move the real TS across the 33-bit wrap; FFmpeg presents its first timestamps as negative.
        let wrap: Int64 = 1 << 33
        let picturePTS = wrap - 45_000
        let input = [UInt8](data)
        var m2ts: [UInt8] = []
        for at in stride(from: 0, to: input.count - input.count % 188, by: 188) {
            m2ts += [0, 0, 0, 0] + input[at..<at + 188]
        }
        DiscTitle.shift(&m2ts, by: picturePTS - 133_200) // fixture picture starts at 1.48 s
        var shifted = Data()
        for at in stride(from: 0, to: m2ts.count, by: 192) { shifted.append(contentsOf: m2ts[(at + 4)..<(at + 192)]) }
        let wrappedOriginal = try HLSRemux.repackage(shifted)
        let wrapped = try HLSRemux.repackage(shifted, audioNotBeforeTS: picturePTS)
        #expect(wrapped.media[0] == wrappedOriginal.media[0])
        #expect(try firstDecodeTime(wrapped) > firstDecodeTime(wrappedOriginal))
        #expect(wrapped.media[1]?.isEmpty == false)

        // Converted MP2 audio can produce encoder priming packets before its input boundary.
        let mp2 = try Data(contentsOf: fixture("remux-h264-mp2.ts"))
        let converted = try HLSRemux.repackage(mp2, audioNotBefore: 1_500_000)
        #expect(converted.audioConverted)
        let initAudio = try #require(converted.initializations[1])
        let mdhd = try #require(initAudio.range(of: Data("mdhd".utf8)))
        let offset = mdhd.upperBound + (initAudio[mdhd.upperBound] == 1 ? 20 : 12)
        let rate = initAudio[offset..<offset + 4].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        #expect(try firstDecodeTime(converted) >= rate * 11_500_000 / 1_000_000)
    }

    @Test func hlsRemuxFindsAudioPastDefaultFourMiBProbeWindow() throws {
        let data = try Data(contentsOf: fixture("remux-hevc-ts-0.ts"))
        let bytes = [UInt8](data)
        var nonAudio = Data()
        var audio = Data()
        for at in stride(from: 0, to: bytes.count - bytes.count % 188, by: 188) {
            let pid = (Int(bytes[at + 1] & 0x1F) << 8) | Int(bytes[at + 2])
            if pid == 0x101 { audio.append(contentsOf: bytes[at..<at + 188]) }
            else { nonAudio.append(contentsOf: bytes[at..<at + 188]) }
        }
        #expect(!audio.isEmpty)
        // Push the first audio packet past tvm_open's default 4 MiB probesize with valid MPEG-TS null packets (PID 0x1FFF).
        var nullPacket = [UInt8](repeating: 0xFF, count: 188)
        nullPacket[0] = 0x47; nullPacket[1] = 0x1F; nullPacket[2] = 0xFF; nullPacket[3] = 0x10
        var delayed = nonAudio
        let target = (4 << 20) + (256 << 10)
        while delayed.count < target { delayed.append(contentsOf: nullPacket) }
        delayed.append(audio)

        let output = try HLSRemux.repackage(delayed)
        #expect(output.audio == "aac")
        #expect(output.initializations[0]?.isEmpty == false)
        #expect(output.initializations[1]?.isEmpty == false)
        #expect(output.media[0]?.isEmpty == false)
        #expect(output.media[1]?.isEmpty == false)
    }

    /// The HEVC MPEG-TS fixture served as HLS by `RangeServer` under names of its own. `edit` changes the playlist,
    /// `segment` each segment's bytes.
    private func hevcTransportStream(_ edit: (String) -> String = { $0 }, segment: (Int, Data) throws -> Data = { $1 },
                                     named name: String = "remux-hevc-ts") throws -> URL {
        let prefix = "hls-\(UUID().uuidString)"
        var text = String(decoding: try Data(contentsOf: fixture("\(name).m3u8")), as: UTF8.self)
        for index in 0..<2 {
            _ = RangeServer.add("\(prefix)-\(index).ts", try segment(index, try Data(contentsOf: fixture("\(name)-\(index).ts"))))
            text = text.replacingOccurrences(of: "\(name)-\(index).ts", with: "\(prefix)-\(index).ts")
        }
        return RangeServer.add("\(prefix).m3u8", Data(edit(text).utf8))
    }

    /// Plays `master` muted until AVPlayer shows its picture, or gives up after 10 s.
    private func picture(_ master: URL) async -> (status: AVPlayerItem.Status, duration: Double, size: CGSize, video: Bool) {
        let item = AVPlayerItem(url: master)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.play()
        for _ in 0..<100 where (item.presentationSize == .zero || item.status == .unknown) && item.status != .failed { try? await Task.sleep(for: .milliseconds(100)) }
        let result = (item.status, item.duration.seconds, item.presentationSize, item.tracks.contains { $0.assetTrack?.mediaType == .video })
        player.replaceCurrentItem(with: nil)
        return result
    }

    @Test func hlsSegmentsAreReadWithTheirKeysAndDiscontinuities() throws {
        let base = URL(string: "https://cdn.test/v/index.m3u8")!
        let text = """
        #EXTM3U
        #EXT-X-MEDIA-SEQUENCE:7
        #EXT-X-DISCONTINUITY
        #EXT-X-KEY:METHOD=AES-128,URI="key.bin"
        #EXTINF:4.5,
        a.png
        #EXT-X-DISCONTINUITY
        #EXT-X-KEY:METHOD=AES-128,URI="https://keys.test/k",IV=0x0000000000000000000000000000002A
        #EXTINF:2,title
        /b.ts?x=1
        #EXT-X-KEY:METHOD=NONE
        #EXTINF:1.25,
        c.ts
        #EXT-X-ENDLIST
        """
        let segments = try #require(HLSRemux.segments(text, base: base))
        #expect(segments.map(\.url.absoluteString) == ["https://cdn.test/v/a.png", "https://cdn.test/b.ts?x=1", "https://cdn.test/v/c.ts"])
        #expect(segments.map(\.duration) == [4.5, 2, 1.25])
        #expect(segments.map(\.sequence) == [7, 8, 9])
        // A discontinuity before the first segment begins nothing.
        #expect(segments.map(\.discontinuity) == [false, true, false])
        #expect(segments[0].key == .init(url: URL(string: "https://cdn.test/v/key.bin")!, iv: nil))
        #expect(segments[1].key?.iv == Data(repeating: 0, count: 15) + Data([42]))
        #expect(segments[2].key == nil)
        #expect(HLSRemux.iv(258) == Data(repeating: 0, count: 14) + Data([1, 2]))
        // A live playlist is read as well (#361); fragmented MP4 and SAMPLE-AES are left to AVPlayer.
        #expect(HLSRemux.segments(text.replacingOccurrences(of: "#EXT-X-ENDLIST", with: ""), base: base) == segments)
        #expect(HLSRemux.targetDuration("#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:5.5,\na.ts") == 6)
        #expect(HLSRemux.segments("#EXTM3U\n#EXT-X-MAP:URI=\"i.mp4\"\n#EXTINF:1,\na.m4s\n#EXT-X-ENDLIST", base: base) == nil)
        #expect(HLSRemux.segments("#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"k\"\n#EXTINF:1,\na.ts\n#EXT-X-ENDLIST", base: base) == nil)
    }

    @Test func encryptedHLSByteRangesAreFetchedAndRepackaged() async throws {
        let key = Data(repeating: 0x2A, count: kCCKeySizeAES128)
        let prefix = Data(repeating: 0x89, count: 892)
        func encrypted(_ name: String) throws -> (url: URL, length: Int) {
            let encrypted = try aes128(Data(contentsOf: fixture(name)), key: key)
            return (RangeServer.add("byterange-\(name)", prefix + encrypted), encrypted.count)
        }
        let first = try encrypted("remux-hevc-ts-0.ts")
        let second = try encrypted("remux-hevc-ts-1.ts")
        _ = RangeServer.add("byterange.key", key)
        let media = RangeServer.add("byterange.m3u8", Data("""
        #EXTM3U
        #EXT-X-TARGETDURATION:2
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-KEY:METHOD=AES-128,URI="byterange.key",IV=0x00000000000000000000000000000000
        #EXTINF:2,
        #EXT-X-BYTERANGE:\(first.length)@\(prefix.count)
        \(first.url.absoluteString)
        #EXTINF:2,
        #EXT-X-BYTERANGE:\(second.length)@\(prefix.count)
        \(second.url.absoluteString)
        #EXT-X-ENDLIST
        """.utf8))
        #expect(HLSRemux.segments("#EXTM3U\n#EXT-X-BYTERANGE:10@4\nfirst.ts\n#EXT-X-BYTERANGE:20\nfirst.ts", base: URL(string: "https://cdn.test/index.m3u8")!)?.map(\.range) == [
            .init(offset: 4, length: 10), .init(offset: 14, length: 20)
        ])
        let master = try await HLSRemux.open(media, headers: [:], network: RangeServer.session)
        defer { Remux.stop(master) }
        let video = try await self.playlist(master, track: 0)
        #expect(video.segments == ["0-0.m4s", "0-1.m4s"] && abs(video.seconds - 4) < 0.01)
        for name in video.segments {
            let segment = try await fetch(master.deletingLastPathComponent().appending(path: name))
            #expect(segment.count > 200 && segment.subdata(in: 4..<8) == Data("moof".utf8), Comment(rawValue: name))
        }
        #expect(RangeServer.starts("byterange-remux-hevc-ts-0.ts") == [prefix.count])
        #expect(RangeServer.starts("byterange-remux-hevc-ts-1.ts") == [prefix.count])
    }

    /// AES-128 with a zero IV and PKCS7 padding, as an HLS server encrypts a segment.
    private func aes128(_ clear: Data, key: Data) throws -> Data {
        var encrypted = Data(count: clear.count + kCCBlockSizeAES128)
        var written = 0
        let capacity = encrypted.count
        let status = encrypted.withUnsafeMutableBytes { output in
            clear.withUnsafeBytes { input in
                key.withUnsafeBytes { key in
                    Data(repeating: 0, count: kCCBlockSizeAES128).withUnsafeBytes { iv in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                key.baseAddress, kCCKeySizeAES128, iv.baseAddress, input.baseAddress, clear.count,
                                output.baseAddress, capacity, &written)
                    }
                }
            }
        }
        #expect(status == kCCSuccess)
        return Data(encrypted.prefix(written))
    }

    /// #7568: the picture is read ahead from an encrypted segment only when byte ranges cut it out of another file,
    /// and then only its first 64 KB and the key, decrypted on their own. Ordinary AES-128 HLS isn't read ahead.
    @Test func encryptedSegmentsAreReadAheadOnlyInByteRanges() async throws {
        let key = Data(repeating: 0x2B, count: kCCKeySizeAES128)
        let prefix = Data(repeating: 0x89, count: 3000)
        // Longer than the 64 KB read ahead, so those are decrypted without the padding at the end.
        let segment = try Data(contentsOf: fixture("remux-hevc-ts-0.ts")) + Data(contentsOf: fixture("remux-hevc-ts-1.ts"))
            + Data(contentsOf: fixture("remux-hevc-ts-0.ts"))
        let encrypted = try aes128(segment, key: key)
        #expect(encrypted.count > 65_536)
        let image = RangeServer.add("ahead-image.png", prefix + encrypted)
        let plain = RangeServer.add("ahead-plain.ts", encrypted)
        _ = RangeServer.add("ahead.key", key)
        func playlist(_ name: String, segment: String) -> URL {
            RangeServer.add(name, Data("""
            #EXTM3U
            #EXT-X-VERSION:3
            #EXT-X-TARGETDURATION:2
            #EXT-X-KEY:METHOD=AES-128,URI="ahead.key",IV=0x00000000000000000000000000000000
            #EXTINF:2.0,
            \(segment)
            #EXT-X-ENDLIST
            """.utf8))
        }
        let ranged = playlist("ahead-ranged.m3u8", segment: "#EXT-X-BYTERANGE:\(encrypted.count)@\(prefix.count)\n\(image.absoluteString)")
        #expect(await HLSPicture.hevcInTransportStream(ranged, headers: [:], network: RangeServer.session))
        #expect(RangeServer.starts("ahead-image.png") == [prefix.count])
        #expect(RangeServer.requests("ahead.key") == 1)
        let ordinary = playlist("ahead-ordinary.m3u8", segment: plain.absoluteString)
        let ordinaryReadAhead = await HLSPicture.hevcInTransportStream(ordinary, headers: [:], network: RangeServer.session)
        #expect(!ordinaryReadAhead)
        #expect(RangeServer.requests("ahead-plain.ts") == 0 && RangeServer.requests("ahead.key") == 1)
    }

    @Test func hevcInTransportStreamHLSPlaysRepackaged() async throws {
        let master = try await HLSRemux.open(try hevcTransportStream(), headers: [:], network: RangeServer.session)
        defer { Remux.stop(master) }
        #expect(Remux.isRemuxed(master))
        let text = String(decoding: try await fetch(master), as: UTF8.self)
        #expect(text.contains("CODECS=\"hvc1.") && text.contains(",mp4a.40.2\"") && text.contains("RESOLUTION=320x180") && text.contains("URI=\"1.m3u8\""))
        let video = try await playlist(master, track: 0)
        #expect(video.segments == ["0-0.m4s", "0-1.m4s"] && abs(video.seconds - 4) < 0.01)
        let initialization = try await fetch(master.deletingLastPathComponent().appending(path: "0-0.mp4"))
        #expect(initialization.subdata(in: 4..<8) == Data("ftyp".utf8) && RemuxPlan.box("hvcC", in: initialization) != nil)
        for file in ["0-1.m4s", "1-0.m4s", "1-1.m4s"] {
            let segment = try await fetch(master.deletingLastPathComponent().appending(path: file))
            #expect(segment.count > 200 && segment.subdata(in: 4..<8) == Data("moof".utf8), "\(file)")
        }
        // Played as it is, AVPlayer plays this stream's sound alone; repackaged, it shows the picture.
        let played = await picture(master)
        #expect(played.status == .readyToPlay && abs(played.duration - 4) < 0.2)
        #expect(played.size == CGSize(width: 320, height: 180) && played.video)
    }

    /// A segment whose sound starts after its picture's second decode time: the reorder delay of B-frames puts the
    /// keyframe's decode time first, the sound starts with the picture it shows. Sought back to that start by time,
    /// FFmpeg landed past the keyframe in MPEG-TS, and every picture up to the next keyframe was dropped: the picture
    /// stood still for most of each segment of a 4K stream while its sound played on (#3198, #4108).
    @Test func everyPictureOfATransportStreamSegmentIsKept() throws {
        let data = try Data(contentsOf: fixture("remux-hevc-ts-0.ts"))
        let output = try HLSRemux.repackage(data)
        // The fixture's 2 s at 25 fps, from the keyframe at its first byte.
        #expect(Self.samples(in: try #require(output.media[0])) == 50)
    }

    /// The samples every `trun` box of the fragments in `data` lists.
    private static func samples(in data: Data) -> Int {
        let bytes = [UInt8](data)
        func count(_ start: Int, _ end: Int) -> Int {
            var total = 0, at = start
            while at + 8 <= end {
                let size = Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
                guard size >= 8, at + size <= end else { break }
                let type = String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self)
                if type == "moof" || type == "traf" { total += count(at + 8, at + size) }
                if type == "trun", size >= 16 { total += Int(bytes[at + 12]) << 24 | Int(bytes[at + 13]) << 16 | Int(bytes[at + 14]) << 8 | Int(bytes[at + 15]) }
                at += size
            }
            return total
        }
        return count(0, bytes.count)
    }

    /// 4:2:2 HEVC in MPEG-TS decodes on a Mac but not on an iPhone; copied as it is, the iPhone would play its sound
    /// alone (#585). It is converted to 4:2:0 Main10 (`RemuxPlan.videoTrack`), which every device decodes.
    @Test func hevcTheDeviceCantDecodeIsConverted() async throws {
        let master = try await HLSRemux.open(try hevcTransportStream(named: "remux-hevc-422"), headers: [:], network: RangeServer.session)
        defer { Remux.stop(master) }
        let text = String(decoding: try await fetch(master), as: UTF8.self)
        #expect(text.contains("CODECS=\"hvc1.2.") && text.contains("RESOLUTION=320x180"), "\(text)")
    }

    /// A master whose every variant is VP9 (YouTube's 1440p and 4K): AVPlayer decodes no VP9 in HLS. The picture,
    /// fragmented MP4 after its EXT-X-MAP, is converted to HEVC; the sound stays the source's own rendition, so the
    /// picture keeps the source's clock (no offset) to stay in step with it.
    @Test func vp9HLSPictureIsConvertedAndItsSoundPlaysFromTheSource() async throws {
        let prefix = "vp9-\(UUID().uuidString)"
        func playlist(_ name: String, files: [String]) throws -> URL {
            var text = String(decoding: try Data(contentsOf: fixture("\(name).m3u8")), as: UTF8.self)
            for file in files {
                _ = RangeServer.add("\(prefix)-\(file)", try Data(contentsOf: fixture(file)))
                text = text.replacingOccurrences(of: "\"\(file)\"", with: "\"\(prefix)-\(file)\"")
                    .replacingOccurrences(of: "\n\(file)\n", with: "\n\(prefix)-\(file)\n")
            }
            return RangeServer.add("\(prefix)-\(name).m3u8", Data(text.utf8))
        }
        let video = try playlist("remux-vp9", files: ["remux-vp9-init.mp4", "remux-vp9-0.m4s", "remux-vp9-1.m4s"])
        let sound = try playlist("remux-vp9-audio", files: ["remux-vp9-audio-0.ts", "remux-vp9-audio-1.ts"])
        let source = RangeServer.add("\(prefix).m3u8", Data("""
            #EXTM3U
            #EXT-X-INDEPENDENT-SEGMENTS
            #EXT-X-MEDIA:URI="\(sound.lastPathComponent)",TYPE=AUDIO,GROUP-ID="234",LANGUAGE="en",NAME="English, original",DEFAULT=NO,AUTOSELECT=YES
            #EXT-X-STREAM-INF:BANDWIDTH=90000,CODECS="vp09.00.10.08,mp4a.40.2",RESOLUTION=320x180,FRAME-RATE=30,AUDIO="234",SUBTITLES="vtt"
            \(video.lastPathComponent)

            """.utf8))
        let master = try await HLSRemux.open(source, headers: [:], network: RangeServer.session)
        defer { Remux.stop(master) }
        let text = String(decoding: try await fetch(master), as: UTF8.self)
        #expect(text.contains("CODECS=\"hvc1.") && text.contains(",mp4a.40.2\"") && text.contains("RESOLUTION=320x180"), "\(text)")
        #expect(text.contains("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"English, original\",LANGUAGE=\"en\",DEFAULT=NO,AUTOSELECT=YES,URI=\"\(sound.absoluteString)\""), "\(text)")
        #expect(text.contains("AUDIO=\"audio\"") && !text.contains("SUBTITLES") && !text.contains("1.m3u8"), "\(text)")
        let pictures = try await self.playlist(master, track: 0)
        #expect(pictures.segments == ["0-0.m4s", "0-1.m4s"] && abs(pictures.seconds - 4) < 0.01)
        let initialization = try await fetch(master.deletingLastPathComponent().appending(path: "0-0.mp4"))
        #expect(RemuxPlan.box("hvcC", in: initialization) != nil)
        // The second segment starts at the source's 2 s, on the 90 kHz clock of an HEVC track at 30 fps or its own.
        let second = try await fetch(master.deletingLastPathComponent().appending(path: "0-1.m4s"))
        let box = try #require(second.range(of: Data("tfdt".utf8)))
        let wide = second[box.upperBound] == 1, start = box.upperBound + 4
        let decodeTime = second[start..<start + (wide ? 8 : 4)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let timescale = try #require(Self.timescale(initialization))
        #expect(abs(Double(decodeTime) / Double(timescale) - 2) < 0.05, "\(decodeTime)/\(timescale)")
        // AVPlayer shows the converted picture (the sound's test server is one only this process's session reaches).
        let played = await picture(master.deletingLastPathComponent().appending(path: "0.m3u8"))
        #expect(played.status == .readyToPlay && abs(played.duration - 4) < 0.2)
        #expect(played.size == CGSize(width: 320, height: 180) && played.video)
    }

    /// The media timescale of the first track in an initialization segment (`mdhd`).
    private static func timescale(_ data: Data) -> UInt32? {
        guard let box = data.range(of: Data("mdhd".utf8)) else { return nil }
        let start = box.upperBound + (data[box.upperBound] == 1 ? 20 : 12)
        guard start + 4 <= data.endIndex else { return nil }
        return data[start..<start + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    @Test func onlyAMasterOfVP9AloneIsConverted() throws {
        let base = URL(string: "https://cdn.test/hls/master.m3u8")!
        let master = """
            #EXTM3U
            #EXT-X-MEDIA:URI="a/en.m3u8",TYPE=AUDIO,GROUP-ID="233",LANGUAGE="en",NAME="English",DEFAULT=NO,AUTOSELECT=YES
            #EXT-X-MEDIA:URI="a/en-hi.m3u8",TYPE=AUDIO,GROUP-ID="234",LANGUAGE="en",NAME="English",DEFAULT=YES,AUTOSELECT=YES
            #EXT-X-MEDIA:URI="s/zh.m3u8",TYPE=SUBTITLES,GROUP-ID="vtt",LANGUAGE="zh",NAME="Chinese"
            #EXT-X-STREAM-INF:BANDWIDTH=14412549,CODECS="vp09.00.50.08,mp4a.40.2",RESOLUTION=2560x1440,AUDIO="234"
            v/1440.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=28892035,CODECS="vp09.00.51.08,mp4a.40.2",RESOLUTION=3840x2160,AUDIO="234",SUBTITLES="vtt"
            v/2160.m3u8
            #EXT-X-STREAM-INF:BANDWIDTH=90430,CODECS="vp09.00.10.08,mp4a.40.5",RESOLUTION=256x144,AUDIO="233"
            v/144.m3u8

            """
        let converted = try #require(HLSRemux.convertedVariant(master, base: base))
        #expect(converted.url.absoluteString == "https://cdn.test/hls/v/2160.m3u8" && converted.bandwidth == 28892035)
        #expect(converted.soundCodecs == ["mp4a.40.2"])
        #expect(converted.renditions == ["#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"English\",LANGUAGE=\"en\",DEFAULT=YES,AUTOSELECT=YES,URI=\"https://cdn.test/hls/a/en-hi.m3u8\""])
        // Any variant AVPlayer plays (YouTube's own list, H.264 to 1080p beside VP9), or one naming no codecs: as it is.
        let withH264 = master + "#EXT-X-STREAM-INF:BANDWIDTH=6229969,CODECS=\"avc1.64002A,mp4a.40.2\",RESOLUTION=1920x1080\nv/1080.m3u8\n"
        #expect(HLSRemux.convertedVariant(withH264, base: base) == nil)
        #expect(HLSRemux.convertedVariant(master + "#EXT-X-STREAM-INF:BANDWIDTH=1\nv/x.m3u8\n", base: base) == nil)
        #expect(HLSRemux.convertedVariant("#EXTM3U\n#EXTINF:1,\na.ts\n", base: base) == nil)
        // Its fragmented MP4 is read with each segment's initialization section; still not for an MPEG-TS conversion.
        let media = "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:5,\n1.m4s\n#EXT-X-MAP:URI=\"init2.mp4\"\n#EXTINF:5,\n2.m4s\n#EXT-X-ENDLIST"
        let segments = try #require(HLSRemux.segments(media, base: base, fragmented: true))
        #expect(segments.map { $0.initialization?.lastPathComponent } == ["init.mp4", "init2.mp4"])
        #expect(HLSRemux.segments(media, base: base) == nil)
        #expect(HLSRemux.segments("#EXTM3U\n#EXT-X-MAP:URI=\"i.mp4\",BYTERANGE=\"700@0\"\n#EXTINF:1,\na.m4s", base: base, fragmented: true) == nil)
    }

    /// A live channel's HEVC in MPEG-TS (an IPTV channel in 4K, #361). The repackaged playlist stays live and follows
    /// the source's as AVPlayer reloads it: segments keep their names as the window moves, a discontinuity's
    /// initialization segment outlasts the segment it began with, and a gap in the media sequence begins one.
    @Test func liveHEVCInTransportStreamFollowsItsPlaylist() async throws {
        let prefix = "live-\(UUID().uuidString)"
        for index in 0..<2 { _ = RangeServer.add("\(prefix)-\(index).ts", try Data(contentsOf: fixture("remux-hevc-ts-\(index).ts"))) }
        // The two clips over and over; each time the first comes back, its clock starts again.
        func source(_ sequence: Int, _ names: [Int]) -> URL {
            let lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:2", "#EXT-X-MEDIA-SEQUENCE:\(sequence)"]
                + names.enumerated().flatMap { index, name in
                    (index > 0 && name == 0 ? ["#EXT-X-DISCONTINUITY"] : []) + ["#EXTINF:2.000000,", "\(prefix)-\(name).ts"]
                }
            return RangeServer.add("\(prefix).m3u8", Data((lines.joined(separator: "\n") + "\n").utf8))
        }
        let master = try await HLSRemux.open(source(100, [0, 1, 0, 1]), headers: [:], network: RangeServer.session)
        defer { Remux.stop(master) }
        let folder = master.deletingLastPathComponent()
        func text(_ file: String) async throws -> String { String(decoding: try await fetch(folder.appending(path: file)), as: UTF8.self) }
        func moved(_ sequence: Int, _ names: [Int]) async throws -> String {
            _ = source(sequence, names)
            try await Task.sleep(for: .milliseconds(1100))
            return try await text("0.m3u8")
        }
        var video = try await text("0.m3u8")
        #expect(video.hasSuffix("""
        #EXT-X-TARGETDURATION:2
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-DISCONTINUITY-SEQUENCE:0
        #EXT-X-MAP:URI="0-0.mp4"
        #EXTINF:2.000000,
        0-0.m4s
        #EXTINF:2.000000,
        0-1.m4s
        #EXT-X-DISCONTINUITY
        #EXT-X-MAP:URI="0-2.mp4"
        #EXTINF:2.000000,
        0-2.m4s
        #EXTINF:2.000000,
        0-3.m4s

        """), "\(video)")
        // One segment joins and two leave the source; they stay listed (`liveBehind`), names as they were.
        video = try await moved(102, [0, 1, 0])
        #expect(video.contains("#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-DISCONTINUITY-SEQUENCE:0\n#EXT-X-MAP:URI=\"0-0.mp4\"\n"), "\(video)")
        #expect(video.hasSuffix("0-3.m4s\n#EXT-X-DISCONTINUITY\n#EXT-X-MAP:URI=\"0-4.mp4\"\n#EXTINF:2.000000,\n0-4.m4s\n"), "\(video)")
        // Two more join: the oldest leave, three behind the source's own.
        video = try await moved(105, [1, 1])
        #expect(video.contains("#EXT-X-MEDIA-SEQUENCE:2\n#EXT-X-DISCONTINUITY-SEQUENCE:0\n#EXT-X-DISCONTINUITY\n#EXT-X-MAP:URI=\"0-2.mp4\"\n#EXTINF:2.000000,\n0-2.m4s\n"), "\(video)")
        // The discontinuity's first segment leaves; its initialization segment stays, and is counted.
        video = try await moved(106, [1, 0])
        #expect(video.contains("#EXT-X-MEDIA-SEQUENCE:3\n#EXT-X-DISCONTINUITY-SEQUENCE:1\n#EXT-X-MAP:URI=\"0-2.mp4\"\n#EXTINF:2.000000,\n0-3.m4s\n"), "\(video)")
        #expect(RemuxPlan.box("hvcC", in: try await fetch(folder.appending(path: "0-2.mp4"))) != nil)
        #expect(try await text("1.m3u8").contains("1-3.m4s"))
        // Sequences 108 and 109 were missed: the next segment begins a discontinuity of its own.
        video = try await moved(110, [1])
        #expect(video.contains("#EXT-X-MEDIA-SEQUENCE:5\n#EXT-X-DISCONTINUITY-SEQUENCE:2\n#EXT-X-MAP:URI=\"0-4.mp4\"\n#EXTINF:2.000000,\n0-5.m4s\n"), "\(video)")
        #expect(video.hasSuffix("#EXT-X-DISCONTINUITY\n#EXT-X-MAP:URI=\"0-8.mp4\"\n#EXTINF:2.000000,\n0-8.m4s\n"), "\(video)")
        for file in ["0-8.mp4", "0-8.m4s", "1-8.m4s"] {
            let data = try await fetch(folder.appending(path: file))
            #expect(data.count > 8 && data.subdata(in: 4..<8) == Data((file.hasSuffix("mp4") ? "ftyp" : "moof").utf8), "\(file)")
        }
        // Asked for by AVPlayer (its picture), a segment stays listed however far the source moves on.
        _ = try await fetch(folder.appending(path: "0-5.m4s"))
        video = try await moved(115, [1, 1])
        // (Without it, one would leave: six listed, the source's two and three behind.)
        #expect(video.contains("#EXT-X-MEDIA-SEQUENCE:5\n") && video.hasSuffix("0-10.m4s\n"), "\(video)")
        // Repackaged, AVPlayer shows the live picture.
        let played = await picture(master)
        #expect(played.status == .readyToPlay && played.size == CGSize(width: 320, height: 180) && played.video, "\(played)")
    }

    /// Segments disguised behind an image header, AES-128 encrypted (the IV from the media sequence), and an advert's
    /// discontinuity, which gets its own initialization segment.
    @Test func encryptedDisguisedSegmentsAcrossADiscontinuityPlay() async throws {
        let key = Data((0..<16).map { UInt8($0 * 7) })
        let keyURL = RangeServer.add("key-\(UUID().uuidString).bin", key)
        let image = Data([137, 80, 78, 71, 13, 10, 26, 10]) + Data(repeating: 0, count: 60)
        let url = try hevcTransportStream({ text in
            var text = text.replacingOccurrences(of: "#EXT-X-MEDIA-SEQUENCE:0",
                                                 with: "#EXT-X-MEDIA-SEQUENCE:5\n#EXT-X-KEY:METHOD=AES-128,URI=\"\(keyURL.absoluteString)\"")
            if let last = text.range(of: "#EXTINF", options: .backwards) { text.insert(contentsOf: "#EXT-X-DISCONTINUITY\n", at: last.lowerBound) }
            return text
        }, segment: { index, data in try Self.encrypt(image + data, key: key, iv: HLSRemux.iv(5 + index)) })
        let master = try await HLSRemux.open(url, headers: [:], network: RangeServer.session)
        defer { Remux.stop(master) }
        #expect(!String(decoding: try await fetch(master), as: UTF8.self).contains("CODECS"))
        let text = String(decoding: try await fetch(master.deletingLastPathComponent().appending(path: "0.m3u8")), as: UTF8.self)
        #expect(text.contains("#EXT-X-DISCONTINUITY\n#EXT-X-MAP:URI=\"0-1.mp4\"\n#EXTINF:2.000000,\n0-1.m4s"))
        let later = try await fetch(master.deletingLastPathComponent().appending(path: "0-1.mp4"))
        #expect(RemuxPlan.box("hvcC", in: later) != nil)
        let played = await picture(master)
        #expect(played.status == .readyToPlay && played.size == CGSize(width: 320, height: 180))
    }

    /// HDR10 HEVC in MPEG-TS. Where HDR plays it is copied and named PQ; where it doesn't (an SDR screen, a mirrored or
    /// recorded one) AVPlayer refuses that variant at once (-1002, #345), so the picture is tone mapped to SDR.
    @Test func hdrInTransportStreamHLSIsToneMappedWhereHDRDoesNotPlay() async throws {
        let copied = try await HLSRemux.open(try hevcTransportStream(named: "remux-hevc-pq"), headers: [:], network: RangeServer.session)
        defer { Remux.stop(copied) }
        #expect(Remux.isHDR(copied) && Remux.isSegmented(copied))
        #expect(String(decoding: try await fetch(copied), as: UTF8.self).contains("VIDEO-RANGE=PQ"))
        let master = try await HLSRemux.open(try hevcTransportStream(named: "remux-hevc-pq"), headers: [:], network: RangeServer.session,
                                             device: .init(hdr: false))
        defer { Remux.stop(master) }
        #expect(!Remux.isHDR(master))
        let text = String(decoding: try await fetch(master), as: UTF8.self)
        #expect(text.contains("CODECS=\"hvc1.1.") && text.contains("RESOLUTION=320x180") && !text.contains("VIDEO-RANGE"))
        let session = try #require(RemuxStore.shared.segmented(master.deletingLastPathComponent().lastPathComponent))
        let first = try await session.output(0), second = try await session.output(1)
        #expect(first.toneMapped && first.initializations[0] == second.initializations[0])
        let played = await picture(master)
        #expect(played.status == .readyToPlay && played.size == CGSize(width: 320, height: 180) && played.video)
    }

    /// The mpv engine (`Docs/mpv-player-plan.md`) takes over a file with its source still open, and stops the repackager.
    /// Dolby Vision 5 converted to SDR isn't offered to it: only the repackager reshapes its colours.
    @Test func handOffKeepsTheSourceOpenAndLeavesDolbyVision5() async throws {
        let url = try await Remux.open(try Remux.fileSource(fixture("remux-dv5-reshape.mkv")), subtitles: [], headers: [:],
                                       session: RangeServer.session, translator: nil, device: .init(hdr: false))
        #expect(!Remux.convertsHDRPicture(url) && Remux.dolbyVisionSource(url)?.isDeclared == true)
        let source = try #require(Remux.handOff(url))
        #expect(!Remux.isRemuxed(url) && Remux.handOff(url) == nil)
        // The repackager's thread winds down without closing the file.
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await source.read(at: 0, count: 4) == Data([0x1A, 0x45, 0xDF, 0xA3]))
        await source.close()
    }

    /// Dolby Vision 5 where HDR doesn't show is reshaped from its own colours and converted to SDR: an orange glass ball
    /// stays orange, where shown as it is it was magenta, and the hand purple. Where HDR shows it is served as it is.
    @Test func dolbyVision5IsReshapedIntoSDRWhereHDRDoesNotShow() async throws {
        func open(hdr: Bool) async throws -> URL {
            try await Remux.open(try Remux.fileSource(fixture("remux-dv5-reshape.mkv")), subtitles: [], headers: [:], session: RangeServer.session,
                                 translator: nil, device: .init(hdr: hdr))
        }
        let kept = try await open(hdr: true)
        let original = String(decoding: try await fetch(kept), as: UTF8.self)
        Remux.stop(kept)
        #expect(original.contains("CODECS=\"dvh1.05.") && original.contains("VIDEO-RANGE=PQ"), "\(original)")
        let url = try await open(hdr: false)
        defer { Remux.stop(url) }
        #expect(!Remux.isHDR(url) && !Remux.isDolbyVision(url) && Remux.droppedDolbyVision(url) == 5)
        #expect(!Remux.dolbyVisionConversionFailed(url, refused: false) && Remux.dolbyVisionConversionFailed(url, refused: true))
        let master = String(decoding: try await fetch(url), as: UTF8.self)
        #expect(master.contains("CODECS=\"hvc1.") && !master.contains("dvh1") && !master.contains("VIDEO-RANGE=PQ"), "\(master)")
        let folder = url.deletingLastPathComponent()
        let movie = FileManager.default.temporaryDirectory.appending(path: "dv5-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: movie) }
        try (try await fetch(folder.appending(path: "0.mp4")) + (try await fetch(folder.appending(path: "0-0.m4s")))).write(to: movie)
        let asset = AVURLAsset(url: movie)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC)
        #expect(CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
                == kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        #expect(reader.startReading())
        let frame = try #require(output.copyNextSampleBuffer().flatMap(CMSampleBufferGetImageBuffer))
        #expect(CVPixelBufferGetWidth(frame) == 256 && CVPixelBufferGetHeight(frame) == 144)
        /// The average red, green and blue of a part of the picture.
        func average(x: Int, y: Int, width: Int, height: Int) -> (r: Int, g: Int, b: Int) {
            CVPixelBufferLockBaseAddress(frame, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
            let base = CVPixelBufferGetBaseAddress(frame)!, stride = CVPixelBufferGetBytesPerRow(frame)
            var sum = (0, 0, 0)
            for row in y..<(y + height) {
                let pixels = (base + row * stride).assumingMemoryBound(to: UInt8.self)
                for column in x..<(x + width) { sum = (sum.0 + Int(pixels[column * 4 + 2]), sum.1 + Int(pixels[column * 4 + 1]), sum.2 + Int(pixels[column * 4])) }
            }
            let count = width * height
            return (sum.0 / count, sum.1 / count, sum.2 / count)
        }
        // Shown as it is: ball (182, 90, 152), hand (61, 41, 51). Reshaped: about (253, 113, 2) and (111, 72, 42).
        let ball = average(x: 164, y: 72, width: 40, height: 32), hand = average(x: 16, y: 120, width: 64, height: 24)
        #expect(ball.r > 200 && ball.g > ball.b + 40 && ball.r > ball.g + 60, "\(ball)")
        #expect(hand.r > hand.g + 15 && hand.g > hand.b + 10, "\(hand)")
    }

    /// H.264 with MPEG-1 Layer II sound in MPEG-TS, as many IPTV channels send it: AVPlayer refuses it ('fmt?'), so it
    /// is repackaged, the picture copied and the sound converted to AAC.
    @Test func hlsWithSoundAVPlayerCantDecodeIsConverted() async throws {
        let name = "mp2-\(UUID().uuidString)"
        _ = RangeServer.add("\(name).ts", try Data(contentsOf: fixture("remux-h264-mp2.ts")))
        let url = RangeServer.add("\(name).m3u8", Data("#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:0.4,\n\(name).ts\n#EXT-X-ENDLIST\n".utf8))
        let master = try await HLSRemux.open(url, headers: [:], network: RangeServer.session)
        defer { Remux.stop(master) }
        let text = String(decoding: try await fetch(master), as: UTF8.self)
        #expect(text.contains("CODECS=\"avc1.") && text.contains(",mp4a.40.2\""), "\(text)")
        let session = try #require(RemuxStore.shared.segmented(master.deletingLastPathComponent().lastPathComponent))
        let output = try await session.output(0)
        #expect(output.video == "h264" && output.audio == "aac" && output.audioConverted)
        let played = await picture(master)
        #expect(played.status == .readyToPlay && played.size == CGSize(width: 320, height: 180) && played.video, "\(played)")
    }

    /// A live stream's downloads run four at a time; the earliest waiting goes next.
    @Test func fetchGateLetsTheEarliestGoNext() async {
        let gate = FetchGate(limit: 1)
        await gate.enter(0)
        let order = OSAllocatedUnfairLock(initialState: [Int]())
        let later = Task { await gate.enter(9); order.withLock { $0.append(9) }; gate.leave() }
        try? await Task.sleep(for: .milliseconds(50))
        let sooner = Task { await gate.enter(3); order.withLock { $0.append(3) }; gate.leave() }
        try? await Task.sleep(for: .milliseconds(50))
        gate.leave()
        await later.value; await sooner.value
        #expect(order.withLock { $0 } == [3, 9])
    }

    @Test func hlsWhosePictureAVPlayerShowsIsLeftAlone() async throws {
        let name = "h264-\(UUID().uuidString)"
        _ = RangeServer.add("\(name).ts", try Data(contentsOf: fixture("remux-h264.ts")))
        let url = RangeServer.add("\(name).m3u8", Data("#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:0.2,\n\(name).ts\n#EXT-X-ENDLIST\n".utf8))
        await #expect(throws: (any Error).self) { try await HLSRemux.open(url, headers: [:], network: RangeServer.session) }
        // Nor is a live one.
        let live = RangeServer.add("live-\(name).m3u8", Data("#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:0.2,\n\(name).ts\n".utf8))
        await #expect(throws: (any Error).self) { try await HLSRemux.open(live, headers: [:], network: RangeServer.session) }
    }

    private static func encrypt(_ data: Data, key: Data, iv: Data) throws -> Data {
        var output = Data(count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let capacity = output.count
        let status = output.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { bytes in
                key.withUnsafeBytes { key in
                    iv.withUnsafeBytes { iv in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), key.baseAddress,
                                kCCKeySizeAES128, iv.baseAddress, bytes.baseAddress, data.count, out.baseAddress, capacity, &moved)
                    }
                }
            }
        }
        try #require(status == kCCSuccess)
        return output.prefix(moved)
    }
}

/// The boxes of a fragmented MP4 that time its samples: the header's timescale and default sample duration, and when
/// each of a media segment's samples starts, from its fragment's decode time, up to where the last one ends.
struct MP4Boxes {
    let bytes: [UInt8]
    init(_ data: Data) { bytes = [UInt8](data) }

    private func integer(_ at: Int, _ size: Int) -> Int64 { (0..<size).reduce(Int64(0)) { $0 << 8 | Int64(bytes[at + $1]) } }

    /// The payloads of the boxes along `path` (each one inside the one before it), between `from` and `to`.
    func boxes(_ path: [String], from: Int = 0, to: Int? = nil) -> [Range<Int>] {
        var found: [Range<Int>] = []
        var at = from
        let end = to ?? bytes.count
        while at + 8 <= end {
            var size = Int(integer(at, 4)), header = 8
            if size == 1 { size = Int(integer(at + 8, 8)); header = 16 } else if size == 0 { size = end - at }
            guard size >= header, at + size <= end else { break }
            if String(decoding: bytes[at + 4 ..< at + 8], as: UTF8.self) == path[0] {
                if path.count == 1 { found.append(at + header ..< at + size) }
                else { found += boxes(Array(path.dropFirst()), from: at + header, to: at + size) }
            }
            at += size
        }
        return found
    }

    var timescale: Int? {
        guard let mdhd = boxes(["moov", "trak", "mdia", "mdhd"]).first else { return nil }
        return Int(integer(mdhd.lowerBound + (bytes[mdhd.lowerBound] == 1 ? 20 : 12), 4))
    }

    var defaultDuration: Int64 { boxes(["moov", "mvex", "trex"]).first.map { integer($0.lowerBound + 12, 4) } ?? 0 }

    /// From the first fragment's decode time to the end of the last one's samples.
    func span(defaultDuration: Int64) -> (start: Int64, end: Int64)? {
        guard let times = sampleTimes(defaultDuration: defaultDuration), let start = times.first, let end = times.last else { return nil }
        return (start, end)
    }

    /// Each fragment's sample start times and then where its last sample ends; nil when a fragment has no decode time.
    func sampleTimes(defaultDuration: Int64) -> [Int64]? {
        var times: [Int64] = []
        for traf in boxes(["moof", "traf"]) {
            guard let tfdt = boxes(["tfdt"], from: traf.lowerBound, to: traf.upperBound).first else { return nil }
            var time = integer(tfdt.lowerBound + 4, bytes[tfdt.lowerBound] == 1 ? 8 : 4)
            var duration = defaultDuration
            if let tfhd = boxes(["tfhd"], from: traf.lowerBound, to: traf.upperBound).first {
                let flags = integer(tfhd.lowerBound + 1, 3)
                var at = tfhd.lowerBound + 8 + (flags & 0x1 != 0 ? 8 : 0) + (flags & 0x2 != 0 ? 4 : 0)
                if flags & 0x8 != 0 { duration = integer(at, 4); at += 4 }
            }
            for trun in boxes(["trun"], from: traf.lowerBound, to: traf.upperBound) {
                let flags = integer(trun.lowerBound + 1, 3), count = Int(integer(trun.lowerBound + 4, 4))
                var at = trun.lowerBound + 8 + (flags & 0x1 != 0 ? 4 : 0) + (flags & 0x4 != 0 ? 4 : 0)
                let fields = [0x100, 0x200, 0x400, 0x800].filter { flags & Int64($0) != 0 }.count
                for _ in 0..<count {
                    times.append(time)
                    time += flags & 0x100 != 0 ? integer(at, 4) : duration
                    at += fields * 4
                }
            }
            times.append(time)
        }
        return times
    }
}

/// A file read slowly and a little at a time, like a drive in a slow stretch. After `watch` it notes how far it was
/// read.
private final class TricklingSource: RemuxSource, @unchecked Sendable {
    private let file: RemuxSource
    private let lock = NSLock()
    private var end: Int64 = 0
    private var watching = false
    init(_ file: RemuxSource) { self.file = file }
    var length: Int64 { file.length }
    var transfer: (received: Int64, host: String?)? { nil }
    var furthest: Int64 { lock.withLock { end } }
    func watch() { lock.withLock { watching = true } }

    func read(at offset: Int64, count: Int) async throws -> Data {
        try await Task.sleep(for: .milliseconds(150))
        let data = try await file.read(at: offset, count: min(count, 8192))
        lock.withLock { if watching { end = max(end, offset + Int64(data.count)) } }
        return data
    }

    func close() async { await file.close() }
}

/// #3509: a 4K episode whose first segment (titles over a still) came to 1.2 Mbps declared 1.8 Mbps, and AVPlayer
/// rejected its 17 Mbps segments as over the variant's bandwidth.
@Test func repackagedHLSDeclaresEnoughBandwidthForItsPicture() {
    #expect(HLSRemuxSession.bandwidth(bytes: 1_715_124, seconds: 11.3, width: 3840, height: 1608) >= 100_000_000)
    #expect(HLSRemuxSession.bandwidth(bytes: 1_994_680, seconds: 11.6, width: 3840, height: 2160) >= 24_000_000)
    // A busy first segment still counts, with room above it.
    #expect(HLSRemuxSession.bandwidth(bytes: 10_000_000, seconds: 10, width: 1280, height: 720) == 12_000_000)
    #expect(HLSRemuxSession.bandwidth(bytes: 0, seconds: 0, width: 0, height: 0) == 8_000_000)
}

@Test func remuxForwardBufferDurationCapsLoopbackReadAhead() {
    #if os(macOS)
    #expect(Remux.forwardBufferDuration(physicalMemory: 3 << 30) == 60)
    #expect(Remux.forwardBufferDuration(physicalMemory: 16 << 30) == 60)
    #else
    #expect(Remux.forwardBufferDuration(physicalMemory: 3 << 30) == 20)
    #expect(Remux.forwardBufferDuration(physicalMemory: 4 << 30) == 20)
    #expect(Remux.forwardBufferDuration(physicalMemory: 6 << 30) == 30)
    #endif
}
