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

    /// mpv or AetherEngine picked also plays the MP4s and HLS streams AVPlayer opens itself (#7119), until the engines
    /// it falls back to failed on the video; Automatic and AVPlayer leave them with AVPlayer.
    @Test func aPickedEngineAlsoPlaysWhatAVPlayerOpensItself() {
        #expect(PlayerEngine.mpv.readsDirectly(failed: []))
        #expect(!PlayerEngine.mpv.readsDirectly(failed: [.mpv]))
        #expect(PlayerEngine.aether.readsDirectly(failed: []))
        #expect(PlayerEngine.aether.readsDirectly(failed: [.aether]))
        #expect(!PlayerEngine.aether.readsDirectly(failed: [.aether, .mpv]))
        #expect(!PlayerEngine.automatic.readsDirectly(failed: []))
        #expect(!PlayerEngine.avPlayer.readsDirectly(failed: []))
        // AetherEngine where it can't run applies as mpv; below tvOS 17.4 as Automatic, which leaves them alone.
        #expect(PlayerEngine.aether.applying(aetherRuns: false).readsDirectly(failed: []))
        #expect(!PlayerEngine.aether.applying(aetherRuns: false, mpvStandsIn: false).readsDirectly(failed: []))
    }

    /// #9746: TrueHD Atmos and DTS:X keep their heights in AetherEngine, once the switch is on.
    @Test func automaticPlaysLosslessObjectsInAetherEngineWhenAsked() {
        func plays(_ objects: Bool = true, engine: PlayerEngine = .automatic, isOn: Bool = true, runs: Bool = true, converts: Bool = false,
                   failed: Set<PlayerEngine> = [], system: Bool = true, hardware: Bool = true) -> Bool {
            ObjectAudio.playsInAether(objects, engine: engine, isOn: isOn, aetherRuns: runs, convertsPicture: converts, failed: failed,
                                      systemPlaysIt: system, hardwareHEVC: hardware)
        }
        #expect(plays())
        #expect(!plays(false) && !plays(isOn: false) && !plays(runs: false) && !plays(converts: true))
        #expect(!plays(failed: [.aether]) && !plays(system: false) && !plays(hardware: false))
        for engine in [PlayerEngine.avPlayer, .mpv, .aether] { #expect(!plays(engine: engine)) }
        let defaults = UserDefaults(suiteName: "object-audio-\(UUID().uuidString)")!
        #expect(!ObjectAudio.isOn(defaults))
        defaults.set(true, forKey: ObjectAudio.key)
        #expect(ObjectAudio.isOn(defaults))
        func objects(_ codec: String, _ profile: Int) -> Bool {
            RemuxPlan.Stream(index: 1, kind: .audio, codec: codec, profile: profile, channels: 8).hasLosslessObjects
        }
        #expect(objects("truehd", 30) && objects("dts", 61) && objects("dts", 62))
        #expect(!objects("truehd", -99) && !objects("dts", 60) && !objects("eac3", 30))
    }

    /// Binaural sound is for headphones alone, and not those the system plays Spatial Audio on.
    @Test func headphoneSurroundFitsOnlyPlainHeadphones() {
        func fits(_ outputs: (String, Bool)...) -> Bool { HeadphoneSurround.fits(outputs.map { .init(port: $0.0, spatial: $0.1) }) }
        #expect(fits(("Headphones", false)) && fits(("BluetoothA2DPOutput", false)) && fits(("USBAudio", false)))
        #expect(!fits(("BluetoothA2DPOutput", true)) && !fits())
        for port in ["Speaker", "HDMIOutput", "AirPlay", "CarAudio"] { #expect(!fits((port, false))) }
        #expect(!fits(("Headphones", false), ("AirPlay", false)))
        #expect(HeadphoneSurround.isAppleBluetooth(modelUID: "2014 4c") && HeadphoneSurround.isAppleBluetooth(modelUID: "200E 004C"))
        for model in [nil, "", "Speaker", "iPhone Mic", "ce6 54c", "4c"] { #expect(!HeadphoneSurround.isAppleBluetooth(modelUID: model)) }
        let defaults = UserDefaults(suiteName: "headphone-surround-\(UUID().uuidString)")!
        #expect(!HeadphoneSurround.isOn(defaults))
        defaults.set(true, forKey: HeadphoneSurround.key)
        #expect(HeadphoneSurround.isOn(defaults))
    }

    /// Dolby Vision 5 has no picture mpv can show in its colours, nor AetherEngine when the container leaves it out
    /// (#10113): green and purple. Those stay with AVPlayer.
    @Test func dolbyVision5StaysWithAnEngineThatShowsItsColors() {
        let declared = DolbyVisionSource(profile: 5, enhancement: 0), bare = DolbyVisionSource(profile: 5, enhancement: 0, isDeclared: false)
        #expect([PlayerEngine.avPlayer, .mpv, .aether].map(declared.showsColors) == [true, false, true])
        #expect([PlayerEngine.avPlayer, .mpv, .aether].map(bare.showsColors) == [true, false, false])
        #expect(DolbyVisionSource(profile: 8, enhancement: 0, isDeclared: false).showsColors(in: .mpv))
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
        // A Dolby Vision 7 MP4 that AVPlayer reads by itself is repackaged, so its layer is read, where AetherEngine could
        // compose it: also when AetherEngine is chosen as the engine, which otherwise plays only what is repackaged.
        #expect(DolbyVisionFEL.readsLayer(engine: .automatic, isOn: true, aetherRuns: true, failed: [], hardwareHEVC: true))
        #expect(DolbyVisionFEL.readsLayer(engine: .aether, isOn: true, aetherRuns: true, failed: [], hardwareHEVC: true))
        #expect(!DolbyVisionFEL.readsLayer(engine: .avPlayer, isOn: true, aetherRuns: true, failed: [], hardwareHEVC: true))
        #expect(!DolbyVisionFEL.readsLayer(engine: .automatic, isOn: false, aetherRuns: true, failed: [], hardwareHEVC: true))
        #expect(!DolbyVisionFEL.readsLayer(engine: .automatic, isOn: true, aetherRuns: true, failed: [.aether], hardwareHEVC: true))
        #expect(!DolbyVisionFEL.readsLayer(engine: .automatic, isOn: true, aetherRuns: true, failed: [], hardwareHEVC: false))
        // A configuration box's profile: dvcC of profile 7 (level 6, RPU, EL, BL, compatibility 6), and of 8.1.
        #expect(DolbyVisionSource.profile(record: Data([1, 0, 0x0E, 0x37, 0x60])) == 7)
        #expect(DolbyVisionSource.profile(record: Data([1, 0, 0x10, 0x35, 0x10])) == 8)
        #expect(DolbyVisionSource.profile(record: Data([1, 0])) == nil)
        let defaults = UserDefaults(suiteName: "player-engine-\(UUID().uuidString)")!
        #expect(DolbyVisionFEL.isOn(defaults))
        defaults.set(false, forKey: DolbyVisionFEL.key)
        #expect(!DolbyVisionFEL.isOn(defaults))
    }

    /// AV1 the system player can't show (no AV1 hardware) plays in AetherEngine for this playback, with Automatic or
    /// AVPlayer picked (#8060); mpv decodes it itself, and AetherEngine picked plays it there anyway.
    @Test func av1TheSystemPlayerCantShowPlaysInAetherEngine() {
        #expect(AV1Playback.refused(["av01"]) && AV1Playback.refused(["dav1"]) && AV1Playback.refused(["av01", "av01"]))
        #expect(!AV1Playback.refused([]) && !AV1Playback.refused(["hev1"]) && !AV1Playback.refused(["av01", "vp09"]))
        for engine in [PlayerEngine.automatic, .avPlayer] {
            #expect(AV1Playback.playsInAether(unplayable: true, engine: engine, aetherRuns: true, failed: []))
            #expect(AV1Playback.playsInAether(unplayable: true, engine: engine, aetherRuns: true, failed: [.mpv]))
            #expect(!AV1Playback.playsInAether(unplayable: false, engine: engine, aetherRuns: true, failed: []))
            // Where AetherEngine can't run, or once it failed on the video, it plays as before.
            #expect(!AV1Playback.playsInAether(unplayable: true, engine: engine, aetherRuns: false, failed: []))
            #expect(!AV1Playback.playsInAether(unplayable: true, engine: engine, aetherRuns: true, failed: [.aether]))
        }
        for engine in [PlayerEngine.mpv, .aether] {
            #expect(!AV1Playback.playsInAether(unplayable: true, engine: engine, aetherRuns: true, failed: []))
        }
        // The repackager converts AV1 only where the device has no AV1 hardware (or the picture is beyond it).
        typealias Stream = RemuxPlan.Stream
        let av1 = Stream(index: 0, kind: .video, codec: "av1", width: 1920, height: 1080)
        #expect(RemuxPlan.videoTrack(av1, device: .init(hevc: true, av1: false)).convertsAV1)
        #expect(!RemuxPlan.videoTrack(av1, device: .init(hevc: true, av1: true)).convertsAV1)
        #expect(RemuxPlan.videoTrack(Stream(index: 0, kind: .video, codec: "av1", width: 1920, height: 1080, bitDepth: 12),
                                     device: .init(hevc: true, av1: true)).convertsAV1)
        #expect(!RemuxPlan.videoTrack(Stream(index: 0, kind: .video, codec: "vp9", width: 1920, height: 1080),
                                      device: .init(hevc: true, av1: false)).convertsAV1)
    }
}

// AetherEngine's log on an iPhone 13 whose decoder fails on two-layer Dolby Vision (#7611, #7621).
@Test func aHundredFailedPicturesMeanTheDecoderCannotKeepUp() {
    let line = { (count: Int) in "[HardwareVideoDecoder] decode callback error -12909 at pts=25.150 (dropped=false, \(count) this session)" }
    #expect(!DolbyVisionFEL.decoderFails(line(1)))
    #expect(DolbyVisionFEL.decoderFails(line(100)))
    #expect(DolbyVisionFEL.decoderFails(line(1000)))
    #expect(!DolbyVisionFEL.decoderFails("[AetherEngine] DV P7 dual-layer route: taken (el_type=FEL, 3840x2160@23.976, budget 80%)"))
}
