import Foundation
import Network
import os
import Testing
@testable import TVCore

struct FLVLiveTests {
    private typealias Tag = FLVTagReader.Tag

    private static let avcConfig = Data([0x17, 0x00, 0, 0, 0, 1, 2, 3])
    private static let aacConfig = Data([0xAF, 0x00, 0x12, 0x10])
    private static func video(_ time: UInt32, key: Bool) -> Tag { Tag(type: 9, time: time, body: Data([key ? 0x17 : 0x27, 0x01, 0, 0, 0, 9, 9])) }
    private static func audio(_ time: UInt32) -> Tag { Tag(type: 8, time: time, body: Data([0xAF, 0x01, 7, 7])) }

    private static func file(_ tags: [Tag]) -> Data {
        var data = Data([0x46, 0x4C, 0x56, 0x01, 0x05, 0, 0, 0, 9, 0, 0, 0, 0])
        for tag in tags { FLVSegmenter.write(tag, to: &data) }
        return data
    }

    @Test func tagsAreReadAcrossArbitraryChunks() throws {
        let tags = [Tag(type: 9, time: 0, body: Self.avcConfig), Self.video(0, key: true), Self.audio(23), Self.video(0x0123_4567, key: false)]
        let data = Self.file(tags)
        var reader = FLVTagReader()
        var read: [Tag] = []
        var offset = 0
        for size in [1, 5, 9, 2, 30, 7, 1000] where offset < data.count {
            let end = min(data.count, offset + size)
            read += try reader.append(data[offset..<end])
            offset = end
        }
        #expect(read == tags)
        // Times above 24 bits keep their extension byte.
        #expect(read.last?.time == 0x0123_4567)
    }

    @Test func notFLVIsRefused() {
        var reader = FLVTagReader()
        #expect(throws: FLVTagReader.Failure.self) { try reader.append(Data("#EXTM3U\n#EXT-X-VERSION:3\n".utf8)) }
    }

    @Test func aPlainVideoFileIsReportedAsNotFLV() async throws {
        // A plugin labelled an MP4 file "flv" (AngelLive's Hongguo episodes, #1047): it says so, so the caller can play it as it is.
        // The session is started directly: the shared store keeps three, and parallel tests would close it.
        let file = FileManager.default.temporaryDirectory.appending(path: "flv-\(UUID().uuidString).mp4")
        try (Data([0, 0, 0, 0x20]) + Data("ftypisom".utf8) + Data(count: 4096)).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let session = FLVLiveSession(url: file, headers: [:], device: RemuxSession.device())
        defer { session.close() }
        await #expect(throws: FLVLive.NotFLV.self) { try await session.start() }
    }

    @Test func pluginVideoFilesLabelledFLVAreNotFLV() {
        let reply: JSONValue = .array([.object(["cdn": .string("选集"), "qualitys": .array([
            .object(["title": .string("第1集"), "liveCodeType": .string("flv"),
                     "url": .string("https://v11-hgweb.qznovelvod.com/abc/6af2/video/tos/cn/tos-cn-v-6fcc8e/6d09/?a=8662&mime_type=video_mp4&qs=0")]),
            .object(["title": .string("原画"), "liveCodeType": .string("flv"),
                     "url": .string("https://tx-flv-web.yy.com/live/abc?wsSecret=1")]),
        ])])])
        #expect(LivePluginCatalog.options(reply).map(\.flv) == [false, true])
    }

