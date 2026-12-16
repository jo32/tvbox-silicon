import Foundation
import Testing
@testable import TVCore

/// Where AetherEngine can't run (below iOS / tvOS 17.4, an `AETHER=0` build, a framework that won't load) the app
/// offers Automatic, AVPlayer and mpv, and plays a saved AetherEngine choice in mpv (`Docs/aether-engine.md`).
struct PlayerEngineTests {
    @Test func theMenuOffersAetherEngineOnlyWhereItRuns() {
        #expect(PlayerEngine.offered(aetherRuns: true) == [.automatic, .avPlayer, .mpv, .aether])
        #expect(PlayerEngine.offered(aetherRuns: false) == [.automatic, .avPlayer, .mpv])
    }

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

    /// Dolby Vision 7 with a full enhancement layer plays in AetherEngine (both layers composed) when the engine is
    /// Automatic and Full Dolby Vision (FEL) is on (by default); a minimal layer, other profiles, a chosen engine, the
    /// switch off, or an AetherEngine that can't run or has failed keep the usual choice.
    @Test func automaticPlaysFullDolbyVisionInAetherEngine() {
        let fel = DolbyVisionSource(profile: 7, enhancement: 2), mel = DolbyVisionSource(profile: 7, enhancement: 1)
        #expect(fel.layer == "FEL" && fel.isFEL && mel.layer == "MEL" && !mel.isFEL)
        #expect(DolbyVisionSource(profile: 7, enhancement: 0).layer == nil && DolbyVisionSource(profile: 8, enhancement: 2).layer == nil)
        #expect(DolbyVisionFEL.playsInAether(fel, engine: .automatic, isOn: true, aetherRuns: true, failed: [], hardwareHEVC: true))
        #expect(!DolbyVisionFEL.playsInAether(mel, engine: .automatic, isOn: true, aetherRuns: true, failed: [], hardwareHEVC: true))
        #expect(!DolbyVisionFEL.playsInAether(nil, engine: .automatic, isOn: true, aetherRuns: true, failed: [], hardwareHEVC: true))
        #expect(!DolbyVisionFEL.playsInAether(DolbyVisionSource(profile: 8, enhancement: 2), engine: .automatic, isOn: true, aetherRuns: true, failed: [], hardwareHEVC: true))
        for engine in [PlayerEngine.avPlayer, .mpv, .aether] {
            #expect(!DolbyVisionFEL.playsInAether(fel, engine: engine, isOn: true, aetherRuns: true, failed: [], hardwareHEVC: true))
        }
        #expect(!DolbyVisionFEL.playsInAether(fel, engine: .automatic, isOn: false, aetherRuns: true, failed: [], hardwareHEVC: true))
        #expect(!DolbyVisionFEL.playsInAether(fel, engine: .automatic, isOn: true, aetherRuns: false, failed: [], hardwareHEVC: true))
        #expect(!DolbyVisionFEL.playsInAether(fel, engine: .automatic, isOn: true, aetherRuns: true, failed: [.aether], hardwareHEVC: true))
        // No HEVC hardware: AetherEngine would decode it in software, not compose it.
        #expect(!DolbyVisionFEL.playsInAether(fel, engine: .automatic, isOn: true, aetherRuns: true, failed: [], hardwareHEVC: false))
        let defaults = UserDefaults(suiteName: "player-engine-\(UUID().uuidString)")!
        #expect(DolbyVisionFEL.isOn(defaults))
        defaults.set(false, forKey: DolbyVisionFEL.key)
        #expect(!DolbyVisionFEL.isOn(defaults))
    }
}
