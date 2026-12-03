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
    private func lyric(_ content: String) throws -> MusicLyricLine {
        let xml = "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div>\(content)</div></body></tt>"
        return try XCTUnwrap(MusicLyrics.parse(xml, platform: .qq)?.lines.first)
    }

    private func render(_ drawing: MusicLyricDrawing, at time: Double) throws -> (CGImage, [UInt8]) {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(drawing.width), height: Int(ceil(drawing.height)),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: drawing.width, height: drawing.height))
        // Match Canvas's top-left origin before calling the production renderer.
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: 1, y: -1)
        drawing.draw(in: context, time: time, active: true, color: CGColor(gray: 1, alpha: 1), reduceMotion: true)
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (try XCTUnwrap(context.makeImage()), Array(UnsafeBufferPointer(start: bytes, count: context.bytesPerRow * context.height)))
    }

    private func brightness(_ bytes: [UInt8]) -> Int {
        stride(from: 0, to: bytes.count, by: 4).reduce(0) { $0 + Int(bytes[$1]) + Int(bytes[$1 + 1]) + Int(bytes[$1 + 2]) }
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
        for (name, image) in [("lyrics-before", before.0), ("lyrics-sweeping", middle.0), ("lyrics-complete", after.0)] {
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
        let drawing = MusicLyricDrawing(line: line, fontSize: 38, width: 600)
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

    func testTimedSyllablesInsideALigatureEachReceiveAHighlight() throws {
        let line = try lyric("<p begin=\"1s\" end=\"3s\"><span begin=\"1s\" end=\"2s\">f</span><span begin=\"2s\" end=\"3s\">i</span></p>")
        let drawing = MusicLyricDrawing(line: line, fontSize: 60, width: 200)
        let first = try render(drawing, at: 2)
        let second = try render(drawing, at: 3)
        XCTAssertLessThan(brightness(first.1), brightness(second.1))
        XCTAssertGreaterThan(brightness(first.1), brightness(try render(drawing, at: 1).1))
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
}