    @Test func runsBeginAtKeyframesAfterTheMinimum() throws {
        var segmenter = FLVSegmenter()
        var runs: [FLVSegmenter.Run] = []
        let tags: [Tag] = [Self.video(0, key: false), // before any configuration or keyframe: dropped
                           Tag(type: 9, time: 0, body: Self.avcConfig), Tag(type: 8, time: 0, body: Self.aacConfig),
                           Self.video(40, key: false), // still before the first keyframe: dropped
                           Self.video(1000, key: true), Self.audio(1010), Self.video(2000, key: true), // 1 s: too short to cut
                           Self.video(3000, key: true), Self.audio(3010), Self.video(4500, key: false), Self.video(5000, key: true)]
        for tag in tags { if let run = segmenter.add(tag) { runs.append(run) } }
        #expect(runs.count == 2)
        #expect(runs.map(\.start) == [1000, 3000])
        #expect(runs.map(\.duration) == [2, 2])
        #expect(runs.allSatisfy { !$0.discontinuity })
        // Each run is a playable file: configurations first, then its own tags.
        var reader = FLVTagReader()
        let first = try reader.append(runs[0].file)
        #expect(first.map(\.type) == [9, 8, 9, 8, 9])
        #expect(first[0].body == Self.avcConfig && first[1].body == Self.aacConfig)
        #expect(first.map(\.time) == [1000, 1000, 1000, 1010, 2000])
    }

    @Test func jumpsAndNewConfigurationsBeginDiscontinuities() {
        var segmenter = FLVSegmenter()
        var runs: [FLVSegmenter.Run] = []
        let tags: [Tag] = [Tag(type: 9, time: 0, body: Self.avcConfig), Self.video(0, key: true), Self.video(2000, key: true),
                           // The source reconnected: times begin again.
                           Self.video(100, key: true), Self.video(2200, key: true),
                           // Another picture size.
                           Tag(type: 9, time: 2300, body: Data([0x17, 0x00, 0, 0, 0, 4, 5, 6])), Self.video(2300, key: true), Self.video(4400, key: true)]
        for tag in tags { if let run = segmenter.add(tag) { runs.append(run) } }
        #expect(runs.map(\.start) == [0, 2000, 100, 2200, 2300])
        #expect(runs.map(\.discontinuity) == [false, false, true, false, true])
        // The run cut by the new configuration lasts until it.
        #expect(runs[3].duration == 0.1)
    }

    @Test func legacyHEVCBecomesEnhancedRTMP() {
        // Codec id 12: SequenceStart with composition time 0, then the record.
        let config = FLVSegmenter.enhanced(Tag(type: 9, time: 0, body: Data([0x1C, 0x00, 0, 0, 0, 0xAA, 0xBB])))
        #expect(config.body == Data([0x90, 0x68, 0x76, 0x63, 0x31, 0xAA, 0xBB]))
        #expect(FLVSegmenter.isVideoConfig(config.body))
        let frame = FLVSegmenter.enhanced(Tag(type: 9, time: 40, body: Data([0x2C, 0x01, 0, 0, 0x21, 0xCC])))
        #expect(frame.body == Data([0xA1, 0x68, 0x76, 0x63, 0x31, 0, 0, 0x21, 0xCC]))
        #expect(!FLVSegmenter.isKeyframe(frame.body))
        // H.264 is left as it is.
        let avc = Self.video(0, key: true)
        #expect(FLVSegmenter.enhanced(avc) == avc)
    }
}

// MARK: Going on from a fresh address

extension FLVLiveTests {
    @Test func aResumedStreamSkipsPicturesAlreadyPlayed() throws {
        var first = FLVSegmenter()
        _ = first.add(Tag(type: 9, time: 0, body: Self.avcConfig))
        for time: UInt32 in [0, 2000, 4000] { _ = first.add(Self.video(time, key: true)) }
        _ = first.add(Self.video(4040, key: false))
        // The connection ended: the run under way is kept.
        let finished = first.finish()
        let tail = try #require(finished)
        #expect(tail.start == 4000 && abs(tail.duration - 0.041) < 0.0001 && !tail.discontinuity)
        #expect(first.lastEnd == 4041)
        // The new connection begins at pictures the server still had.
        var resumed = FLVSegmenter.resuming(after: first.lastEnd)
        _ = resumed.add(Tag(type: 9, time: 0, body: Self.avcConfig))
        for time: UInt32 in [2000, 4000, 6000] {
            let closed = resumed.add(Self.video(time, key: true))
            #expect(closed == nil)
        }
        let closed = resumed.add(Self.video(8000, key: true))
        let run = try #require(closed)
        #expect(run.start == 6000 && run.duration == 2 && run.discontinuity)
        // A clock that began again plays on.
        var reset = FLVSegmenter.resuming(after: 200_000)
        _ = reset.add(Tag(type: 9, time: 0, body: Self.avcConfig))
        _ = reset.add(Self.video(0, key: true))
        let restarted = reset.add(Self.video(2000, key: true))
        let again = try #require(restarted)
        #expect(again.start == 0 && again.discontinuity)
        var empty = FLVSegmenter()
        let nothing = empty.finish()
        #expect(nothing == nil)
    }

