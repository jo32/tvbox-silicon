import Foundation
import Testing
@testable import TVCore

/// Generate Subtitles (#6337, #6380): how heard speech becomes lines, what is listened to next, the track's SubRip and
/// cache, and the generator following the playhead. The model itself runs in `TVBoxProbe --speech-subs`.
@Suite struct SpeechLinesTests {
    @Test func modelTagsAndEventMarksAreRemoved() {
        #expect(SpeechLines.clean("<|ja|><|NEUTRAL|><|Speech|><|withitn|>こんにちは。") == "こんにちは。")
        #expect(SpeechLines.clean("🎼  Hello   there 😊") == "Hello there")
        #expect(SpeechLines.clean("<|nospeech|>") == "")
    }

    @Test func japaneseLosesTheModelsSpacesAndOtherLanguagesKeepTheirs() {
        #expect(SpeechLines.clean("駅 の 前 で 友達 と 待ち合わせ を して います。") == "駅の前で友達と待ち合わせをしています。")
        #expect(SpeechLines.clean("오늘 날씨 가 정말 좋 네요.") == "오늘 날씨 가 정말 좋 네요.")
        #expect(SpeechLines.clean("我们 用 iPhone 看") == "我们用 iPhone 看")
    }

    @Test func aShortUtteranceIsOneLineForItsWholeTime() {
        let cues = SpeechLines.cues(SpeechUtterance(start: 12.5, end: 14.0, text: "Good evening."))
        #expect(cues == [SpeechCue(start: 12.5, end: 14.0, text: "Good evening.")])
    }

    @Test func longChineseSplitsAtPunctuationWithinTheLimitAndSharesTheTime() {
        let text = "今天晚上的天气很冷，你出门的时候记得多穿一件衣服。我们明天早上八点在火车站见面。"
        let cues = SpeechLines.cues(SpeechUtterance(start: 10, end: 19, text: text))
        #expect(cues.count >= 3)
        #expect(cues.allSatisfy { $0.text.count <= SpeechLines.wideLimit })
        #expect(cues.map(\.text).joined() == text)
        #expect(cues.first?.start == 10)
        #expect(abs((cues.last?.end ?? 0) - 19) < 0.002)
        for (a, b) in zip(cues, cues.dropFirst()) { #expect(abs(a.end - b.start) < 0.002) }
        // Longer lines are up longer.
        let longest = cues.max { $0.text.count < $1.text.count }!, shortest = cues.min { $0.text.count < $1.text.count }!
        #expect(longest.end - longest.start >= shortest.end - shortest.start)
    }

    @Test func englishSplitsAtSentencesAndBetweenWordsNotInsideNumbers() {
        let text = "The train was late again, so I walked the last two miles. It cost 3.5 dollars and took forever to arrive at the station tonight."
        let lines = SpeechLines.split(text)
        #expect(lines.allSatisfy { $0.count <= SpeechLines.narrowLimit })
        #expect(lines.joined(separator: " ") == text)
        #expect(lines.contains { $0.contains("3.5") })
        #expect(!lines.contains { $0.hasPrefix("5 ") })
    }

    @Test func scriptWidth() {
        #expect(SpeechLines.isWide("今日はとても良い天気ですね"))
        #expect(SpeechLines.isWide("오늘 날씨가 정말 좋네요"))
        #expect(!SpeechLines.isWide("Good evening, and welcome back"))
    }
}

@Suite struct SpeechCoverageTests {
    @Test func touchingAndOverlappingStretchesMerge() {
        var coverage = SpeechCoverage()
        coverage.insert(10...20)
        coverage.insert(30...40)
        coverage.insert(20.02...25)
        #expect(coverage.ranges == [10...25, 30...40])
        coverage.insert(24...31)
        #expect(coverage.ranges == [10...40])
        #expect(coverage.contains(33) && !coverage.contains(41))
        #expect(coverage.reach(from: 12) == 40)
        #expect(coverage.reach(from: 50) == 50)
    }

