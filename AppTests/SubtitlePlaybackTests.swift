import AVFoundation
import TVCore
import XCTest
import SwiftUI
@testable import PlaybackHistoryQA

@MainActor final class SubtitlePlaybackTests: XCTestCase {
    private func wait(_ description: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(25))
        while !condition() {
            guard ContinuousClock.now < deadline else { XCTFail(description); throw NSError(domain: "SubtitlePlaybackTests", code: 1) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func play(_ file: String, series: String, in session: PlaybackSession) async throws -> MediaTracks.Group {
        let asset = try XCTUnwrap(Bundle(for: Self.self).url(forResource: file, withExtension: "mkv"))
        session.player.isMuted = true
        session.start(Channel(name: file, url: asset, skipScope: series))
        try await wait("loading subtitle tracks for " + file) { session.mediaTracks.legible != nil }
        session.player.pause()
        return try XCTUnwrap(session.mediaTracks.legible)
    }

    /// Ink bounds in top-left pixel coordinates and the number of separate horizontal bands of ink.
    private func ink(in image: CGImage) throws -> (bounds: CGRect, bands: Int) {
        var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                                                  bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        var bounds = CGRect.null, bands = 0, previousRow = false
        for y in 0..<image.height {
            var hasInk = false
            for x in 0..<image.width where rgba[(y * image.width + x) * 4 + 3] > 160 {
                hasInk = true
                bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
            if hasInk && !previousRow { bands += 1 }
            previousRow = hasInk
        }
        return (bounds, bands)
    }

    func testTwoLineSubtitlePreviewAndLivePGSStyleChanges() throws {
        XCTAssertEqual(SubtitleSpot.allCases, [.top, .middle, .bottom])
        XCTAssertEqual(SubtitlePreview.sample, [L10n.text("This is how subtitles will look"), L10n.text("on every video you play")])
        let cues = SubtitleCues()
        let previous = SubtitleStyle.load()
        defer { previous.save() }
        let lines = SubtitleLines(lines: SubtitlePreview.sample, style: SubtitleStyle(), letters: 40, oneLine: true)
        let image = try XCTUnwrap(ImageRenderer(content: lines.fixedSize().padding(4)).cgImage)
        let authored = try ink(in: image)
        XCTAssertGreaterThanOrEqual(authored.bands, 2)
        let picture = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let sample = StyledSubtitleFrame(image: image, rect: CGRect(x: 80, y: 100, width: image.width, height: image.height),
                                         size: picture.size, fitsCanvas: true)
        var custom = SubtitleStyle()
        custom.size = 7.5
        SubtitleSpot.bottom.apply(to: &custom)
        for style in [custom, SubtitleStyle()] {
            style.save()
            XCTAssertEqual(cues.style, style)
            let cue = PGSSubtitleImage(frame: sample, style: cues.style, picture: picture, visible: picture)
            let renderer = ImageRenderer(content: cue.frame(width: picture.width, height: picture.height))
            let drawn = try ink(in: XCTUnwrap(renderer.cgImage))
            let rect = sample.pgsImageRect(in: picture, visible: picture, style: style)
            XCTAssertGreaterThanOrEqual(drawn.bands, 2)
            XCTAssertEqual(drawn.bounds.minX, rect.minX + authored.bounds.minX * style.relativeSize, accuracy: 2)
            XCTAssertEqual(drawn.bounds.minY, rect.minY + authored.bounds.minY * style.relativeSize, accuracy: 2)
            XCTAssertEqual(drawn.bounds.width, authored.bounds.width * style.relativeSize, accuracy: 2)
            XCTAssertEqual(drawn.bounds.height, authored.bounds.height * style.relativeSize, accuracy: 2)
        }
    }

    func testSecondaryFilesHaveIndependentSelectionTimingAndClock() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let main = folder.appendingPathComponent("main.srt"), second = folder.appendingPathComponent("second.srt")
        try "1\n00:00:00,100 --> 00:00:02,000\nMain subtitle\n".write(to: main, atomically: true, encoding: .utf8)
        try "1\n00:00:00,100 --> 00:00:02,000\nSecondary subtitle\n".write(to: second, atomically: true, encoding: .utf8)
        let session = PlaybackSession()
        defer { session.stop() }
        let files = session.externalSubtitles
        files.add(file: main)
        let primary = try XCTUnwrap(files.selected)
        files.add(file: second, to: .secondary)
        let secondary = try XCTUnwrap(files.secondarySelected)
        XCTAssertEqual(files.selected, primary)
        XCTAssertNotEqual(primary, secondary)
        session.subtitles.advance(to: 0.5)
        XCTAssertEqual(session.subtitles.lines, ["Main subtitle"])
        XCTAssertEqual(session.secondarySubtitles.lines, ["Secondary subtitle"])
        files.setTiming(SubtitleTiming(delay: 1), in: .secondary)
        XCTAssertEqual(files.timing, SubtitleTiming())
        session.subtitles.advance(to: 0.5)
        XCTAssertEqual(session.subtitles.lines, ["Main subtitle"])
        XCTAssertTrue(session.secondarySubtitles.lines.isEmpty)
        session.subtitles.advance(to: 2.5)
        XCTAssertTrue(session.subtitles.lines.isEmpty)
        XCTAssertEqual(session.secondarySubtitles.lines, ["Secondary subtitle"])
        // A backward seek and a primary native selection leave the independent secondary alive.
        session.subtitles.advance(to: 1.5)
        files.nativeChosen()
        XCTAssertNil(files.selected)
        XCTAssertEqual(files.secondarySelected, secondary)
        XCTAssertTrue(session.subtitles.needsClock)
        XCTAssertEqual(session.secondarySubtitles.lines, ["Secondary subtitle"])
        session.chooseSecondarySubtitleTrack(nil)
        XCTAssertNil(files.secondarySelected)
        XCTAssertTrue(session.secondarySubtitles.lines.isEmpty)
        XCTAssertFalse(session.subtitles.needsClock)
        // Choosing an existing file for the other slot moves it rather than drawing it twice.
        files.select(primary)
        files.select(primary, in: .secondary)
        XCTAssertNil(files.selected)
        XCTAssertEqual(files.secondarySelected, primary)
        session.stop()
        XCTAssertNil(files.secondarySelected)
        XCTAssertTrue(session.secondarySubtitles.lines.isEmpty)
    }

    func testSecondaryOverlayUsesASeparateReadingBand() throws {
        let previous = SubtitleStyle.load()
        defer { previous.save() }
        SubtitleStyle().save()
        let main = SubtitleCues(), second = SubtitleCues()
        main.secondary = second
        func document(_ name: String) throws -> SubtitleDocument {
            try SubtitleDocument(id: name, name: name + ".srt", data: Data("1\n00:00:00,100 --> 00:00:02,000\nSubtitle \(name)\n".utf8))
        }
        main.show(try document("main"), timing: SubtitleTiming(), at: 0.5)
        second.show(try document("secondary"), timing: SubtitleTiming(), at: 0.5)
        let size = CGSize(width: 640, height: 360)
        let image = try XCTUnwrap(ImageRenderer(content: SubtitleOverlay(cues: main).frame(width: size.width, height: size.height)).cgImage)
        let drawn = try ink(in: image)
        XCTAssertGreaterThanOrEqual(drawn.bands, 2)
        XCTAssertGreaterThan(drawn.bounds.height, size.height * 0.5)
        var top = SubtitleStyle()
        top.place(at: CGPoint(x: 0.25, y: 0.1))
        let opposite = SubtitleOverlay.secondaryStyle(for: top)
        XCTAssertEqual(opposite.x, top.x)
        XCTAssertEqual(opposite.y, SubtitleStyle.bottom)
        XCTAssertLessThan(SubtitleOverlay.secondaryStyle(for: SubtitleStyle()).y, 0.5)
    }

    func testSecondaryEmbeddedSubtitleDoesNotReplacePrimary() async throws {
        let session = PlaybackSession()
        defer { session.stop() }
        let group = try await play("subtitles", series: UUID().uuidString, in: session)
        let primary = try XCTUnwrap(group.options.first)
        session.chooseSubtitle(primary, in: group.group)
        let secondary = try XCTUnwrap(session.secondarySubtitleTracks.first { $0.position == 2 })
        XCTAssertEqual(secondary.title, group.name(group.options[2]))
        session.chooseSecondarySubtitleTrack(secondary.id)
        XCTAssertEqual(session.secondarySubtitleTrack, secondary.id)
        XCTAssertEqual(session.mediaTracks.selected(in: group), primary)
        await session.player.seek(to: CMTime(seconds: 0.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        session.subtitles.advance(to: 0.5)
        try await wait("rendering the secondary SRT beside the primary PGS") {
            session.subtitles.advance(to: 0.5)
            return !session.secondarySubtitles.lines.isEmpty
        }
        XCTAssertEqual(session.secondarySubtitles.lines, [session.secondarySubtitles.style.script.convert("简体中文字幕")])
        session.chooseSecondarySubtitleTrack(nil)
        XCTAssertNil(session.secondarySubtitleTrack)
        XCTAssertTrue(session.secondarySubtitles.lines.isEmpty)
        XCTAssertEqual(session.mediaTracks.selected(in: group), primary)
        session.chooseSecondarySubtitleTrack(secondary.id)
        _ = try await play("reordered", series: UUID().uuidString, in: session)
        XCTAssertNil(session.secondarySubtitleTrack)
        XCTAssertTrue(session.secondarySubtitles.lines.isEmpty)
    }

    func testTrackMenuAndPerSeriesChoicesWithRealMatroska() async throws {
        var session = PlaybackSession()
        defer { session.stop() }
        let series = UUID().uuidString, other = UUID().uuidString
        let initial = try await play("subtitles", series: series, in: session)
        XCTAssertEqual(initial.descriptions.compactMap(\.format), ["PGS", "ASS", "SRT"])
        XCTAssertEqual(Set(initial.descriptions.compactMap(\.language)).count, 1)
        let srt = try XCTUnwrap(initial.options.last)
        #if os(macOS)
        let menu = NSHostingMenu(rootView: EmbeddedSubtitlePicker(session: session))
        menu.update()
        let titles = menu.items.map(\.title)
        for option in initial.options { XCTAssertTrue(titles.contains(initial.name(option)), "\(titles)") }
        let index = try XCTUnwrap(titles.firstIndex(of: initial.name(srt)))
        menu.performActionForItem(at: index)
        #else
        session.chooseSubtitle(srt, in: initial.group)
        #endif
        try await wait("selecting SRT") { session.mediaTracks.selected(in: initial) == srt }
        session.stop()
        session = PlaybackSession()
        let reordered = try await play("reordered", series: series, in: session)
        try await wait("restoring SRT at its new position") { session.mediaTracks.selected(in: reordered) == reordered.options[0] }

        let fallback = try await play("missing", series: series, in: session)
        try await wait("temporary same-language fallback") { session.mediaTracks.selected(in: fallback) == fallback.options[0] }
        let movie = CGRect(x: 0, y: 0, width: 320, height: 132)
        session.subtitles.styled.resize(canvas: movie.size, video: movie.size)
        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        await session.player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        try await wait("rendering the PGS cue over the cropped video") { session.subtitles.styled.frame?.image != nil }
        let frame = try XCTUnwrap(session.subtitles.styled.frame)
        let canvas = frame.canvasRect(in: movie, visible: movie)
        XCTAssertEqual(canvas.width / frame.size.width, canvas.height / frame.size.height, accuracy: 0.0001)
        var custom = SubtitleStyle()
        custom.size = 6.25
        custom.place(at: CGPoint(x: 0.15, y: 1))
        let moved = frame.pgsImageRect(in: movie, visible: movie, style: custom)
        XCTAssertTrue(movie.contains(moved))
        XCTAssertEqual(moved.maxY, movie.maxY, accuracy: 0.001)
        XCTAssertEqual(moved.width / moved.height, frame.rect.width / frame.rect.height, accuracy: 0.001)
        XCTAssertTrue(movie.contains(canvas))
        XCTAssertEqual(canvas.height, movie.height, accuracy: 0.01)

        let secondShow = try await play("subtitles", series: other, in: session)
        session.chooseSubtitle(nil, in: secondShow.group)
        let back = try await play("subtitles", series: series, in: session)
        try await wait("returning to the original SRT preference") { session.mediaTracks.selected(in: back) == back.options[2] }
        let off = try await play("reordered", series: other, in: session)
        XCTAssertNil(session.mediaTracks.selected(in: off))
    }
}