    @Test func aStreamWhoseConnectionEndsGoesOnFromAFreshAddress() async throws {
        let stream = try Data(contentsOf: try #require(Bundle.module.url(forResource: "live-h264-aac", withExtension: "flv", subdirectory: "Fixtures")))
        // The first address stops halfway, as one that expired does; the fresh one gives the stream from its start
        // again, as a CDN begins at a picture it still has. After that there is no fresh address, and the stream ends.
        let server = try await LiveServer.start(["/first.flv": stream.prefix(stream.count / 2), "/fresh.flv": stream])
        defer { server.stop() }
        let port = server.port
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let session = FLVLiveSession(url: URL(string: "http://127.0.0.1:\(port)/first.flv")!, headers: [:], device: RemuxSession.device()) {
            let count = asked.withLock { $0 += 1; return $0 }
            return count == 1 ? (URL(string: "http://127.0.0.1:\(port)/fresh.flv")!, ["X-Renewed": "1"]) : nil
        }
        defer { session.close() }
        try await session.start()
        var playlist = ""
        for _ in 0..<80 where !playlist.contains("#EXT-X-ENDLIST") {
            playlist = await session.playlist(0) ?? ""
            if !playlist.contains("#EXT-X-ENDLIST") { try await Task.sleep(for: .milliseconds(250)) }
        }
        #expect(playlist.contains("#EXT-X-ENDLIST"))
        #expect(asked.withLock { $0 } == 2)
        #expect(server.headers("/fresh.flv")["x-renewed"] == "1")
        let lines = playlist.components(separatedBy: "\n")
        // One playlist throughout: the fresh connection's runs follow a discontinuity, and nothing plays twice (the
        // stream lasts 6 s; a little at the cut may be lost, never repeated).
        #expect(lines.filter { $0 == "#EXT-X-DISCONTINUITY" }.count == 1)
        let total = lines.filter { $0.hasPrefix("#EXTINF:") }.compactMap { Double($0.dropFirst(8).dropLast()) }.reduce(0, +)
        #expect(total > 4.5 && total < 6.3, "listed \(total) s")
        for name in lines where name.hasSuffix(".m4s") {
            let index = try #require(Int(name.dropFirst(2).dropLast(4)))
            let media = try await session.segment(track: 0, index: index)
            #expect(!media.isEmpty)
        }
    }

    /// Only what came as a broadcast does goes on from the same address (#9488): not a recording from a live playlist.
    @Test func aRecordingIsNoBroadcast() {
        let began = Date()
        func broadcast(after seconds: Double, media: Double, length: Bool = false) -> Bool {
            FLVLiveSession.Pace(began: began, hasLength: length, media: media).isBroadcast(at: began + seconds)
        }
        #expect(broadcast(after: 304, media: 310))
        #expect(!broadcast(after: 304, media: 310, length: true))
        #expect(!broadcast(after: 60, media: 1200)) // Came far faster than it plays.
        #expect(!broadcast(after: 3, media: 6)) // Too short to tell.
    }

    /// A recording that ends isn't read again from its start.
    @Test func aRecordingFromALivePlaylistEndsOnce() async throws {
        let stream = try Data(contentsOf: try #require(Bundle.module.url(forResource: "live-h264-aac", withExtension: "flv", subdirectory: "Fixtures")))
        let server = try await LiveServer.start(["/file.flv": stream])
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/file.flv"))
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let session = FLVLiveSession(url: url, headers: [:], device: RemuxSession.device(), renew: { asked.withLock { $0 += 1 }; return (url, [:]) },
                                     onlyBroadcast: true)
        defer { session.close() }
        try await session.start()
        var playlist = ""
        for _ in 0..<40 where !playlist.contains("#EXT-X-ENDLIST") {
            playlist = await session.playlist(0) ?? ""
            if !playlist.contains("#EXT-X-ENDLIST") { try await Task.sleep(for: .milliseconds(250)) }
        }
        #expect(playlist.contains("#EXT-X-ENDLIST"))
        #expect(asked.withLock { $0 } == 0)
    }

    @Test func failedCutsAreSkippedBeforePublishingTheLivePlaylist() async throws {
        let resource = try #require(Bundle.module.url(forResource: "live-h264-aac", withExtension: "flv", subdirectory: "Fixtures"))
        var cutter = FLVCutter()
        let playable = try #require(cutter.feed(Data(contentsOf: resource)).first)
        let broken = FLVSegmenter.Run(file: Data([0]), start: 0, duration: 2, discontinuity: false)
        let server = try await LiveServer.start(["/stream": Data([0])])
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/stream"))
        let runs = [broken, playable, broken, playable]
        let session = FLVLiveSession(url: url, headers: [:], device: RemuxSession.device(), cutter: FixedCuts(runs: runs))
        defer { session.close() }

        try await session.start()
        let playlist = try #require(await session.playlist(0))
        #expect(playlist.contains("#EXT-X-MEDIA-SEQUENCE:0"))
        #expect(playlist.contains("#EXT-X-DISCONTINUITY\n#EXT-X-MAP:URI=\"0-1.mp4\""))
        #expect(playlist.split(separator: "\n").filter { $0.hasSuffix(".m4s") } == ["0-0.m4s", "0-1.m4s"])
        for index in 0...1 {
            let video = try await session.segment(track: 0, index: index)
            let audio = try await session.segment(track: 1, index: index)
            #expect(!video.isEmpty && !audio.isEmpty)
        }
    }

    @Test func alignsBothPlaylistsAfterARecoveryCutFails() async throws {
        let source = try #require(Bundle.module.url(forResource: "remux-hevc-ts-0", withExtension: "ts", subdirectory: "Fixtures"))
        let bytes = try Data(contentsOf: source)
        let normal = FLVSegmenter.Run(file: bytes, start: 1480, duration: 2, discontinuity: false, tsStart: 185_280)
        let broken = FLVSegmenter.Run(file: Data([0]), start: 0, duration: 2, discontinuity: true, tsStart: 0)
        let server = try await LiveServer.start(["/stream": Data([0])])
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/stream"))
        let session = FLVLiveSession(url: url, headers: [:], device: .init(), cutter: FixedCuts(runs: [normal, broken, normal]))
        defer { session.close() }
        try await session.start()
        var playlist = ""
        for _ in 0..<80 where !playlist.contains("#EXT-X-ENDLIST") {
            playlist = await session.playlist(0) ?? ""
            if !playlist.contains("#EXT-X-ENDLIST") { try await Task.sleep(for: .milliseconds(250)) }
        }
        let audioPlaylist = try #require(await session.playlist(1))
        #expect(playlist.contains("#EXT-X-DISCONTINUITY\n#EXT-X-MAP:URI=\"0-1.mp4\""))
        #expect(audioPlaylist.contains("#EXT-X-DISCONTINUITY\n#EXT-X-MAP:URI=\"1-1.mp4\""))
        let expected = try HLSRemux.repackage(bytes, device: .init(), requireSourceAudio: true, audioNotBeforeTS: 185_280)
        let audio = try await session.segment(track: 1, index: 1)
        #expect(audio == expected.media[1])
    }

    @Test func alignsAudioWhenTheLiveVideoFormatChanges() async throws {
        let hevc = try #require(Bundle.module.url(forResource: "remux-hevc-ts-0", withExtension: "ts", subdirectory: "Fixtures"))
        let h264 = try #require(Bundle.module.url(forResource: "remux-h264-mp2", withExtension: "ts", subdirectory: "Fixtures"))
        let first = FLVSegmenter.Run(file: try Data(contentsOf: hevc), start: 1480, duration: 2, discontinuity: false, tsStart: 133_200)
        let secondBytes = try Data(contentsOf: h264)
        let second = FLVSegmenter.Run(file: secondBytes, start: 1410, duration: 1, discontinuity: false, tsStart: 135_000)
        let server = try await LiveServer.start(["/stream": Data([0])])
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/stream"))
        let session = FLVLiveSession(url: url, headers: [:], device: .init(), cutter: FixedCuts(runs: [first, second]))
        defer { session.close() }
        try await session.start()
        var playlist = ""
        for _ in 0..<80 where !playlist.contains("#EXT-X-ENDLIST") {
            playlist = await session.playlist(0) ?? ""
            if !playlist.contains("#EXT-X-ENDLIST") { try await Task.sleep(for: .milliseconds(250)) }
        }
        #expect(playlist.contains("#EXT-X-DISCONTINUITY\n#EXT-X-MAP:URI=\"0-1.mp4\""))
        let expected = try HLSRemux.repackage(secondBytes, device: .init(), requireSourceAudio: true, audioNotBeforeTS: 135_000)
        let audio = try await session.segment(track: 1, index: 1)
        // The MPEG-1 Layer II sound is converted to AAC, so the samples' times are compared and not their bytes: given
        // the very same sound, AudioToolbox's AAC encoder shares its bits between frames a little differently with the
        // alignment of the stack it is called on (every 64 bytes it repeats), and the session calls it on another path
        // than this test. Where the sound starts and how many frames it has is what the alignment is about.
        let duration = MP4Boxes(try #require(expected.initializations[1])).defaultDuration
        let times = try #require(MP4Boxes(audio).sampleTimes(defaultDuration: duration))
        #expect(times == MP4Boxes(try #require(expected.media[1])).sampleTimes(defaultDuration: duration))
    }

    @Test func cancellingRepeatedTransportOpensKeepsTheExistingSession() async throws {
        let server = try await LiveServer.start([:])
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/stall"))
        let store = RemuxStore()
        let existing = FLVLiveSession(url: url, headers: [:], device: .init())
        store.add(existing)
        defer { store.remove(existing.id)?.close() }
        for index in 0..<5 {
            let path = "/stall?try=\(index)"
            let requested = try #require(URL(string: "http://127.0.0.1:\(server.port)\(path)"))
            let opening = Task { try await TSLive.open(requested, headers: [:], store: store) }
            for _ in 0..<100 where server.headers(path).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            #expect(!server.headers(path).isEmpty)
            opening.cancel()
            _ = try? await opening.value
            #expect(store.contains(existing.id))
        }
    }

    @Test func closingLiveSessionBeforeStartFailsWithoutOpeningAConnection() async throws {
        let server = try await LiveServer.start([:])
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/stall?closed=1"))
        let session = FLVLiveSession(url: url, headers: [:], device: .init(), cutter: TSCutter())
        session.close()
        await #expect(throws: CancellationError.self) { try await session.start() }
        #expect(server.headers("/stall?closed=1").isEmpty)
    }
}

extension FLVLiveTests {
    @Test func replayProbeDoesNotFetchMasterRenditions() async throws {
        let master = Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000000\nvariant.m3u8\n".utf8)
        let variant = Data("#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nsegment.ts\n".utf8)
        let server = try await LiveServer.start(["/master.m3u8": master, "/variant.m3u8": variant])
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/master.m3u8"))
        let probe = HLSProxy(headers: ["X-Replay-Probe": "yes"])
        _ = try await probe.start(url: url, patience: .probe)
        await probe.stop()
        #expect(!server.headers("/master.m3u8").isEmpty)
        #expect(server.headers("/variant.m3u8").isEmpty)
    }

    /// A replay URL can end in .m3u8 while its redirected response is continuous HEVC MPEG-TS.
    @Test(.timeLimit(.minutes(1))) func replayNamedM3U8CanBeOpenedAsContinuousTS() async throws {
        let first = try #require(Bundle.module.url(forResource: "remux-hevc-ts-0", withExtension: "ts", subdirectory: "Fixtures"))
        let second = try #require(Bundle.module.url(forResource: "remux-hevc-ts-1", withExtension: "ts", subdirectory: "Fixtures"))
        let stream = try Data(contentsOf: first) + Data(contentsOf: second)
        let server = try await LiveServer.start(["/catchup.m3u8": stream])
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/catchup.m3u8"))
        let proxy = HLSProxy(headers: [:])
        await #expect(throws: HLSProxy.Failure.notPlaylist("mpeg-ts")) {
            _ = try await proxy.start(url: url, patience: .probe)
        }
        let master = try await TSLive.open(url, headers: [:])
        defer { Remux.stop(master) }
        let (data, response) = try await URLSession.shared.data(from: master)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let playlist = String(decoding: data, as: UTF8.self)
        #expect(playlist.contains("#EXT-X-STREAM-INF:"))
        #expect(playlist.contains("0.m3u8"))
    }

    /// A stream that arrives in real time and sends no backlog (an IPTV relay's `/udp/` channel) has one segment when the
    /// first is ready. The session opens once it has the segments a live start wants, so AVPlayer's first media playlist
    /// request is answered at once: held until they came, AVPlayer on iOS asked again and never loaded the picture (#6984).
    @Test func aRealTimeStreamOpensWithTheSegmentsALiveStartWants() async throws {
        let resource = try #require(Bundle.module.url(forResource: "live-h264-aac", withExtension: "flv", subdirectory: "Fixtures"))
        var cutter = FLVCutter()
        let run = try #require(cutter.feed(Data(contentsOf: resource)).first)
        let server = try await LiveServer.start([:])
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/drip?udp"))
        let session = FLVLiveSession(url: url, headers: [:], device: RemuxSession.device(), cutter: OneCutPerRead(run: run))
        defer { session.close() }

        try await session.start()
        let asked = ContinuousClock.now
        let playlist = try #require(await session.playlist(0))
        #expect(ContinuousClock.now - asked < .milliseconds(500))
        #expect(playlist.split(separator: "\n").filter { $0.hasSuffix(".m4s") }.count >= 3)
    }

    /// Keyframes four seconds apart: two segments are enough to open with, a third would cost four more seconds (#9484).
    @Test func longSegmentsOpenWithTwo() async throws {
        let resource = try #require(Bundle.module.url(forResource: "live-h264-aac", withExtension: "flv", subdirectory: "Fixtures"))
        var cutter = FLVCutter()
        var run = try #require(cutter.feed(Data(contentsOf: resource)).first)
        run.duration = 4
        let server = try await LiveServer.start([:])
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/drip?udp"))
        let session = FLVLiveSession(url: url, headers: [:], device: RemuxSession.device(), cutter: OneCutPerRead(run: run))
        defer { session.close() }

        try await session.start()
        let playlist = try #require(await session.playlist(0))
        #expect(playlist.split(separator: "\n").filter { $0.hasSuffix(".m4s") }.count == 2)
    }

    /// A TS stream whose program lists an audio track that never comes plays its picture without sound, as before
    /// audio was checked, instead of refusing every cut.
    @Test func aListedAudioTrackThatNeverComesPlaysWithoutSound() async throws {
        let resource = try #require(Bundle.module.url(forResource: "remux-h264-mp2", withExtension: "ts", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: resource)
        var silent = Data()
        for offset in stride(from: 0, to: data.count, by: 188) {
            let packet = data[(data.startIndex + offset)..<(data.startIndex + offset + 188)]
            let pid = Int(packet[packet.startIndex + 1] & 0x1F) << 8 | Int(packet[packet.startIndex + 2])
            if pid != 0x101 { silent.append(packet) }
        }
        let run = FLVSegmenter.Run(file: silent, start: 0, duration: 2, discontinuity: false)
        let server = try await LiveServer.start(["/stream": Data([0])])
        defer { server.stop() }
        let url = try #require(URL(string: "http://127.0.0.1:\(server.port)/stream"))
        let session = FLVLiveSession(url: url, headers: [:], device: RemuxSession.device(), cutter: FixedCuts(runs: [run, run, run, run]))
        defer { session.close() }

        try await session.start()
        let playlist = try #require(await session.playlist(0))
        // The first two cuts wait for sound (FLVLiveSession.unreadableAudioBeforeSilence); then the picture plays.
        #expect(playlist.split(separator: "\n").filter { $0.hasSuffix(".m4s") } == ["0-0.m4s", "0-1.m4s"])
        #expect(!playlist.contains("#EXT-X-DISCONTINUITY\n"))
        #expect(await session.playlist(1) == nil)
        #expect(!session.master.contains("AUDIO="))
    }
}

/// One run for each piece of the stream that arrives.
private struct OneCutPerRead: LiveCutter {
    let run: FLVSegmenter.Run
    var name: String { "ts" }
    mutating func feed(_ data: Data) throws -> [FLVSegmenter.Run] { [run] }
    mutating func resume() -> FLVSegmenter.Run? { nil }
}

private struct FixedCuts: LiveCutter {
    var runs: [FLVSegmenter.Run]
    var name: String { "ts" }
    mutating func feed(_ data: Data) throws -> [FLVSegmenter.Run] {
        defer { runs.removeAll() }
        return runs
    }
    mutating func resume() -> FLVSegmenter.Run? { nil }
}

/// A live stream's server: each address gives its bytes and then ends the connection, as one that expired does.
private final class LiveServer: @unchecked Sendable {
    let port: UInt16
    private let listener: NWListener
    private let requests: OSAllocatedUnfairLock<[String: [String: String]]>

    private init(listener: NWListener, port: UInt16, requests: OSAllocatedUnfairLock<[String: [String: String]]>) {
        self.listener = listener; self.port = port; self.requests = requests
    }

    static func start(_ bodies: [String: Data]) async throws -> LiveServer {
        let listener = try NWListener(using: .tcp)
        let queue = DispatchQueue(label: "live.server")
        let requests = OSAllocatedUnfairLock<[String: [String: String]]>(initialState: [:])
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let head = String(decoding: data ?? Data(), as: UTF8.self).components(separatedBy: "\r\n")
                let path = head.first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                var headers: [String: String] = [:]
                for line in head.dropFirst() {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
                let asked = headers
                requests.withLock { $0[path] = asked }
                if path.hasPrefix("/stall?") {
                    let response = Data("HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nConnection: close\r\n\r\n".utf8)
                    return connection.send(content: response, isComplete: false, completion: .contentProcessed { _ in
                        queue.asyncAfter(deadline: .now() + 5) { connection.cancel() }
                    })
                }
                if path.hasPrefix("/drip?") {
                    // A byte every 0.4 s for 8 s, as a stream that arrives in real time.
                    let response = Data("HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nConnection: close\r\n\r\n".utf8)
                    connection.send(content: response, isComplete: false, completion: .idempotent)
                    for tick in 1...20 {
                        queue.asyncAfter(deadline: .now() + 0.4 * Double(tick)) {
                            connection.send(content: Data([0x47]), isComplete: false, completion: .idempotent)
                            if tick == 20 { connection.cancel() }
                        }
                    }
                    return
                }
                guard let body = bodies[path] else {
                    return connection.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), isComplete: true,
                                           completion: .contentProcessed { _ in connection.cancel() })
                }
                // No length: the stream lasts until the server ends it.
                let header = "HTTP/1.1 200 OK\r\nContent-Type: video/x-flv\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(header.utf8) + body, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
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
        return LiveServer(listener: listener, port: port, requests: requests)
    }

    /// The headers the last request for `path` came with.
    func headers(_ path: String) -> [String: String] { requests.withLock { $0[path] ?? [:] } }

    func stop() { listener.cancel() }
}
