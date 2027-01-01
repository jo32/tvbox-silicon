import AVFoundation
import CoreImage
import TVCore
import XCTest
import SwiftUI
@testable import PlaybackHistoryQA

private final class FixedSubtitleFrameSource: StyledSubtitleSource {
    let frame: StyledSubtitleFrame
    init(_ frame: StyledSubtitleFrame) { self.frame = frame }
    func render(at time: Int64, size: CGSize, video: CGSize) -> StyledSubtitleFrame? { frame }
}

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

    /// Keep both legacy and secondary defaults exactly as they were, including an absent secondary key.
    private func isolatedSubtitleStyles(_ body: () throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let keys = SubtitleStyle.Slot.allCases.map(\.key)
        let saved = keys.map { defaults.object(forKey: $0) }
        for key in keys { defaults.removeObject(forKey: key) }
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
            NotificationCenter.default.post(name: SubtitleStyle.changed, object: nil)
        }
        try body()
    }

    private func extendedImage<Content: View>(_ content: Content) throws -> CGImage {
        let renderer = ImageRenderer(content: content)
        renderer.colorMode = .extendedLinear
        if #available(macOS 26, iOS 26, tvOS 26, *) { renderer.allowedDynamicRange = .high }
        return try XCTUnwrap(renderer.cgImage)
    }

    /// Components in an extended-linear floating point buffer; RGB above 1 is real HDR data, independent of the screen.
    private func linearPixels(in image: CGImage) throws -> [Float] {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        var rgba = [Float](repeating: 0, count: image.width * image.height * 4)
        let context = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])
        rgba.withUnsafeMutableBytes { bytes in
            context.render(CIImage(cgImage: image), toBitmap: bytes.baseAddress!, rowBytes: image.width * 4 * MemoryLayout<Float>.size,
                           bounds: CGRect(x: 0, y: 0, width: image.width, height: image.height), format: .RGBAf, colorSpace: space)
        }
        return rgba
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

    func testHDRSubtitleExportsExtendedLinearPixels() throws {
        var style = SubtitleStyle()
        style.edge = .none; style.customColor = .white; style.hdrEnabled = true; style.hdrBrightness = 3
        let image = try extendedImage(SubtitleLines(lines: ["HDR"], style: style, letters: 48).fixedSize().padding(4))
        let pixels = try linearPixels(in: image)
        XCTAssertGreaterThan(pixels.max() ?? 0, 1.01, "HDR mode must retain RGB components above SDR white in the float buffer")
        style.hdrEnabled = false
        let sdr = try extendedImage(SubtitleLines(lines: ["HDR"], style: style, letters: 48).fixedSize().padding(4))
        XCTAssertLessThanOrEqual(try linearPixels(in: sdr).max() ?? 0, 1.01)
        style.opacity = 0.35
        let translucent = try extendedImage(SubtitleLines(lines: ["HDR"], style: style, letters: 48).fixedSize().padding(4))
        let translucentPixels = try linearPixels(in: translucent)
        let alpha = stride(from: 3, to: translucentPixels.count, by: 4).map { translucentPixels[$0] }.max() ?? 0
        XCTAssertEqual(alpha, 0.35, accuracy: 0.02)
    }

    func testHDRAndFinalOpacityApplyToBitmapAndASSFrames() async throws {
        let image = try XCTUnwrap(ImageRenderer(content: Color.white.frame(width: 32, height: 16)).cgImage)
        let picture = CGRect(x: 0, y: 0, width: 128, height: 72)
        var style = SubtitleStyle()
        style.hdrEnabled = true; style.hdrBrightness = 3
        for fitsCanvas in [true, false] {
            let frame = StyledSubtitleFrame(image: image, rect: CGRect(x: 48, y: 48, width: 32, height: 16), size: picture.size, fitsCanvas: fitsCanvas)
            let styled = StyledSubtitles()
            styled.show(FixedSubtitleFrameSource(frame))
            styled.resize(canvas: picture.size, video: picture.size)
            styled.render(at: 0)
            try await wait("drawing the subtitle test frame") { styled.frame != nil }
            for opacity in [1.0, 0.35] {
                style.opacity = opacity
                let canvas = StyledSubtitleCanvas(styled: styled, picture: picture, visible: picture, style: style, video: picture.size)
                let rendered = try extendedImage(canvas.frame(width: picture.width, height: picture.height))
                let pixels = try linearPixels(in: rendered)
                let alpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }.max() ?? 0
                XCTAssertEqual(alpha, Float(opacity), accuracy: 0.02, "PGS/ASS final opacity must be applied once")
                if opacity == 1 { XCTAssertGreaterThan(pixels.max() ?? 0, 1.01, "Decoded subtitle pictures also need extended RGB") }
            }
        }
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

    #if os(iOS)
    /// Picture in Picture opens as the app leaves, and only on a layer that has a picture: with danmaku or drawn subtitles
    /// it must have one before `leave` returns (#8359, #8636).
    func testOverlayFeedHasAPictureAsTheAppLeaves() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let view = PlayerLayerUIView(frame: window.bounds)
        window.addSubview(view)
        window.isHidden = false
        defer { window.isHidden = true }
        let session = PlaybackSession()
        defer { session.stop() }
        view.playerLayer.player = session.player
        session.player.isMuted = true
        let clip = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "clip", withExtension: "mp4"))
        session.start(Channel(name: "clip", url: clip))
        try await wait("showing the video") { view.playerLayer.isReadyForDisplay && session.player.currentTime().seconds > 1 }
        let feed = OverlayPictureInPictureFeed(session: session)
        view.overlayLayer = feed.displayLayer
        XCTAssertFalse(feed.hasPicture)
        feed.leave(showing: view.playerLayer)
        XCTAssertTrue(feed.hasPicture)
        // The video's own frames follow the first one.
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(feed.hasPicture)
        XCTAssertNotEqual(feed.displayLayer.sampleBufferRenderer.status, .failed)
        feed.didStop()
        XCTAssertFalse(feed.hasPicture)
    }
    #endif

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
        try isolatedSubtitleStyles {
            SubtitleStyle().save()
            let main = SubtitleCues(), second = SubtitleCues(slot: .secondary)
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
            var customSecond = second.style
            customSecond.size = 4; customSecond.opacity = 0.4; customSecond.place(at: CGPoint(x: 0.75, y: 0.2))
            customSecond.save(for: .secondary)
            XCTAssertEqual(second.style, customSecond)
            XCTAssertEqual(main.style, SubtitleStyle())
            top.save()
            XCTAssertEqual(main.style, top)
            XCTAssertEqual(second.style, customSecond)
        }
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
        // The choice follows to another title (#4168): the same track found again there, never the old file's.
        _ = try await play("reordered", series: UUID().uuidString, in: session)
        let moved = try XCTUnwrap(session.secondarySubtitleTracks.first { $0.name == secondary.name })
        XCTAssertNotEqual(moved.id, secondary.id)
        try await wait("the secondary subtitle chosen again in the new file") { session.secondarySubtitleTrack == moved.id }
    }

    /// AVPlayer settles its own pick once the item is ready and posts no notification: what is drawn follows it (#11598).
    func testBitmapTrackDrawnIsTheOneThePlayerSettledOn() async throws {
        let session = PlaybackSession()
        defer { session.stop() }
        let group = try await play("missing", series: UUID().uuidString, in: session)
        try await wait("the item getting ready") { session.player.currentItem?.status == .readyToPlay }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(session.subtitles.styled.trackName != nil, session.mediaTracks.selected(in: group) != nil)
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
