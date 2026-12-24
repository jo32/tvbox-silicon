import Testing
@testable import TVCore

@Test func remuxPlanMasterBandwidthDoesNotOverflowForLargeFileMetadata() throws {
    // Only stream metadata and playlist text: no real media or remux operation.
    let picture = RemuxPlan.Stream(index: 0, kind: .video, codec: "h264", width: 1920, height: 1080)
    let huge = try #require(RemuxPlan.make(streams: [picture], keyframes: [], start: 0, duration: 1_000_000,
                                           size: Int64.max, device: .init()))
    let playlist = huge.masterPlaylist(codecs: [:])
    #expect(playlist.contains("BANDWIDTH=\(Int.max),AVERAGE-BANDWIDTH=\(Int.max),"))

    let ordinary = try #require(RemuxPlan.make(streams: [picture], keyframes: [], start: 0, duration: 12_000_000,
                                               size: 9_000_000, device: .init()))
    #expect(ordinary.masterPlaylist(codecs: [:]).contains("BANDWIDTH=9000000,AVERAGE-BANDWIDTH=6000000,"))
}

@Test func remuxPlanMasterBandwidthDoesNotOverflowWhenAddingStreamRates() {
    let picture = RemuxPlan.Track(stream: .init(index: 0, kind: .video, codec: "h264", width: 1920, height: 1080,
                                                bitRate: Int64.max))
    let sound = RemuxPlan.Track(stream: .init(index: 1, kind: .audio, codec: "aac", channels: 2, bitRate: Int64.max))
    let copied = RemuxPlan(tracks: [picture, sound], bounds: [0, 1_000_000], size: 0)
    #expect(copied.masterPlaylist(codecs: [:]).contains("BANDWIDTH=\(Int.max),AVERAGE-BANDWIDTH=\(Int.max),"))

    // Converted picture plus a malformed copied audio bitrate used to overflow the Int sum as well.
    var convertedPicture = picture
    convertedPicture.mode = .h264
    convertedPicture.bitRate = 1_500_000
    let converted = RemuxPlan(tracks: [convertedPicture, sound], bounds: [0, 1_000_000], size: 0)
    #expect(converted.masterPlaylist(codecs: [:]).contains("BANDWIDTH=\(Int.max),AVERAGE-BANDWIDTH=\(Int.max),"))
}
