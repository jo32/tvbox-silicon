import Foundation
import Testing
@testable import TVCore

/// The colorizer's page sizing and model-file check: the network takes a 768 px long side padded to a
/// multiple of 32, and a download is only kept when its SHA-256 is the pinned one.
@Suite struct MangaColorizerTests {
    @Test func smallPageSizing() {
        // A tall page: the long side lands on 768, both sides pad up to a multiple of 32.
        let tall = MangaColorizer.smallSize(width: 1125, height: 1600)
        #expect(tall.width == 540)
        #expect(tall.height == 768)
        #expect(tall.paddedWidth == 544)
        #expect(tall.paddedHeight == 768)
        // A page already smaller than 768 is never grown, only padded.
        let small = MangaColorizer.smallSize(width: 600, height: 800)
        #expect(small.width == 576)
        #expect(small.height == 768)
        let tiny = MangaColorizer.smallSize(width: 100, height: 50)
        #expect(tiny.width == 100)
        #expect(tiny.height == 50)
        #expect(tiny.paddedWidth == 128)
        #expect(tiny.paddedHeight == 64)
    }

    @Test func modelDigest() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "colorizer-digest-\(UUID().uuidString)")
        try Data("yingxia".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try MangaColorizeModel.sha256(of: file) ==
                "212f5eafe65d214353222eb687c1ffe4df80bd85dacbf12c6140b6bc13b6887b")
        // The pinned model is the fp16 graph upstream, whole.
        #expect(MangaColorizer.size == 66_146_262)
        #expect(MangaColorizer.sha256.count == 64)
    }
}
