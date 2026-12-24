import Foundation
import Testing
@testable import TVCore

@Test func flvRunStartsWithItsOwnClockAfterConfigurationDiscontinuity() throws {
    typealias Tag = FLVTagReader.Tag
    let videoConfig = Data([0x17, 0x00, 0, 0, 0, 1, 2, 3])
    let audioConfig = Data([0xAF, 0x00, 0x12, 0x10])
    func video(_ time: UInt32, key: Bool) -> Tag {
        Tag(type: 9, time: time, body: Data([key ? 0x17 : 0x27, 0x01, 0, 0, 0, 9]))
    }

    // Some reconnects begin with a video or audio configuration on the new clock before any picture.
    for config in [Tag(type: 9, time: 0, body: videoConfig), Tag(type: 8, time: 0, body: audioConfig)] {
        var segmenter = FLVSegmenter()
        let firstConfig = segmenter.add(Tag(type: 9, time: 100_000, body: videoConfig))
        let firstKey = segmenter.add(video(100_000, key: true))
        let firstFrame = segmenter.add(video(101_000, key: false))
        #expect(firstConfig == nil && firstKey == nil && firstFrame == nil)
        let cut = segmenter.add(config)
        let previous = try #require(cut)
        #expect(previous.start == 100_000)
        #expect(previous.duration == 1)
        #expect(!previous.discontinuity)

        let newKey = segmenter.add(video(100, key: true))
        #expect(newKey == nil)
        // The old 101-second timestamp must not cause a second false jump or an inflated segment.
        let newFrame = segmenter.add(video(140, key: false))
        #expect(newFrame == nil)
        let nextCut = segmenter.add(video(2100, key: true))
        let next = try #require(nextCut)
        #expect(next.start == 100)
        #expect(next.duration == 2)
        #expect(next.discontinuity)

        var reader = FLVTagReader()
        let tags = try reader.append(next.file)
        #expect(tags.filter { $0.type == 9 && !FLVSegmenter.isVideoConfig($0.body) }.map(\.time) == [100, 140])
    }
}