    @Test func theGapIsTheFirstStretchNotListenedToWithinTheWindow() {
        let coverage = SpeechCoverage([0...30, 60...90])
        #expect(coverage.gap(from: 5, within: 100) == 30..<60)
        #expect(coverage.gap(from: 65, within: 100) == 90..<165)
        #expect(coverage.gap(from: 65, within: 100, duration: 120) == 90..<120)
        #expect(coverage.gap(from: 65, within: 20) == nil)
        #expect(coverage.gap(from: 31, within: 10) == 31..<41)
        #expect(SpeechCoverage([0...120]).gap(from: 10, within: 150, duration: 120) == nil)
    }
}

@Suite struct SpeechTrackTests {
    @Test func srtIsNumberedTimedAndLingersWithoutRunningIntoTheNextLine() {
        var track = SpeechTrack(language: .english)
        track.add(SpeechUtterance(start: 2, end: 3.9, text: "Good evening, and welcome back.", language: "en"))
        track.add(SpeechUtterance(start: 4.2, end: 4.5, text: "Yes.", language: "en"))
        #expect(track.srt() == """
        1
        00:00:02,000 --> 00:00:04,200
        Good evening, and welcome back.

        2
        00:00:04,200 --> 00:00:05,100
        Yes.

        """)
        #expect(SpeechTrack.stamp(3725.5) == "01:02:05,500")
    }

    @Test func theDocumentShowsTheLinesAtTheirTimes() throws {
        var track = SpeechTrack(language: .automatic)
        track.add(SpeechUtterance(start: 5, end: 7, text: "この映画は本当に面白かったです。", language: "ja"))
        #expect(track.document(id: "g", name: "n") != nil)
        let document = try #require(track.document(id: "generated", name: "Generated"))
        #expect(document.language.isEmpty)
        #expect(document.format == .srt)
        #expect(document.texts(at: 6_000_000) == ["この映画は本当に面白かったです。"])
        #expect(document.texts(at: 4_000_000).isEmpty)
        #expect(SpeechTrack(language: .english).document(id: "e", name: "e") == nil)
    }

    @Test func aLineHeardTwiceIsKeptOnceAndLinesStayInOrder() {
        var track = SpeechTrack(language: .automatic)
        track.add(SpeechUtterance(start: 20, end: 22, text: "second", language: "en"))
        track.add(SpeechUtterance(start: 10, end: 12, text: "first", language: "en"))
        track.add(SpeechUtterance(start: 19.8, end: 22.1, text: "second again", language: "en"))
        #expect(track.cues.map(\.text) == ["first", "second"])
    }

    @Test func automaticIsNamedAfterTheLanguageHeardMost() {
        var track = SpeechTrack(language: .automatic)
        track.add(SpeechUtterance(start: 0, end: 2, text: "hello", language: "en"))
        track.add(SpeechUtterance(start: 3, end: 9, text: "こんにちは", language: "ja"))
        #expect(track.spoken == "ja")
        #expect(SpeechTrack(language: .korean).spoken == "ko")
    }

    @Test func aTrackIsCompleteOnceListenedToTheEnd() {
        var track = SpeechTrack(language: .english)
        track.duration = 100
        track.coverage.insert(0...60)
        #expect(!track.isComplete)
        track.coverage.insert(60...100)
        #expect(track.isComplete)
    }

    @Test func theCacheKeepsATrackPerVideoAndLanguage() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "speech-cache-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var track = SpeechTrack(language: .japanese)
        track.add(SpeechUtterance(start: 1, end: 2, text: "はい", language: "ja"))
        track.coverage.insert(0...30)
        SpeechSubtitleCache.save(track, video: "site|video|1", folder: folder)
        #expect(SpeechSubtitleCache.load(video: "site|video|1", language: .japanese, folder: folder) == track)
        #expect(SpeechSubtitleCache.load(video: "site|video|1", language: .english, folder: folder) == nil)
        #expect(SpeechSubtitleCache.load(video: "site|video|2", language: .japanese, folder: folder) == nil)
        for index in 0..<5 { SpeechSubtitleCache.save(SpeechTrack(language: .english), video: "v\(index)", folder: folder) }
        SpeechSubtitleCache.prune(folder, keeping: 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
    }
}

/// The generator against a pretend video: 300 s of sound, and a listener that hears "line N" every ten seconds.
@Suite struct SpeechSubtitleGeneratorTests {
    final class Audio: SpeechAudioSource, @unchecked Sendable {
        let lock = NSLock()
        var position = 0.0
        var seeks: [Double] = []
        var reads = 0
        let duration: Double? = 300
        func seek(to seconds: Double) throws { lock.withLock { position = seconds; seeks.append(seconds) } }
        func read(seconds: Double) throws -> SpeechAudioChunk? {
            lock.withLock {
                guard position < 300 else { return nil }
                reads += 1
                let length = min(seconds, 300 - position)
                defer { position += length }
                return SpeechAudioChunk(start: position, samples: [Float](repeating: 0, count: Int((length * Double(SpeechAudio.rate)).rounded())))
            }
        }
        func close() {}
    }

    final class Listener: SpeechListening {
        func accept(_ chunk: SpeechAudioChunk) -> [SpeechUtterance] {
            stride(from: (chunk.start / 10).rounded(.up) * 10, to: chunk.end, by: 10).map {
                SpeechUtterance(start: $0, end: $0 + 1.5, text: "line \(Int($0 / 10))", language: "en")
            }
        }
        func flush() -> [SpeechUtterance] { [] }
        func reset(at time: Double) {}
    }

    final class Latest: @unchecked Sendable {
        let lock = NSLock()
        var track: SpeechTrack?
        var states: [SpeechSubtitleGenerator.State] = []
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func listensAheadOfThePlayheadThenFollowsASeekAndFillsTheGapLater() async throws {
        let audio = Audio(), latest = Latest()
        let generator = SpeechSubtitleGenerator(track: SpeechTrack(language: .english), playhead: 0, openAudio: { _ in audio }, listener: { Listener() })
        generator.changed = { track in latest.lock.withLock { latest.track = track } }
        generator.stateChanged = { state in latest.lock.withLock { latest.states.append(state) } }
        generator.start()
        defer { generator.stop() }
        // Up to `ahead` past the playhead, then it waits.
        await waitUntil { latest.lock.withLock { latest.states.last == .waiting } }
        var track = try #require(latest.lock.withLock { latest.track })
        #expect(track.cues.first?.text == "line 0")
        #expect(track.cues.last.map { $0.start >= 140 && $0.start <= SpeechSubtitleGenerator.ahead } == true)
        #expect(track.coverage.reach(from: 0) >= SpeechSubtitleGenerator.ahead - SpeechSubtitleGenerator.behind)
        #expect(audio.lock.withLock { audio.seeks } == [0])

        // A seek far ahead: listening starts again just before the new place and runs to the end.
        generator.setPlayhead(250)
        await waitUntil { latest.lock.withLock { latest.track?.cues.last?.text == "line 29" && latest.states.last == .waiting } }
        track = try #require(latest.lock.withLock { latest.track })
        #expect(audio.lock.withLock { audio.seeks }.last == 250 - SpeechSubtitleGenerator.behind)
        #expect(!track.isComplete)
        #expect(!track.cues.contains { $0.text == "line 20" })

        // Back before the gap: only the stretch not heard yet is listened to, and the track is whole.
        generator.setPlayhead(140)
        await waitUntil { latest.lock.withLock { latest.track?.isComplete == true } }
        track = try #require(latest.lock.withLock { latest.track })
        #expect(track.isComplete)
        #expect(track.cues.map(\.text) == (0..<30).map { "line \($0)" })
    }

    @Test func aTrackFromTheCacheIsNotListenedToAgain() async {
        var cached = SpeechTrack(language: .english)
        cached.coverage.insert(0...300)
        cached.duration = 300
        let audio = Audio(), latest = Latest()
        let generator = SpeechSubtitleGenerator(track: cached, playhead: 20, openAudio: { _ in audio }, listener: { Listener() })
        generator.stateChanged = { state in latest.lock.withLock { latest.states.append(state) } }
        generator.start()
        await waitUntil { latest.lock.withLock { latest.states.last == .waiting } }
        generator.stop()
        #expect(audio.lock.withLock { audio.reads } == 0)
    }

    @Test func pausedItHoldsStill() async {
        let audio = Audio(), latest = Latest()
        let generator = SpeechSubtitleGenerator(track: SpeechTrack(language: .english), playhead: 0, openAudio: { _ in audio }, listener: { Listener() })
        generator.stateChanged = { state in latest.lock.withLock { latest.states.append(state) } }
        generator.pause()
        generator.start()
        await waitUntil { latest.lock.withLock { latest.states.last == .paused } }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(audio.lock.withLock { audio.reads } == 0)
        generator.resume()
        await waitUntil { latest.lock.withLock { latest.states.last == .waiting } }
        generator.stop()
        #expect(audio.lock.withLock { audio.reads } > 0)
    }
}

/// Generate Subtitles is offered only when the CDN's models.json lists the speech model (owner 12-17: hidden until the
/// model is published, then on without an app update).
@Suite struct SpeechModelCatalogTests {
    @Test func theCatalogListingTheSpeechModelOffersIt() {
        let listed = #"{"models":[{"id":"kokoro-zh-v1_1","kind":"tts","files":[]},{"id":"sense-voice-small-int8","kind":"speech","files":[{"path":"a","name":"a","size":1,"sha256":"x"}]}]}"#
        #expect(SpeechModel.lists(Data(listed.utf8)))
    }

    @Test func aCatalogWithoutItOrUnreadableKeepsItHidden() {
        let without = #"{"models":[{"id":"anime4k-upscale-S","kind":"upscale","files":[]},{"id":"kokoro-zh-v1_1","files":[]}]}"#
        #expect(!SpeechModel.lists(Data(without.utf8)))
        #expect(!SpeechModel.lists(Data(#"{"models":[{"id":"sense-voice-small-int8","kind":"tts"}]}"#.utf8)))
        #expect(!SpeechModel.lists(Data("not json".utf8)))
        #expect(!SpeechModel.lists(Data()))
    }
}

struct SpeechAudioAddressTests {
    /// A file opened with the app is read from its place on the disk, not only from what the player made of it (#8873).
    @Test func aLocalFilesSoundIsReadFromTheFileItself() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "audio-grouped", withExtension: "mp4", subdirectory: "Fixtures"))
        let copy = FileManager.default.temporaryDirectory.appending(path: "speech-\(UUID().uuidString).mp4")
        try FileManager.default.copyItem(at: fixture, to: copy)
        let folder = try LocalFolders.opened(copy)
        defer { try? LocalFolders.remove(folder.id); try? FileManager.default.removeItem(at: copy) }
        let name = copy.lastPathComponent
        let channel = CloudFiles.channel(CloudFile(id: "/" + name, name: name, isFolder: false), in: .local(folder), folder: "/", folderName: "speech")
        let samples = try await Task.detached {
            let audio = try SpeechAudio.open(channel.url, headers: [:], cancelled: { false })
            defer { audio.close() }
            return try audio.read(seconds: 0.5)?.samples.count ?? 0
        }.value
        #expect(samples > 0)
    }
}
