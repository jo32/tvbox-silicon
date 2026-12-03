import CoreGraphics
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
}
