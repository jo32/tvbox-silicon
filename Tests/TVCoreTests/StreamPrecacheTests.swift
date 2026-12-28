import AVFoundation
import Foundation
import Network
import Testing
@testable import TVCore

/// Senplayer-style precaching: the beginning of the next episode's link is fetched while the current one
/// plays, and the relay answers from the copies at once, passing the rest through from the source.
@Suite struct StreamPrecacheTests {
    @Test func cancellingAWarmKeepsTheExistingCopy() async throws {
        let source = try await PrecacheOrigin.start(routes: ["/first.mp3": .bytes(1 << 20), "/second.mp3": .bytes(1 << 20)])
        defer { source.stop() }
        let precache = StreamPrecache()
        let first = source.url.appending(path: "first.mp3"), second = source.url.appending(path: "second.mp3")
        await precache.warm(first, headers: [:], megabytes: 1)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await precache.warm(second, headers: [:], megabytes: 1)
        }
        await cancelled.value
        #expect(await precache.served(first) != nil)
        #expect(await precache.served(second) == nil)
    }

    @Test func prefixProgressUsesTheCopyLengthAndHidesUnknownOrFailedCopies() {
        typealias Progress = StreamPrecache.Progress
        let first = Progress.snapshot(written: 20, planned: 100, finished: false, failed: false)
        #expect(first == Progress(downloadedBytes: 20, totalBytes: 100))
        let second = Progress.snapshot(written: 55, planned: 50, finished: true, failed: false)
        #expect(second == Progress(downloadedBytes: 50, totalBytes: 50))
        #expect(Progress.combining([first, second]) == Progress(downloadedBytes: 70, totalBytes: 150))
        #expect(Progress.combining([second]) == nil)
        #expect(Progress.combining([first, nil]) == nil)
        #expect(Progress.snapshot(written: 20, planned: -1, finished: false, failed: false) == nil)
        #expect(Progress.snapshot(written: 20, planned: 100, finished: true, failed: false) == nil)
        #expect(Progress.snapshot(written: 20, planned: 100, finished: false, failed: true) == nil)
    }

    @Test func onlyTheCurrentUnservedWarmCanExposeProgress() {
        let owner = UUID(), other = UUID()
        #expect(StreamPrecache.ownsProgress(owner, recorded: owner, age: 1, handedOut: false))
        #expect(!StreamPrecache.ownsProgress(other, recorded: owner, age: 1, handedOut: false))
        #expect(!StreamPrecache.ownsProgress(owner, recorded: nil, age: 1, handedOut: false))
        #expect(!StreamPrecache.ownsProgress(owner, recorded: owner, age: StreamPrecache.lifetime, handedOut: false))
        #expect(!StreamPrecache.ownsProgress(owner, recorded: owner, age: 1, handedOut: true))
    }

    @Test func progressDoesNotExposeAnUnrelatedOrHandedOutCopy() async throws {
        let source = try await PrecacheOrigin.start(routes: ["/episode.mp4": .bytes(2 << 20)])
        defer { source.stop() }
        let precache = StreamPrecache()
        let url = source.url.appending(path: "episode.mp4")
        let owner = UUID(), other = UUID()
        #expect(await precache.progress(for: owner) == nil)
        await precache.warm(url, headers: [:], megabytes: 1, progressOwner: owner)
        #expect(await precache.progress(for: other) == nil)
        // Reusing the same cached URL must not transfer ownership to a different profile.
        await precache.warm(url, headers: [:], megabytes: 1, progressOwner: other)
        #expect(await precache.progress(for: other) == nil)
        #expect(await precache.served(url) != nil)
        #expect(await precache.progress(for: owner) == nil)
    }

    @Test func aPlaylistLinkIsRecognized() {
        #expect(StreamPrecache.isPlaylist(URL(string: "https://drive.example/video/index.m3u8")!))
        #expect(StreamPrecache.isPlaylist(URL(string: "https://drive.example/video/playlist.m3u")!))
        #expect(StreamPrecache.isPlaylist(URL(string: "https://drive.example/video/stream.mpd")!))
        #expect(!StreamPrecache.isPlaylist(URL(string: "https://drive.example/video/E01.mp4")!))
        #expect(!StreamPrecache.isPlaylist(URL(string: "https://drive.example/play?file=E01.mkv")!))
    }

    /// A 4K episode over the 4 GB copy limit still precaches: admission counts the prefix it will copy,
    /// not the whole file, while a whole-file copy of the same episode stays over the limit.
    @Test func aFileOverTheCopyLimitStillPrecachesItsPrefix() {
        let episode: Int64 = 6 << 30, prefix: Int64 = 600 << 20
        #expect(RelaySpool.planned(length: episode, prefix: prefix) == prefix)
        #expect(RelaySpool.planned(length: episode, prefix: prefix) <= RelaySpool.limit)
        #expect(RelaySpool.planned(length: episode, prefix: nil) == episode)
        #expect(RelaySpool.planned(length: episode, prefix: nil) > RelaySpool.limit)
        // A prefix past the limit, and one past a small file's end, count only what would be copied.
        #expect(RelaySpool.planned(length: episode, prefix: RelaySpool.limit + 1) > RelaySpool.limit)
        #expect(RelaySpool.planned(length: 1 << 20, prefix: prefix) == 1 << 20)
        // A length the server never named is unchanged, still bounded by the unknown-length cap.
        #expect(RelaySpool.planned(length: -1, prefix: prefix) == -1)
    }

    @Test func thePrefixAnswersAtOnceAndTheRestPassesThrough() async throws {
        let source = try await PrecacheOrigin.start(routes: ["/E01.mp4": .bytes(8 << 20)])
        defer { source.stop() }
        let precache = StreamPrecache()
        let url = source.url.appending(path: "E01.mp4")
        await precache.warm(url, headers: [:], megabytes: 4)
        let local = try #require(await precache.served(url), "no local address served for a precached link")

        // A span that crosses the prefix: the copy answers its first part, the source the rest.
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: local)
        request.setValue("bytes=0-5000000", forHTTPHeaderField: "Range")
        let (data, response) = try await session.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 206)
        #expect(data.count == 5000001)
        #expect(data == source.body("/E01.mp4")[0...5000000])

        // A span inside the prefix is answered from the copy alone.
        var inner = URLRequest(url: local)
        inner.setValue("bytes=100-299", forHTTPHeaderField: "Range")
        let (small, smallResponse) = try await session.data(for: inner)
        #expect((smallResponse as? HTTPURLResponse)?.statusCode == 206)
        #expect(small == source.body("/E01.mp4")[100...299])
    }

    /// What passes through behind the copy is read at the player's pace, however fast its server sends and however often
    /// the response was paused and went on: the rest of the episode came into memory instead (#8569).
    @Test(.timeLimit(.minutes(1))) func thePassThroughStaysAFewMegabytesAhead() async throws {
        let server = try await RemuxTests.FastFileServer.start(size: 2 << 30)
        defer { server.stop() }
        var request = URLRequest(url: server.url)
        request.setValue("bytes=1000-", forHTTPHeaderField: "Range")
        let upstream = try await RelayUpstream.open(request, configuration: .ephemeral, trusts: { _ in false })
        defer { upstream.close() }
        var read = 0, most = 0
        for _ in 0..<24 {
            try await Task.sleep(for: .milliseconds(60))
            most = max(most, upstream.buffered)
            let target = read + 2 * RelayUpstream.high
            while read < target {
                let data = try #require(try await upstream.next())
                #expect(data.allSatisfy { $0 == 0x5A })
                read += data.count
            }
        }
        #expect(most < 64 << 20, "\(most >> 20) MB ahead of \(read >> 20) MB read")
    }

    /// A plugin's proxy that sends 1 MB of any range: AVPlayer refuses the short answer (-12939), and the rescue handed
    /// it the same short answer again.
    @Test func aRescuedFileOfAServerThatCapsRangesIsSentInFull() async throws {
        let file = Data("\0\0\0\u{18}ftypmp42\0\0\0\0mp42isom".utf8) + Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })
        let origin = try await PrecacheOrigin.start(routes: ["/file.mp4": .data(file, "video/mp4")], rangeCap: 300_000)
        defer { origin.stop() }
        let rescued = try await PlaybackRescue.open(origin.url.appending(path: "file.mp4"), headers: [:], trouble: .ignoredRange)
        defer { PlaybackRescue.stop(rescued.url) }
        #expect(rescued.rung == "rescue-file")
        for (range, bytes) in [("bytes=0-", 0..<file.count), ("bytes=0-1", 0..<2), ("bytes=250000-899999", 250_000..<900_000)] {
            var request = URLRequest(url: rescued.url)
            request.setValue(range, forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession.shared.data(for: request)
            let answer = try #require(response as? HTTPURLResponse)
            #expect(answer.statusCode == 206)
            #expect(answer.value(forHTTPHeaderField: "Content-Range") == "bytes \(bytes.lowerBound)-\(bytes.upperBound - 1)/\(file.count)")
            #expect(data == file.subdata(in: bytes))
        }
    }

    @Test func aPlaylistsFirstSegmentsAreCopiedWhole() async throws {
        let first = Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 &+ 11) })
        let second = Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 &+ 97) })
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2500000\nvariant.m3u8\n"
        let media = "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\nseg0.ts\n#EXTINF:4.0,\nseg1.ts\n#EXT-X-ENDLIST\n"
        let source = try await PrecacheOrigin.start(routes: [
            "/index.m3u8": .text(master, "application/vnd.apple.mpegurl"),
            "/variant.m3u8": .text(media, "application/vnd.apple.mpegurl"),
            "/seg0.ts": .data(first, "video/mp2t"),
            "/seg1.ts": .data(second, "video/mp2t"),
        ])
        defer { source.stop() }
        let precache = StreamPrecache()
        let url = source.url.appending(path: "index.m3u8")
        await precache.warm(url, headers: [:])
        let local = try #require(await precache.served(url), "no local address served for a precached playlist")

        await precache.warm(url, headers: [:], megabytes: StreamPrecache.defaultMegabytes + 1)
        #expect(await precache.served(url) == local)
        // The relay serves the playlist with its addresses rewritten back through itself.
        let (data, response) = try await URLSession.shared.data(from: local)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("#EXT-X-STREAM-INF"))
        // Each address is a route name relative to the playlist's own relay address, never the origin's.
        #expect(!text.contains("variant.m3u8") && !text.contains(source.url.absoluteString))

        // The best variant's playlist, also served through the relay.
        let variant = try #require(text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty && !$0.hasPrefix("#") }))
        let variantAddress = local.deletingLastPathComponent().appending(path: variant)
        let (mediaData, mediaResponse) = try await URLSession.shared.data(from: variantAddress)
        #expect((mediaResponse as? HTTPURLResponse)?.statusCode == 200)

        // The first segment is answered from the copy the precache made of it.
        let mediaText = String(decoding: mediaData, as: UTF8.self)
        let segment = try #require(mediaText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty && !$0.hasPrefix("#") }))
        let address = local.deletingLastPathComponent().appending(path: segment)
        let (segmentData, segmentResponse) = try await URLSession.shared.data(from: address)
        #expect((segmentResponse as? HTTPURLResponse)?.statusCode == 200)
        #expect(segmentData == first)
    }

    @Test func warmingAnotherLinkTakesOverTheOneCopy() async throws {
        let source = try await PrecacheOrigin.start(routes: ["/E01.mp4": .bytes(1 << 20), "/E02.mp4": .bytes(1 << 20)])
        defer { source.stop() }
        let precache = StreamPrecache()
        let first = source.url.appending(path: "E01.mp4")
        let second = source.url.appending(path: "E02.mp4")
        await precache.warm(first, headers: [:])
        await #expect(await precache.served(first) != nil)
        await precache.warm(second, headers: [:])
        await #expect(await precache.served(second) != nil)
        await #expect(await precache.served(first) == nil)
    }

    /// The next episode is resolved again every few minutes while this one plays on; a source that gives the same
    /// address again finds the copy it already has, so the prefix is neither fetched twice nor missing at the advance.
    @Test func warmingTheSameLinkAgainKeepsItsCopy() async throws {
        let source = try await PrecacheOrigin.start(routes: ["/E01.mp4": .bytes(1 << 20)])
        defer { source.stop() }
        let precache = StreamPrecache()
        let link = source.url.appending(path: "E01.mp4")
        await precache.warm(link, headers: [:], megabytes: 1)
        let before = source.requests
        await precache.warm(link, headers: [:], megabytes: 1)
        #expect(source.requests == before)
        let local = try #require(await precache.served(link))
        #expect(try await Self.status(of: local) == 206)
    }

    /// After an auto-advance the episode plays from its warmed copy for its whole length: warming the next link, a
    /// failed warm, or the next copy queued behind it must not close it under the player (#3942).
    @Test func aCopyThePlayerTookOutlivesTheNextWarms() async throws {
        var routes: [String: PrecacheOrigin.Route] = [:]
        for number in 1...4 { routes["/E0\(number).mp4"] = .bytes(1 << 20) }
        let source = try await PrecacheOrigin.start(routes: routes)
        defer { source.stop() }
        let precache = StreamPrecache()
        let episode = (1...4).map { source.url.appending(path: "E0\($0).mp4") }

        await precache.warm(episode[0], headers: [:], megabytes: 1)
        let playing = try #require(await precache.served(episode[0]))
        // The next link is warmed while it plays; then a warm that fails at the source.
        await precache.warm(episode[1], headers: [:], megabytes: 1)
        #expect(try await Self.status(of: playing) == 206)
        await precache.warm(source.url.appending(path: "gone.mp4"), headers: [:], megabytes: 1)
        #expect(try await Self.status(of: playing) == 206)

        // The gapless queue takes the next copy while this one still plays its last seconds.
        await precache.warm(episode[2], headers: [:], megabytes: 1)
        let queued = try #require(await precache.served(episode[2]))
        #expect(try await Self.status(of: playing) == 206)
        // Two copies later, the first one's episode has long ended: it closes.
        await precache.warm(episode[3], headers: [:], megabytes: 1)
        let after = try #require(await precache.served(episode[3]))
        #expect(try await Self.status(of: playing) == 404)
        #expect(try await Self.status(of: queued) == 206)
        #expect(try await Self.status(of: after) == 206)
    }

    /// The music player's next song: a song's link often names no format, and the relay would call
    /// it a video. Warmed under the format read from the file, its copy is served as that and AVFoundation plays it.
    @Test(arguments: [("Tone Band/First Album/02 Second Tone.flac", "flac", "audio/flac"),
                      ("Tone Band/First Album/01 Opening Tone.mp3", "mp3", "audio/mpeg")])
    func aSongWarmedUnderItsFormatPlaysFromTheCopy(file: String, fileExtension: String, type: String) async throws {
        let fixtures = try #require(Bundle.module.url(forResource: "localmusic", withExtension: nil, subdirectory: "Fixtures"))
        let song = try Data(contentsOf: fixtures.appending(path: file))
        let source = try await PrecacheOrigin.start(routes: ["/song": .data(song, "application/octet-stream")])
        defer { source.stop() }
        let precache = StreamPrecache()
        let link = source.url.appending(path: "song")
        await precache.warm(link, headers: [:], megabytes: 1, fileExtension: fileExtension)
        let local = try #require(await precache.served(link))
        #expect(local.pathExtension == fileExtension)

        var request = URLRequest(url: local)
        request.setValue("bytes=0-99", forHTTPHeaderField: "Range")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(for: request)
        #expect((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") == type)

        let asset = AVURLAsset(url: local)
        #expect(try await asset.load(.isPlayable))
        #expect(try await asset.load(.duration).seconds > 0)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
    }

    /// Only a song whose container is known is fetched ahead; the format read from the file wins over the address's.
    @Test func aSongsCopyIsNamedAfterItsFormat() {
        func named(_ address: String, _ codec: MusicCodec) -> String? {
            MusicPlaybackSelection.precacheExtension(url: URL(string: address)!, codec: codec)
        }
        #expect(named("https://music.example/song/url?id=1", .flac) == "flac")
        #expect(named("https://music.example/a.mp3?sign=x", .flac) == "flac")
        #expect(named("https://music.example/a", .mp3) == "mp3")
        #expect(named("https://music.example/a.m4a", .aac) == "m4a")
        #expect(named("https://music.example/a", .aac) == nil)
        #expect(named("https://music.example/a.m4a", .alac) == "m4a")
        #expect(named("https://music.example/a.ogg", .vorbis) == nil)
        #expect(named("https://music.example/a.m3u8", .aac) == nil)
        #expect(named("file:///music/a.flac", .flac) == nil)
    }

    /// A drive's link names no file, and an image host's names a picture: the copy of the MP4 behind it is served under
    /// the name its first bytes give, so AVPlayer opens it as MP4 at once (it refused `0.ts`, #6434). A link whose
    /// name already says what it is keeps it, and bytes that say nothing keep the relay's guess.
    @Test func aCopyIsNamedAfterWhatTheFileIs() async throws {
        var movie = Data([0, 0, 0, 0x18]) + Data("ftypisom".utf8) + Data(count: 12)
        movie.append(Data((0..<(2 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 7) }))
        let other = Data((0..<(2 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
        // A plugin's loopback link to an MKV names no file: the copy is named for the repackager (#8197).
        let matroska = Data([0x1A, 0x45, 0xDF, 0xA3]) + other
        let source = try await PrecacheOrigin.start(routes: [
            "/file/4f2a9c": .data(movie, "video/mp4"),
            "/cover.image": .data(movie, "video/mp4"),
            "/E01.mkv": .data(other, "video/mp4"),
            "/blob": .data(other, "video/mp4"),
            "/spider/proxy/9c1e": .data(matroska, "application/octet-stream"),
        ])
        defer { source.stop() }
        for (path, expected) in [("file/4f2a9c", "mp4"), ("cover.image", "mp4"), ("E01.mkv", "mkv"), ("blob", "ts"), ("spider/proxy/9c1e", "mkv")] {
            let precache = StreamPrecache()
            let link = source.url.appending(path: path)
            await precache.warm(link, headers: [:], megabytes: 4)
            let local = try #require(await precache.served(link), "no copy of \(path)")
            #expect(local.pathExtension == expected, "\(path) served as \(local.lastPathComponent)")
        }
        #expect(StreamPrecache.sniffedExtension(.quickTime) == "mov")
        #expect(StreamPrecache.sniffedExtension(.audio("audio/flac")) == "flac")
        #expect(StreamPrecache.sniffedExtension(.repackage) == "mkv")
        #expect(StreamPrecache.sniffedExtension(.unknown) == nil)
    }

    /// A server that ignores byte ranges sends the whole file for every span: a long file is not copied from it.
    @Test func aLongFileOfAServerWithoutRangesIsNotCopied() async throws {
        let source = try await PrecacheOrigin.start(routes: ["/long": .data(Data(count: 2 << 20), "application/octet-stream")])
        defer { source.stop() }
        let precache = StreamPrecache()
        let link = source.url.appending(path: "long")
        await precache.warm(link, headers: [:], megabytes: 1)
        #expect(await precache.served(link) == nil)
    }

    /// #4166: without Skip Intro / Outro or an outro time, the next episode's beginning is fetched at the chosen
    /// share of the episode, as before.
    @Test func theNextEpisodeStartsAtTheChosenProgressWithoutAnOutro() {
        let off = EpisodeSkipSettings(enabled: false, outroLength: 120)
        #expect(StreamPrecache.nextEpisodeStart(in: 2700, skip: off, progressPercent: 70) == 1890)
        #expect(!StreamPrecache.shouldWarmNext(position: 1889, duration: 2700, skip: off, progressPercent: 70))
        #expect(StreamPrecache.shouldWarmNext(position: 1890, duration: 2700, skip: off, progressPercent: 70))
        let noOutro = EpisodeSkipSettings(enabled: true, introEnd: 90)
        #expect(!StreamPrecache.shouldWarmNext(position: 1889, duration: 2700, skip: noOutro, progressPercent: 70))
        #expect(StreamPrecache.shouldWarmNext(position: 1890, duration: 2700, skip: noOutro, progressPercent: 70))
        // Settings that skip nothing (the intro ends after the outro starts) keep the percentage too.
        let invalid = EpisodeSkipSettings(enabled: true, introEnd: 2600, outroLength: 120)
        #expect(StreamPrecache.nextEpisodeStart(in: 2700, skip: invalid, progressPercent: 90) == 2430)
    }

    /// #4166: a skipped outro moves the start earlier only when the percentage would come too close to it, and
    /// never later: at 70% a 45-minute episode with a two-minute outro still starts at 31:30.
    @Test func aSkippedOutroOnlyMovesTheStartEarlier() {
        let skip = EpisodeSkipSettings(enabled: true, outroLength: 120)
        #expect(StreamPrecache.nextEpisodeStart(in: 2700, skip: skip, progressPercent: 70) == 1890)
        // 90% of a 24-minute episode (1296 s) comes after its 2:30 outro starts (1290 s), where the player leaves:
        // fetching starts a minute before the outro instead.
        let long = EpisodeSkipSettings(enabled: true, outroLength: 150)
        #expect(StreamPrecache.nextEpisodeStart(in: 1440, skip: long, progressPercent: 90) == 1290 - StreamPrecache.outroLead)
        #expect(!StreamPrecache.shouldWarmNext(position: 1229, duration: 1440, skip: long, progressPercent: 90))
        #expect(StreamPrecache.shouldWarmNext(position: 1230, duration: 1440, skip: long, progressPercent: 90))
        // A scene after the credits doesn't change where the outro, and so the skip, starts.
        let tail = EpisodeSkipSettings(enabled: true, outroLength: 150, outroTail: 30)
        #expect(StreamPrecache.nextEpisodeStart(in: 1440, skip: tail, progressPercent: 90) == 1230)
        // An outro that starts within a minute of the beginning starts at once.
        let short = EpisodeSkipSettings(enabled: true, outroLength: 50)
        #expect(StreamPrecache.nextEpisodeStart(in: 100, skip: short, progressPercent: 70) == 0)
        #expect(StreamPrecache.shouldWarmNext(position: 0, duration: 100, skip: short, progressPercent: 70))
    }

    /// #4166, jo32's review: the outro is skipped the moment playback reaches its start, so the next episode must
    /// already be fetching by then, and at least one check of the player earlier, whatever the choices.
    @Test func fetchingStartsBeforeTheOutroIsSkipped() {
        let lead = StreamPrecache.checkInterval
        #expect(StreamPrecache.outroLead > lead)
        for duration in [300.0, 720, 1440, 2700, 5400] {
            for outroLength in [30.0, 90, 150, 240] {
                let skip = EpisodeSkipSettings(enabled: true, introEnd: 20, outroLength: outroLength)
                guard let outro = skip.outro(in: duration), skip.validationError(duration: duration) == nil else { continue }
                for progress in StreamPrecache.progresses {
                    // Exactly where the player skips, and one check before it: both already fetch.
                    #expect(StreamPrecache.shouldWarmNext(position: outro.lowerBound, duration: duration, skip: skip, progressPercent: progress))
                    #expect(StreamPrecache.shouldWarmNext(position: max(0, outro.lowerBound - lead), duration: duration, skip: skip, progressPercent: progress))
                }
            }
        }
    }

    /// #4166, jo32's review: the 5-second check sees the position only every `checkInterval`, from wherever playback
    /// started, so the threshold is crossed between two checks. Whatever the offset, a check finds it before the outro
    /// starts, where a start at the outro itself could fall after the skip.
    @Test func aCheckFallsBetweenTheThresholdAndTheSkippedOutro() {
        let interval = StreamPrecache.checkInterval
        let cases: [(duration: Double, outro: Double, progress: Int)] = [(1440, 150, 90), (1440, 120, 90), (2700, 120, 70),
                                                                        (600, 300, 50), (100, 50, 70)]
        for item in cases {
            let skip = EpisodeSkipSettings(enabled: true, outroLength: item.outro)
            let skipAt = item.duration - item.outro
            for offset in stride(from: 0.0, to: interval, by: 0.25) {
                var position = offset
                while !StreamPrecache.shouldWarmNext(position: position, duration: item.duration, skip: skip, progressPercent: item.progress) {
                    position += interval
                    if position > item.duration { break }
                }
                #expect(position < skipAt, "\(item) offset \(offset): first fetch at \(position) s, outro skipped at \(skipAt) s")
            }
        }
    }

    /// #4166: a video with no length or a NaN length has nowhere to start and never triggers a warm.
    @Test func anUnknownDurationNeverWarmsTheNextEpisode() {
        let skip = EpisodeSkipSettings(enabled: true, outroLength: 120)
        #expect(StreamPrecache.nextEpisodeStart(in: 0, skip: skip, progressPercent: 70) == nil)
        #expect(StreamPrecache.nextEpisodeStart(in: -60, skip: skip, progressPercent: 70) == nil)
        #expect(StreamPrecache.nextEpisodeStart(in: .nan, skip: skip, progressPercent: 70) == nil)
        #expect(StreamPrecache.nextEpisodeStart(in: .infinity, skip: skip, progressPercent: 70) == nil)
        #expect(!StreamPrecache.shouldWarmNext(position: 0, duration: 0, skip: skip, progressPercent: 70))
        #expect(!StreamPrecache.shouldWarmNext(position: 600, duration: .nan, skip: skip, progressPercent: 70))
        #expect(!StreamPrecache.shouldWarmNext(position: .nan, duration: 2700, skip: skip, progressPercent: 70))
        // An outro longer than the video is not an outro this video has: the percentage still applies.
        let tooLong = EpisodeSkipSettings(enabled: true, outroLength: 120)
        #expect(StreamPrecache.nextEpisodeStart(in: 60, skip: tooLong, progressPercent: 50) == 30)
        #expect(StreamPrecache.shouldWarmNext(position: 30, duration: 60, skip: tooLong, progressPercent: 50))
    }

    /// A short episode's next one is fetched from the start, its first seconds only; the fuller prefix at
    /// the chosen progress then replaces that small copy instead of settling for it.
    @Test func theFirstSecondsAreSizedAndLaterToppedUp() async throws {
        #expect(StreamPrecache.megabytes(seconds: 5, bytesPerSecond: nil) == 10)
        #expect(StreamPrecache.megabytes(seconds: 5, bytesPerSecond: Double(4 << 20)) == 20)
        let source = try await PrecacheOrigin.start(routes: ["/E01.mp4": .bytes(8 << 20)])
        defer { source.stop() }
        let precache = StreamPrecache()
        let link = source.url.appending(path: "E01.mp4")
        await precache.warm(link, headers: [:], megabytes: 1)
        let before = source.requests
        await precache.warm(link, headers: [:], megabytes: 4)
        #expect(source.requests > before)
        #expect(await precache.served(link) != nil)
    }


    @Test func aCeilingOfTheViewersOwnCapsOnePrefix() {
        // No ceiling: as before, minutes at the playing episode's rate, bounded by the platform.
        #expect(StreamPrecache.megabytes(minutes: 5, bytesPerSecond: nil) == 250)
        #expect(StreamPrecache.megabytes(minutes: 5, bytesPerSecond: Double(4 << 20)) > 300
                || StreamPrecache.megabytes(minutes: 5, bytesPerSecond: Double(4 << 20)) == 300)
        // A ceiling under what the minutes ask for is the size fetched, however fast the episode reads.
        #expect(StreamPrecache.megabytes(minutes: 5, bytesPerSecond: nil, capMegabytes: 100) == 100)
        #expect(StreamPrecache.megabytes(minutes: 5, bytesPerSecond: Double(4 << 20), capMegabytes: 50) == 50)
        // A ceiling over the minutes changes nothing, and the probing floor still stands.
        #expect(StreamPrecache.megabytes(minutes: 1, bytesPerSecond: nil, capMegabytes: 300) == 50)
        #expect(StreamPrecache.megabytes(minutes: 1, bytesPerSecond: 1, capMegabytes: 100) == 20)
        // The early few seconds obey it too.
        #expect(StreamPrecache.megabytes(seconds: 5, bytesPerSecond: Double(40 << 20), capMegabytes: 100) == 100)
        // Only the offered choices are read back; anything else is no ceiling, as before.
        let defaults = UserDefaults(suiteName: "precache-cap-test")!
        defaults.removePersistentDomain(forName: "precache-cap-test")
        #expect(StreamPrecache.capMegabytes(defaults) == 0)
        defaults.set(200, forKey: StreamPrecache.capKey)
        #expect(StreamPrecache.capMegabytes(defaults) == 200)
        defaults.set(123, forKey: StreamPrecache.capKey)
        #expect(StreamPrecache.capMegabytes(defaults) == 0)
    }

    private static func status(of local: URL) async throws -> Int? {
        var request = URLRequest(url: local)
        request.setValue("bytes=0-99", forHTTPHeaderField: "Range")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode
    }
}

/// A source that answers byte ranges, the way a cloud drive's direct link does, with named files for the
/// playlists and segments of an HLS stream.
private final class PrecacheOrigin: @unchecked Sendable {
    enum Route {
        case bytes(Int)
        case text(String, String)
        case data(Data, String)
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "precache.fixture")
    private let lock = NSLock()
    private let routes: [String: (body: Data, type: String)]
    private var connections: [NWConnection] = []

    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/")! }

    private init(_ listener: NWListener, routes: [String: (body: Data, type: String)]) {
        self.listener = listener
        self.routes = routes
    }

    func body(_ path: String) -> Data { routes[path]?.body ?? Data() }
    /// Connections the source has taken: one per request, each closed after its answer.
    var requests: Int { lock.withLock { connections.count } }

    /// At most this many bytes per range, however many are asked for.
    private var rangeCap: Int64?

    static func start(routes: [String: Route], rangeCap: Int64? = nil) async throws -> PrecacheOrigin {
        let listener = try NWListener(using: .tcp, on: .any)
        let built = routes.mapValues { route -> (body: Data, type: String) in
            switch route {
            case .bytes(let size): return (Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }), "video/mp4")
            case .text(let text, let type): return (Data(text.utf8), type)
            case .data(let data, let type): return (data, type)
            }
        }
        let server = PrecacheOrigin(listener, routes: built)
        server.rangeCap = rangeCap
        listener.newConnectionHandler = { connection in
            server.lock.withLock { server.connections.append(connection) }
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { request, _, _, _ in
                server.serve(request ?? Data(), to: connection)
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class Flag: @unchecked Sendable { var done = false }
            let flag = Flag()
            listener.stateUpdateHandler = { state in
                guard !flag.done else { return }
                if case .ready = state { flag.done = true; continuation.resume() }
                if case .failed(let error) = state { flag.done = true; continuation.resume(throwing: error) }
            }
            listener.start(queue: server.queue)
        }
        return server
    }

    private func serve(_ request: Data, to connection: NWConnection) {
        let lines = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return connection.cancel() }
        let path = String(parts[1].components(separatedBy: "?")[0])
        guard let route = routes[path] else {
            connection.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        let range = lines.first { $0.lowercased().hasPrefix("range:") }?
            .dropFirst(6).trimmingCharacters(in: .whitespaces)
        var head = "HTTP/1.1 200 OK\r\nContent-Type: \(route.type)\r\nAccept-Ranges: bytes\r\nContent-Length: \(route.body.count)\r\nConnection: close\r\n\r\n"
        var body = route.body[...]
        if route.type.hasPrefix("video/"), let range, range.hasPrefix("bytes=") {
            let spec = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            if spec.count == 2, let low = Int64(spec[0].trimmingCharacters(in: .whitespaces)), low >= 0 {
                let end = min(Int64(spec[1].trimmingCharacters(in: .whitespaces)) ?? Int64(route.body.count) - 1, Int64(route.body.count) - 1,
                              rangeCap.map { low + $0 - 1 } ?? .max)
                if low <= end {
                    head = "HTTP/1.1 206 Partial Content\r\nContent-Type: \(route.type)\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(low)-\(end)/\(route.body.count)\r\nContent-Length: \(end - low + 1)\r\nConnection: close\r\n\r\n"
                    body = route.body[Int(low)...Int(end)]
                }
            }
        }
        var data = Data(head.utf8)
        data.append(body)
        connection.send(content: data, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }

    func stop() {
        listener.cancel()
        lock.withLock { connections.forEach { $0.cancel() }; connections = [] }
    }
}
