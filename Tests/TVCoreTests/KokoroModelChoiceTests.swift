import Testing
@testable import TVCore

/// Which parts of the Kokoro voice a device downloads, and which engine reads the next sentence.
@Suite struct KokoroModelChoiceTests {
    @Test func iPhoneAndIPadWithTheGPUModelAlsoGetTheCPUModelAfterIt() {
        #expect(KokoroModel.parts(gpu: true, background: true) == ["kokoro-zh-v1_1-mlx", "kokoro-zh-v1_1"])
    }

    @Test func theMacWithTheGPUModelGetsOnlyThat() {
        #expect(KokoroModel.parts(gpu: true, background: false) == ["kokoro-zh-v1_1-mlx"])
    }

    @Test func devicesWithoutTheGPUModelGetOnlyTheCPUModel() {
        #expect(KokoroModel.parts(gpu: false, background: false) == ["kokoro-zh-v1_1"])
        #expect(KokoroModel.parts(gpu: false, background: true) == ["kokoro-zh-v1_1"])
    }

    @Test func thisDevicesListStartsWithItsMainModel() {
        #expect(KokoroModel.modelIDs.first == KokoroModel.modelID)
        #if os(macOS)
        #expect(!KokoroModel.keepsBackgroundModel)
        #expect(KokoroModel.modelIDs.count == 1)
        #endif
    }

    @Test func onlyDevicesWithSixGigabytesKeepTheBackgroundModel() {
        let gigabyte: UInt64 = 1 << 30
        #expect(KokoroModel.keepsBackgroundModel(gpu: true, memory: 5_900 * gigabyte / 1000))  // 6 GB reports a little less
        #expect(KokoroModel.keepsBackgroundModel(gpu: true, memory: 8 * gigabyte))
        #expect(!KokoroModel.keepsBackgroundModel(gpu: true, memory: 3_800 * gigabyte / 1000))  // 4 GB
        #expect(!KokoroModel.keepsBackgroundModel(gpu: false, memory: 8 * gigabyte))
    }

    @Test func inFrontTheGPUReads() {
        #expect(Kokoro.engine(gpuModel: true, gpuAllowed: true, backgroundModel: true) == .gpu)
        #expect(Kokoro.engine(gpuModel: true, gpuAllowed: true, backgroundModel: false) == .gpu)
    }

    @Test func inTheBackgroundTheCPUModelReadsWhenItIsHere() {
        #expect(Kokoro.engine(gpuModel: true, gpuAllowed: false, backgroundModel: true) == .cpu)
    }

    @Test func inTheBackgroundWithoutTheCPUModelTheSystemVoiceStandsIn() {
        #expect(Kokoro.engine(gpuModel: true, gpuAllowed: false, backgroundModel: false) == .none)
    }

    @Test func devicesWithoutTheGPUModelAlwaysReadOnTheCPU() {
        for allowed in [true, false] {
            for background in [true, false] {
                #expect(Kokoro.engine(gpuModel: false, gpuAllowed: allowed, backgroundModel: background) == .cpu)
            }
        }
    }
}
