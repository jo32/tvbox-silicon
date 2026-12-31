import Foundation
import Testing
@testable import TVCore

/// Where AetherEngine can't run (below iOS / tvOS 17.4, an `AETHER=0` build, a framework that won't load) the app
/// offers Automatic, AVPlayer and mpv, and plays a saved AetherEngine choice in mpv (`Docs/aether-engine.md`).
struct PlayerEngineTests {
    @Test func aSavedAetherEngineChoicePlaysInMPVWhereItCantRun() {
        #expect(PlayerEngine.aether.applying(aetherRuns: false) == .mpv)
        #expect(PlayerEngine.aether.applying(aetherRuns: true) == .aether)
        for engine in [PlayerEngine.automatic, .avPlayer, .mpv] {
            #expect(engine.applying(aetherRuns: false) == engine)
            #expect(engine.applying(aetherRuns: true) == engine)
            #expect(engine.applying(aetherRuns: false, mpvStandsIn: false) == engine)
        }
    }

    /// Apple TVs below tvOS 17.4 keep today's behaviour: a saved AetherEngine choice counts as Automatic there.
    @Test func belowTVOS174ASavedAetherEngineChoiceStaysAutomatic() {
        #expect(PlayerEngine.aether.applying(aetherRuns: false, mpvStandsIn: false) == .automatic)
        #expect(PlayerEngine.aether.applying(aetherRuns: true, mpvStandsIn: false) == .aether)
        // Automatic plays in mpv only a file AVPlayer can only show converted, and never in AetherEngine.
        #expect(PlayerEngine.aether.applying(aetherRuns: false, mpvStandsIn: false).engine(after: []) == .mpv)
    }

    /// AetherEngine falls back to mpv first, and only then to AVPlayer (nil).
    @Test func aFailedEngineFallsBackToMPVThenAVPlayer() {
        #expect(PlayerEngine.aether.engine(after: []) == .aether)
        #expect(PlayerEngine.aether.engine(after: [.aether]) == .mpv)
        #expect(PlayerEngine.aether.engine(after: [.aether, .mpv]) == nil)
        #expect(PlayerEngine.mpv.engine(after: []) == .mpv)
        #expect(PlayerEngine.mpv.engine(after: [.mpv]) == nil)
        #expect(PlayerEngine.automatic.engine(after: []) == .mpv)
        #expect(PlayerEngine.automatic.engine(after: [.mpv]) == nil)
        #expect(PlayerEngine.avPlayer.engine(after: []) == nil)
        // AetherEngine failed to load: the choice now applies as mpv, which still plays the file.
        #expect(PlayerEngine.aether.applying(aetherRuns: false).engine(after: [.aether]) == .mpv)
    }

    /// Dolby Vision 5 has no picture mpv can show in its colours, nor AetherEngine when the container leaves it out
    /// (#10113): green and purple. Those stay with AVPlayer.
    @Test func dolbyVision5StaysWithAnEngineThatShowsItsColors() {
        let declared = DolbyVisionSource(profile: 5, enhancement: 0), bare = DolbyVisionSource(profile: 5, enhancement: 0, isDeclared: false)
        #expect([PlayerEngine.avPlayer, .mpv, .aether].map(declared.showsColors) == [true, false, true])
        #expect([PlayerEngine.avPlayer, .mpv, .aether].map(bare.showsColors) == [true, false, false])
        #expect(DolbyVisionSource(profile: 8, enhancement: 0, isDeclared: false).showsColors(in: .mpv))
    }

}
