import Testing
@testable import TVCore

#if canImport(KokoroMLX) && canImport(SherpaOnnxC) && arch(arm64)
/// Read Aloud's GPU voice must never stop the app on an MLX error. MLX's default error handler calls `fatalError`; on
/// 12-12 a phone reloading the voice in the background (iOS refuses GPU work there) stopped that way. Every MLX call
/// now runs in `KokoroMLXModel.run`, which throws instead. Only the CPU here: `swift test` has no Metal shaders
/// (`TVBoxProbe --tts-mlx-errors` checks the GPU in an xcodebuild build).
@Suite struct KokoroGPUVoiceTests {
    @Test func anMLXErrorIsThrownNotFatal() {
        #expect(throws: (any Error).self) { try KokoroGPUVoice.failingMLXCall(gpu: false) }
    }
}
#endif
