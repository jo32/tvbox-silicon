import AVFoundation
import Foundation
import Testing
@testable import TVCore

/// A second of video whose sound AVPlayer can't decode (#1774, #2119), made with FFmpeg: `sound-dts.mp4` has DTS, which
/// AVFoundation doesn't list; `sound-truehd-aac.mp4` a TrueHD and an AAC track in one group, the TrueHD one the
/// default; `sound-truehd-aac-ungrouped.mp4` the same two enabled and in no group; `sound-none.mp4` no sound.
@MainActor struct PlayableSoundTests {
    private func fixture(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: "mp4", subdirectory: "Fixtures"))
    }

    @Test func onlyTracksThatDecodePlayInPlaceOfOnesThatDont() {
        #expect(PlayableSound.replacement(playing: [true, false], decodes: [false, true]) == 1)
        #expect(PlayableSound.replacement(playing: [false, false], decodes: [false, true]) == 1)
        // One that decodes plays already, or none decodes: left as it is.
        #expect(PlayableSound.replacement(playing: [true, true], decodes: [false, true]) == nil)
        #expect(PlayableSound.replacement(playing: [false, true], decodes: [false, true]) == nil)
        #expect(PlayableSound.replacement(playing: [true], decodes: [false]) == nil)
        #expect(PlayableSound.replacement(playing: [], decodes: []) == nil)
    }

    @Test func theRepackagerFindsSoundAVFoundationLeftOut() async throws {
        let dts = try await Remux.open(try Remux.fileSource(try fixture("sound-dts")))
        defer { Remux.stop(dts) }
        #expect(Remux.hasSound(dts))
        let silent = try await Remux.open(try Remux.fileSource(try fixture("sound-none")))
        defer { Remux.stop(silent) }
        #expect(!Remux.hasSound(silent))
    }

}
