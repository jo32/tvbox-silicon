import CoreGraphics
import AVFoundation
import TVCore
import XCTest
@testable import PlaybackHistoryQA
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class MusicLyricsRenderingTests: XCTestCase {
    private func lyrics(_ content: String) throws -> MusicLyrics {
        let xml = "<tt xmlns=\"http://www.w3.org/ns/ttml\" xmlns:ttm=\"http://www.w3.org/ns/ttml#metadata\"><body><div>\(content)</div></body></tt>"
        return try XCTUnwrap(MusicLyrics.parse(xml, platform: .qq))
    }

    private func lyric(_ content: String) throws -> MusicLyricLine {
        try XCTUnwrap(try lyrics(content).lines.first)
    }

    private func render(_ drawing: MusicLyricDrawing, at time: Double, reduceMotion: Bool = true,
                        active: Bool = true) throws -> (CGImage, [UInt8]) {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(drawing.width), height: Int(ceil(drawing.height)),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: drawing.width, height: drawing.height))
        // Match Canvas's top-left origin before calling the production renderer.
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: 1, y: -1)
        drawing.draw(in: context, time: time, active: active, color: CGColor(gray: 1, alpha: 1), reduceMotion: reduceMotion)
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (try XCTUnwrap(context.makeImage()), Array(UnsafeBufferPointer(start: bytes, count: context.bytesPerRow * context.height)))
    }

    private func brightness(_ bytes: [UInt8]) -> Int {
        stride(from: 0, to: bytes.count, by: 4).reduce(0) { $0 + Int(bytes[$1]) + Int(bytes[$1 + 1]) + Int(bytes[$1 + 2]) }
    }

    private func attach(_ frames: [(String, CGImage)]) {
        for (name, image) in frames {
            #if os(macOS)
            let attachment = XCTAttachment(image: NSImage(cgImage: image, size: .zero))
            #else
            let attachment = XCTAttachment(image: UIImage(cgImage: image))
            #endif
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testWordSweepRendersProgressAndRewindsExactly() throws {
        let line = try lyric("""
        <p begin="1s" end="5s"><span begin="1s" end="3s">Hello</span> <span begin="3s" end="5s">世界</span></p>
        """)
        let drawing = MusicLyricDrawing(line: line, fontSize: 38, width: 360)
        let before = try render(drawing, at: 0)
        let middle = try render(drawing, at: 2)
        let after = try render(drawing, at: 5)
        XCTAssertLessThan(brightness(before.1), brightness(middle.1))
        XCTAssertLessThan(brightness(middle.1), brightness(after.1))
        XCTAssertEqual(try render(drawing, at: 0).1, before.1)
        attach([("lyrics-before", before.0), ("lyrics-sweeping", middle.0), ("lyrics-complete", after.0)])
    }

    func testWordSweepHasASoftEdgeInsideTheGlyph() throws {
        // The crossbar spans the middle of H. Compare its opaque pixels with the same glyph
        // before/after singing, so font antialiasing cannot masquerade as a soft sweep edge.
        let line = try lyric("<p begin=\"1s\" end=\"5s\"><span begin=\"1s\" end=\"5s\">H</span></p>")
        let drawing = MusicLyricDrawing(line: line, fontSize: 160, width: 260)
        let before = try render(drawing, at: 1)
        let middle = try render(drawing, at: 3)
        let complete = try render(drawing, at: 5)
        var softlyLitColumns = Set<Int>()
        for y in 0..<complete.0.height {
            for x in 0..<complete.0.width {
                let offset = y * complete.0.bytesPerRow + x * 4
                let dark = Int(before.1[offset]), bright = Int(complete.1[offset])
                guard bright >= 245, (60...100).contains(dark) else { continue }
                let fraction = Double(Int(middle.1[offset]) - dark) / Double(bright - dark)
                if (0.12...0.88).contains(fraction) { softlyLitColumns.insert(x) }
            }
        }
        attach([("lyrics-soft-edge-before", before.0), ("lyrics-soft-edge-middle", middle.0),
                ("lyrics-soft-edge-complete", complete.0)])
        XCTAssertGreaterThan(softlyLitColumns.count, 3,
                             "The sweep needs a visible gradient across several columns, not one clipped edge.")
        XCTAssertEqual(try render(drawing, at: 3).1, middle.1, "Seeking back must reproduce the same feathered highlight.")
    }

    func testActivatingAnUnsungLinePreservesOverhangsAndCombiningMarks() throws {
        // Advance widths are not ink bounds: f/j and combining marks can paint outside them.
        // The complete-line inactive rendering is our reference, including font fallback runs.
        for text in ["Af", "Aj", "Af\u{0301}j\u{0323}", "Afj\u{0308} 世界 שָׁלוֹם"] {
            let line = try lyric("<p begin=\"1s\" end=\"5s\"><span begin=\"1s\" end=\"5s\">\(text)</span></p>")
            let drawing = MusicLyricDrawing(line: line, fontSize: 80, width: 800)
            let inactive = try render(drawing, at: 0, active: false)
            let active = try render(drawing, at: 0)
            XCTAssertGreaterThan(brightness(inactive.1), 0)
            XCTAssertTrue(active.1 == inactive.1, "Activating unsung \(text) must not crop or repaint any glyph.")
        }
    }

    func testLongWordLiftsItsDimTailWithoutLeavingAStationaryCopy() throws {
        let line = try lyric("<p begin=\"1s\" end=\"5s\"><span begin=\"1s\" end=\"5s\">MMMMMMMM</span></p>")
        let drawing = MusicLyricDrawing(line: line, fontSize: 80, width: 1000)
        let before = try render(drawing, at: 1)
        let lifted = try render(drawing, at: 3, reduceMotion: false)
        let reduced = try render(drawing, at: 3)
        let complete = try render(drawing, at: 5)
        var inkColumns = Set<Int>()
        for y in 0..<complete.0.height {
            for x in 0..<complete.0.width where complete.1[y * complete.0.bytesPerRow + x * 4] > 200 {
                inkColumns.insert(x)
            }
        }
        let first = try XCTUnwrap(inkColumns.min()), last = try XCTUnwrap(inkColumns.max())
        // Sample the unsung tail, well beyond the half-complete sweep and its feather.
        let tail = first + (last - first) * 3 / 4
        var vacatedPixels = 0
        var reducedTailChanged = false
        for y in 0..<complete.0.height {
            for x in tail...last {
                let offset = y * complete.0.bytesPerRow + x * 4
                let original = Int(before.1[offset])
                if original >= 30, Int(lifted.1[offset]) < original - 20 { vacatedPixels += 1 }
                if reduced.1[offset] != before.1[offset] { reducedTailChanged = true }
            }
        }
        attach([("lyrics-long-word-before", before.0), ("lyrics-long-word-lifted", lifted.0),
                ("lyrics-long-word-reduced-motion", reduced.0), ("lyrics-long-word-complete", complete.0)])
        XCTAssertGreaterThan(vacatedPixels, 10,
                             "The dim part must move with its word instead of remaining as a stationary copy.")
        XCTAssertFalse(reducedTailChanged, "Reduce Motion must keep unsung glyphs at their original baseline.")
        XCTAssertEqual(try render(drawing, at: 1, reduceMotion: false).1, before.1,
                       "Word motion must start at the original baseline.")
        XCTAssertEqual(try render(drawing, at: 5, reduceMotion: false).1, complete.1,
                       "The completed word must settle at its original baseline.")
        XCTAssertEqual(try render(drawing, at: 3, reduceMotion: false).1, lifted.1,
                       "Word motion must be reproducible after a seek.")
    }

    func testWordTimingWaitsThroughAnInstrumentalGap() throws {
        let line = try lyric("<p begin=\"1s\" end=\"6s\"><span begin=\"1s\" end=\"2s\">One</span> <span begin=\"5s\" end=\"6s\">two</span></p>")
        let drawing = MusicLyricDrawing(line: line, fontSize: 32, width: 280)
        XCTAssertEqual(try render(drawing, at: 2).1, try render(drawing, at: 4).1)
        XCTAssertNotEqual(try render(drawing, at: 4).1, try render(drawing, at: 5.5).1)
    }

    func testMultilineWordsWrapAtNarrowWidthsWithoutLosingGlyphs() throws {
        let line = try lyric("<p begin=\"1s\" end=\"5s\"><span begin=\"1s\" end=\"5s\">A long lyric with 中文 and 👋🏽 that wraps across several lines</span></p>")
        let wide = MusicLyricDrawing(line: line, fontSize: 30, width: 600)
        let narrow = MusicLyricDrawing(line: line, fontSize: 30, width: 160)
        XCTAssertGreaterThan(narrow.height, wide.height)
        XCTAssertGreaterThan(brightness(try render(narrow, at: 5).1), 0)
        XCTAssertLessThan(brightness(try render(narrow, at: 0).1), brightness(try render(narrow, at: 5).1))
    }

    func testRightToLeftWordInAnEnglishLineSweepsFromItsRightEdge() throws {
        let line = try lyric("<p begin=\"1s\" end=\"6s\"><span begin=\"1s\" end=\"3s\">Hello </span><span begin=\"3s\" end=\"5s\">שלום</span><span begin=\"5s\" end=\"6s\"> world</span></p>")
        for alignment in [MusicLyricAlignment.leading, .trailing] {
            let drawing = MusicLyricDrawing(line: line, fontSize: 38, width: 600, alignment: alignment)
            let before = try render(drawing, at: 3)
            let partial = try render(drawing, at: 3.5)
            let complete = try render(drawing, at: 5)
            func centerOfAddedLight(_ image: (CGImage, [UInt8])) -> Double {
                var total = 0.0, weighted = 0.0
                for y in 0..<image.0.height {
                    for x in 0..<image.0.width {
                        let offset = y * image.0.bytesPerRow + x * 4
                        let difference = max(0, Int(image.1[offset]) - Int(before.1[offset]))
                        total += Double(difference)
                        weighted += Double(difference * x)
                    }
                }
                return total > 0 ? weighted / total : 0
            }
            XCTAssertGreaterThan(brightness(partial.1), brightness(before.1))
            XCTAssertGreaterThan(centerOfAddedLight(partial), centerOfAddedLight(complete))
        }
    }

    func testTimedSyllablesInsideALigatureEachReceiveAHighlight() throws {
        let line = try lyric("<p begin=\"1s\" end=\"3s\"><span begin=\"1s\" end=\"2s\">f</span><span begin=\"2s\" end=\"3s\">i</span></p>")
        for alignment in [MusicLyricAlignment.leading, .trailing] {
            let drawing = MusicLyricDrawing(line: line, fontSize: 60, width: 200, alignment: alignment)
            let first = try render(drawing, at: 2)
            let second = try render(drawing, at: 3)
            XCTAssertLessThan(brightness(first.1), brightness(second.1))
            XCTAssertGreaterThan(brightness(first.1), brightness(try render(drawing, at: 1).1))
        }
    }

    func testAMLLDuetAndBackgroundSweepIndependentlyDuringOverlap() throws {
        let lyrics = try lyrics("""
        <p begin="1" end="5" ttm:agent="alice">
        <span begin="1" end="5">Lead</span><span ttm:role="x-roman">liid</span>
        <span ttm:role="x-bg"><span begin="2" end="4">(Ah)</span><span ttm:role="x-roman">aa</span></span>
        </p>
        <p begin="3" end="6" ttm:agent="bob"><span begin="3" end="6">Reply</span></p>
        """)
        let lead = try XCTUnwrap(lyrics.lines.firstIndex { $0.text == "Lead" })
        let background = try XCTUnwrap(lyrics.lines.firstIndex { $0.isBackground == true })
        let reply = try XCTUnwrap(lyrics.lines.firstIndex { $0.agent == "bob" })
        XCTAssertEqual(lyrics.lines.count, 3)
        XCTAssertEqual(lyrics.lines[lead].romanization, "liid")
        XCTAssertEqual(lyrics.lines[background].romanization, "aa")
        let primaryAgent = MusicLyricAlignment.primaryAgent(in: lyrics)
        XCTAssertEqual(primaryAgent, "alice")
        XCTAssertEqual(MusicLyricAlignment(line: lyrics.lines[lead], primaryAgent: primaryAgent), .leading)
        XCTAssertEqual(MusicLyricAlignment(line: lyrics.lines[background], primaryAgent: primaryAgent), .leading)
        XCTAssertEqual(MusicLyricAlignment(line: lyrics.lines[reply], primaryAgent: primaryAgent), .trailing)
        let singing = lyrics.activeIndices(at: 3.5)
        XCTAssertEqual(singing, Set([lead, background, reply]))
        for index in singing {
            let alignment = MusicLyricAlignment(line: lyrics.lines[index], primaryAgent: primaryAgent)
            let drawing = MusicLyricDrawing(line: lyrics.lines[index], fontSize: 38, width: 360, alignment: alignment)
            let early = try render(drawing, at: 3.25, active: singing.contains(index))
            let late = try render(drawing, at: 3.75, active: singing.contains(index))
            XCTAssertLessThan(brightness(early.1), brightness(late.1), "Every overlapping voice must advance, including the lead.")
            XCTAssertEqual(try render(drawing, at: 3.25).1, early.1, "Seeking must restore each voice's own sweep.")
        }
        XCTAssertEqual(lyrics.activeIndices(at: 4), Set([lead, reply]))
        XCTAssertTrue(lyrics.activeIndices(at: 6).isEmpty)
    }

    func testDuetAlignmentUsesTheFirstLeadEvenWhenABackgroundVoiceStartsEarlier() throws {
        let lyrics = try lyrics("""
        <p begin="2" end="5" ttm:agent="soloist"><span begin="2" end="5">Lead</span>
        <span ttm:role="x-bg"><span begin="1" end="3">(Ah)</span></span></p>
        <p begin="6" end="8" ttm:agent="guest"><span begin="6" end="8">Guest</span></p>
        """)
        let primaryAgent = MusicLyricAlignment.primaryAgent(in: lyrics)
        XCTAssertEqual(primaryAgent, "soloist")
        XCTAssertEqual(lyrics.lines.first?.isBackground, true)
        XCTAssertEqual(MusicLyricAlignment(line: try XCTUnwrap(lyrics.lines.first { $0.agent == "guest" }),
                                          primaryAgent: primaryAgent), .trailing)
        XCTAssertEqual(MusicLyricAlignment(line: try lyric("<p begin=\"1s\" end=\"2s\">No performer</p>"),
                                          primaryAgent: primaryAgent), .leading)
    }

    func testAMLLConventionalDuetSideDoesNotDependOnWhoSingsFirst() throws {
        let lyrics = try lyrics("""
        <p begin="1" end="2" ttm:agent="v2"><span begin="1" end="2">Guest first</span></p>
        <p begin="3" end="4" ttm:agent="v1"><span begin="3" end="4">Lead second</span></p>
        """)
        let primaryAgent = MusicLyricAlignment.primaryAgent(in: lyrics)
        XCTAssertEqual(primaryAgent, "v1")
        XCTAssertEqual(MusicLyricAlignment(line: lyrics.lines[0], primaryAgent: primaryAgent), .trailing)
        XCTAssertEqual(MusicLyricAlignment(line: lyrics.lines[1], primaryAgent: primaryAgent), .leading)
    }

    func testTrailingDuetPreservesWrappedGlyphsAndReproducibleProgress() throws {
        let line = try lyric("<p begin=\"1s\" end=\"5s\"><span begin=\"1s\" end=\"5s\">A long lyric with 中文 and 👋🏽 wrapping over rows</span></p>")
        let leading = MusicLyricDrawing(line: line, fontSize: 30, width: 180)
        let trailing = MusicLyricDrawing(line: line, fontSize: 30, width: 180, alignment: .trailing)
        XCTAssertEqual(leading.height, trailing.height)
        let inactive = try render(trailing, at: 1, active: false)
        let unsung = try render(trailing, at: 1)
        let middle = try render(trailing, at: 3)
        let complete = try render(trailing, at: 5)
        attach([("lyrics-trailing-inactive", inactive.0), ("lyrics-trailing-unsung", unsung.0),
                ("lyrics-trailing-sweeping", middle.0), ("lyrics-trailing-complete", complete.0)])
        XCTAssertTrue(inactive.1 == unsung.1,
                      "The inactive line and its first active frame must use identical row offsets.")
        XCTAssertLessThan(brightness(unsung.1), brightness(middle.1))
        XCTAssertLessThan(brightness(middle.1), brightness(complete.1))
        XCTAssertEqual(try render(trailing, at: 3).1, middle.1)
        XCTAssertEqual(Double(brightness(try render(leading, at: 5).1)), Double(brightness(complete.1)),
                       accuracy: Double(brightness(complete.1)) * 0.05, "Aligning must preserve the complete word's ink.")
    }

    func testInactiveWordLinesStayIdenticalAcrossClockUpdates() throws {
        let line = try lyric("<p begin=\"1s\" end=\"5s\"><span begin=\"1s\" end=\"5s\">Inactive</span></p>")
        let drawing = MusicLyricDrawing(line: line, fontSize: 38, width: 360, alignment: .trailing)
        let before = try render(drawing, at: 0, reduceMotion: false, active: false)
        XCTAssertEqual(try render(drawing, at: 3, reduceMotion: false, active: false).1, before.1)
        XCTAssertEqual(try render(drawing, at: 8, reduceMotion: false, active: false).1, before.1)
    }

    @MainActor func testLyricClockUsesThePlayerThroughPausesSeeksAndOffsets() async throws {
        let clip = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "clip", withExtension: "mp4"))
        let session = MusicPlaybackSession()
        defer { session.stop() }
        session.player.isMuted = true
        session.player.replaceCurrentItem(with: AVPlayerItem(url: clip))
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while session.player.currentItem?.status != .readyToPlay {
            guard ContinuousClock.now < deadline else { XCTFail("Local media did not become ready"); return }
            try await Task.sleep(for: .milliseconds(30))
        }
        // No queue/timer updates position here: this proves the lyric clock comes from AVPlayer.
        let forward = await session.player.seek(to: CMTime(seconds: 6, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        XCTAssertTrue(forward)
        session.adjustLyrics(by: 0.5)
        XCTAssertEqual(session.lyricsTime, 6.5, accuracy: 0.03)
        session.player.pause()
        let paused = session.lyricsTime
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(session.lyricsTime, paused, accuracy: 0.01)
        let rewind = await session.player.seek(to: CMTime(seconds: 1, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        XCTAssertTrue(rewind)
        XCTAssertEqual(session.lyricsTime, 1.5, accuracy: 0.03)
        session.adjustLyrics(by: -1)
        XCTAssertEqual(session.lyricsTime, 0.5, accuracy: 0.03)
    }

    @MainActor func testImportedLyricsSurviveOnlineSettingsAndARejectedReplacement() async throws {
        let defaults = UserDefaults.standard
        let savedDefaults = [MusicOnlineTTMLSettings.enabledKey, MusicOnlineTTMLSettings.mirrorTemplateKey,
                             MusicLyricsPreferences.choicesKey].map { ($0, defaults.object(forKey: $0)) }
        let audio = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
        let session = MusicPlaybackSession(library: MusicLibrary(file: nil))
        var songID: String?
        defer {
            session.stop()
            for (key, value) in savedDefaults {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            if let songID { MusicLyricsPreferences().setImportedLyrics(nil, for: songID) }
            try? FileManager.default.removeItem(at: audio)
        }
        try writeSilentAudio(to: audio)
        let context = PlaybackHistoryContext(origin: URL(string: "https://lyrics-test.invalid")!,
            sourceKey: UUID().uuidString, sourceName: "Podcast Lyrics QA", videoID: "album", videoName: "QA",
            episodeID: "song", episodeName: "Imported lyrics", episodeFlag: "local")
        var track = TVCore.MusicTrack(source: context, address: audio.absoluteString)
        track.duration = 60
        var imported = try XCTUnwrap(MusicLyrics.parseTTML("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="1s" end="5s"><span begin="1s" end="3s">Hello </span><span begin="3s" end="5s">world</span></p>
        </div></body></tt>
        """, platform: .ext))
        imported.sourceName = "Listener.ttml"
        songID = track.id
        XCTAssertTrue(MusicLyricsPreferences().setImportedLyrics(imported, for: track.id))
        session.onlineLyricsSettings = MusicOnlineTTMLSettings()
        session.player.isMuted = true
        session.play(MusicQueue(tracks: [track]), stream: Channel(name: "Local audio", url: audio))

        func waitForImportedLyrics() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while session.lyricsLoading || session.lyrics?.sourceName != "Listener.ttml" {
                guard ContinuousClock.now < deadline else {
                    XCTFail("Imported lyrics did not finish loading: \(session.failure ?? "no playback failure")")
                    throw NSError(domain: "MusicLyricsRenderingTests", code: 1)
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        func assertImportedLyrics() {
            XCTAssertEqual(session.track?.id, track.id)
            XCTAssertTrue(session.usesImportedLyrics)
            XCTAssertNil(session.lyricsChoice)
            XCTAssertEqual(session.lyrics?.sourceName, "Listener.ttml")
            XCTAssertEqual(session.lyrics?.lines.first?.text, "Hello world")
            XCTAssertEqual(session.lyrics?.lines.first?.words?.map(\.time), [1, 3])
            XCTAssertEqual(session.lyrics?.lines.first?.words?.map(\.endTime), [3, 5])
        }

        try await waitForImportedLyrics()
        session.player.pause()
        assertImportedLyrics()

        // Dismissing a search cancels the pending choice. Even a valid download must not replace the saved lyrics.
        let cancelledImport = Task {
            await session.importLyrics("<tt><body><p begin=\"1s\" end=\"5s\"><span begin=\"1s\" end=\"5s\">Cancelled</span></p></body></tt>",
                                       name: "Cancelled.ttml", for: track.id)
        }
        cancelledImport.cancel()
        let cancelledAccepted = await cancelledImport.value
        XCTAssertFalse(cancelledAccepted)
        assertImportedLyrics()
        XCTAssertEqual(MusicLyricsPreferences().importedLyrics(for: track.id)?.sourceName, "Listener.ttml")

        session.onlineLyricsSettings.enabled = true
        try await waitForImportedLyrics()
        assertImportedLyrics()
        session.onlineLyricsSettings.mirrorTemplate = "https://mirror.invalid/%p/%s.ttml"
        try await waitForImportedLyrics()
        assertImportedLyrics()

        // A settings reload is queued on the main actor. Rejecting an import before it runs
        // invalidates that load's revision; the existing import must reload and clear the spinner.
        session.onlineLyricsSettings.enabled = false
        XCTAssertTrue(session.lyricsLoading)
        let accepted = await session.importLyrics("not a TTML document", name: "Broken.ttml", for: track.id)
        XCTAssertFalse(accepted)
        try await waitForImportedLyrics()
        XCTAssertFalse(session.lyricsLoading)
        assertImportedLyrics()
        XCTAssertEqual(MusicLyricsPreferences().importedLyrics(for: track.id)?.sourceName, "Listener.ttml")

        // One timed word fits the TTML input limit, but JSON keeps its text in both the line and word.
        // This reaches storage rejection after parsing, with another settings reload still queued.
        let oversizedText = "<tt><body><p begin=\"1s\" end=\"5s\"><span begin=\"1s\" end=\"5s\">"
            + String(repeating: "x", count: 1_010_000) + "</span></p></body></tt>"
        let oversizedLyrics = try XCTUnwrap(MusicLyrics.parseTTML(oversizedText, platform: .ext))
        XCTAssertGreaterThan(try JSONEncoder().encode(oversizedLyrics).count, MusicImportedLyricsStore.fileLimit)
        session.onlineLyricsSettings.enabled = true
        XCTAssertTrue(session.lyricsLoading)
        let stored = await session.importLyrics(oversizedText, name: "TooLarge.ttml", for: track.id)
        XCTAssertFalse(stored)
        try await waitForImportedLyrics()
        XCTAssertFalse(session.lyricsLoading)
        assertImportedLyrics()
        XCTAssertEqual(MusicLyricsPreferences().importedLyrics(for: track.id)?.sourceName, "Listener.ttml")

        // Plain text is readable as catalog lyrics, but must not replace a timed file the listener picked.
        let untimed = await session.importLyrics("[ti:Song]\n[00:75]No valid time\nPlain text", name: "Broken.lrc", for: track.id)
        XCTAssertFalse(untimed)
        try await waitForImportedLyrics()
        assertImportedLyrics()

        let lrc = Data("\u{FEFF}[offset:250]\r\n[00:01.50][00:05.00]Again".utf8)
        let previousID = UUID().uuidString
        defer { MusicLyricsPreferences().setImportedLyrics(nil, for: previousID) }
        let stale = await session.importLyrics(lrc, name: "Previous.lrc", for: previousID)
        XCTAssertFalse(stale)
        XCTAssertNil(MusicLyricsPreferences().importedLyrics(for: previousID))
        XCTAssertEqual(MusicLyricsPreferences().importedLyrics(for: track.id)?.sourceName, "Listener.ttml")

        let replaced = await session.importLyrics(lrc, name: "Listener.LRC", for: track.id)
        XCTAssertTrue(replaced)
        XCTAssertEqual(session.lyrics?.lines.map(\.time), [1.25, 4.75])
        let saved = try XCTUnwrap(MusicLyricsPreferences().importedLyrics(for: track.id))
        XCTAssertEqual(saved.sourceName, "Listener.LRC")
        XCTAssertEqual(saved.lines.map(\.text), ["Again", "Again"])
    }

    private func writeSilentAudio(to url: URL) throws {
        // Audio only: the existing video fixture would hand source playback to the video player.
        let sampleRate: UInt32 = 8_000, dataBytes: UInt32 = 60 * 8_000 * 2
        var data = Data("RIFF".utf8)
        func append(_ value: UInt32, bytes: Int) {
            for index in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
        }
        append(36 + dataBytes, bytes: 4)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(16, bytes: 4)
        append(1, bytes: 2) // PCM
        append(1, bytes: 2) // Mono
        append(sampleRate, bytes: 4)
        append(sampleRate * 2, bytes: 4)
        append(2, bytes: 2)
        append(16, bytes: 2)
        data.append(contentsOf: "data".utf8)
        append(dataBytes, bytes: 4)
        data.append(Data(count: Int(dataBytes)))
        try data.write(to: url)
    }
}

/// Novels stays in More while a subscription offers book source lists to add, even when it unlocks
/// no extras and none is added yet (#6089, #6090); with nothing at all it stays hidden as before.
final class NovelsSectionVisibilityTests: XCTestCase {
    func testOffersKeepNovelsFindable() {
        XCTAssertTrue(Store.novelsHidden(extrasUnlocked: false, lists: 0, shelf: 0, offers: 0))
        XCTAssertFalse(Store.novelsHidden(extrasUnlocked: false, lists: 0, shelf: 0, offers: 1))
        XCTAssertFalse(Store.novelsHidden(extrasUnlocked: false, lists: 1, shelf: 0, offers: 0))
        XCTAssertFalse(Store.novelsHidden(extrasUnlocked: false, lists: 0, shelf: 1, offers: 0))
        XCTAssertFalse(Store.novelsHidden(extrasUnlocked: true, lists: 0, shelf: 0, offers: 0))
    }
}
