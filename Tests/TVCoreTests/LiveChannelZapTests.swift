import Foundation
import Testing
@testable import TVCore

private func zapChannel(_ name: String) -> Channel {
    Channel(name: name, group: "央视", url: URL(string: "https://tv.example/\(name).m3u8")!)
}

private func replayed(_ channel: Channel) -> Channel {
    var copy = channel
    copy.replay = ProgrammeReplay(channelID: channel.id, title: "新闻联播", start: Date(timeIntervalSince1970: 1_700_000_000),
                                  end: Date(timeIntervalSince1970: 1_700_001_800))
    return copy
}

private let zapChannels = ["CCTV1", "CCTV2", "CCTV3"].map(zapChannel)
private let zapLineup = LiveLineup(title: "央视", channels: zapChannels)

/// #5044: up is the channel above in the list, down the one below.
@Test func liveZapUpAndDownAreTheNeighboursInTheList() {
    #expect(LiveChannelZap.Direction(up: true) == .previous && LiveChannelZap.Direction(up: false) == .next)
    #expect(LiveChannelZap.Direction.previous.back && !LiveChannelZap.Direction.next.back)
    #expect(LiveChannelZap.target(from: zapChannels[1], in: zapLineup, going: .previous)?.name == "CCTV1")
    #expect(LiveChannelZap.target(from: zapChannels[1], in: zapLineup, going: .next)?.name == "CCTV3")
}

/// #4538: the clicks go round the list, as the Previous and Next Channel buttons do (#1010).
@Test func liveZapGoesRoundFromTheEndToTheStart() {
    #expect(LiveChannelZap.target(from: zapChannels[0], in: zapLineup, going: .previous)?.name == "CCTV3")
    #expect(LiveChannelZap.target(from: zapChannels[2], in: zapLineup, going: .next)?.name == "CCTV1")
    // The same answer as the buttons' for every channel and way.
    for channel in zapChannels {
        for direction in [LiveChannelZap.Direction.previous, .next] {
            #expect(LiveChannelZap.target(from: channel, in: zapLineup, going: direction)?.id
                    == zapLineup.neighbor(of: channel, back: direction.back)?.id)
        }
    }
}

/// No list, a list of one, or a channel the list doesn't hold: nothing to switch to.
@Test func liveZapHasNoTargetWithoutAnotherChannel() {
    #expect(LiveChannelZap.target(from: zapChannels[0], in: nil, going: .next) == nil)
    let one = LiveLineup(title: "One", channels: [zapChannels[0]])
    #expect(LiveChannelZap.target(from: zapChannels[0], in: one, going: .next) == nil)
    #expect(LiveChannelZap.target(from: zapChannels[0], in: one, going: .previous) == nil)
    #expect(LiveChannelZap.target(from: zapChannel("Elsewhere"), in: zapLineup, going: .next) == nil)
    #expect(LiveChannelZap.target(from: zapChannels[0], in: LiveLineup(title: "Empty", channels: []), going: .next) == nil)
}

/// A programme replayed from the guide isn't switched from, and a replay in the list isn't switched to.
@Test func liveZapLeavesReplaysAlone() {
    #expect(LiveChannelZap.target(from: replayed(zapChannels[1]), in: zapLineup, going: .next) == nil)
    let mixed = LiveLineup(title: "Mixed", channels: [zapChannels[0], replayed(zapChannels[1])])
    #expect(LiveChannelZap.target(from: zapChannels[0], in: mixed, going: .next) == nil)
    #expect(!LiveChannelZap.offered(live: true, channel: replayed(zapChannels[1]), showsPicture: true, failed: false, lineup: zapLineup))
}

/// Offered only for a live channel whose picture has started, with another channel to go to.
@Test func liveZapIsOfferedOnlyOnceTheLivePictureShows() {
    let playing = zapChannels[1]
    #expect(LiveChannelZap.offered(live: true, channel: playing, showsPicture: true, failed: false, lineup: zapLineup))
    #expect(!LiveChannelZap.offered(live: false, channel: playing, showsPicture: true, failed: false, lineup: zapLineup))
    #expect(!LiveChannelZap.offered(live: true, channel: playing, showsPicture: false, failed: false, lineup: zapLineup))
    #expect(!LiveChannelZap.offered(live: true, channel: playing, showsPicture: true, failed: true, lineup: zapLineup))
    #expect(!LiveChannelZap.offered(live: true, channel: playing, showsPicture: true, failed: false, lineup: nil))
    #expect(!LiveChannelZap.offered(live: true, channel: playing, showsPicture: true, failed: false,
                                    lineup: LiveLineup(title: "One", channels: [playing])))
}

/// With the transport bar, a menu, the info panel or a sheet up, the click is AVKit's to move through them.
@Test func liveZapLeavesTheClickToAVKitWhileItsControlsShow() {
    #expect(LiveChannelZap.handles(offered: true, controlsShown: false, presenting: false))
    #expect(!LiveChannelZap.handles(offered: true, controlsShown: true, presenting: false))
    #expect(!LiveChannelZap.handles(offered: true, controlsShown: false, presenting: true))
    #expect(!LiveChannelZap.handles(offered: false, controlsShown: false, presenting: false))
}
