import CoreGraphics
import Foundation
import Testing
import TVMedia
@testable import TVCore

struct BitmapSubtitleTimeBoundsTests {
    private let canvas = CGSize(width: 100, height: 100)

    private func picture() -> BitmapSubtitleTrack.Picture {
        BitmapSubtitleTrack.Picture(rect: CGRect(x: 0, y: 0, width: 1, height: 1), pixels: Data([0, 0, 0, 255]))
    }

    @Test func cueNearMaximumTimeEndsWithoutOverflow() {
        let track = BitmapSubtitleTrack(name: "Fixture", videoSize: canvas)
        let first = Int64.max - 5_000_000
        let second = Int64.max - 1_000_000
        track.add(.init(start: first, end: nil, canvas: canvas, pictures: [picture()]))
        track.add(.init(start: second, end: nil, canvas: canvas, pictures: [picture()]))
        #expect(track.cues(at: first + 1).map(\.start) == [first])
        #expect(track.cues(at: second).map(\.start) == [second])
        #expect(track.cues(at: Int64.max - 1).map(\.start) == [second])
        #expect(track.cues(at: Int64.max).isEmpty)
    }

    @Test func extremeTimeDifferencesDoNotOverflowCacheEviction() {
        let image = picture()
        let budget = image.packed.count + 64
        let track = BitmapSubtitleTrack(name: "Fixture", videoSize: canvas, budget: budget)
        track.add(.init(start: Int64.min, end: nil, canvas: canvas, pictures: [image]))
        _ = track.cues(at: Int64.max)
        track.add(.init(start: Int64.max - 1, end: nil, canvas: canvas, pictures: [image]))
        #expect(track.count == 1)
        #expect(track.cues(at: Int64.max - 1).map(\.start) == [Int64.max - 1])
        _ = track.cues(at: Int64.min)
        track.add(.init(start: Int64.min, end: nil, canvas: canvas, pictures: [image]))
        #expect(track.count == 1)
        #expect(track.cues(at: Int64.min).map(\.start) == [Int64.min])
    }

    @Test func decodedCueWithUnrepresentableClockOffsetIsIgnored() {
        let track = BitmapSubtitleTrack(name: "Fixture", videoSize: canvas)
        var packet = TVMBitmapSubtitle()
        packet.start = Int64.min
        packet.end = -1
        track.add(packet, offset: 1)
        #expect(track.count == 0)
        packet.start = 1
        packet.end = Int64.max
        track.add(packet, offset: -1)
        #expect(track.count == 0)
        packet.start = 20
        packet.end = -1
        track.add(packet, offset: 10)
        #expect(track.count == 1)
    }
}
