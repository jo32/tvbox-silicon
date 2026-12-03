#if os(iOS)
import AVFoundation
import Speech
import SwiftUI
import TVCore

/// Speaking to the assistant (#3932): the composer's microphone listens and writes what it hears into the message as
/// it goes, in the app's language; a second tap, or a pause in speaking, stops it, and the message waits to be sent
/// or corrected. Speech is recognized on the device when it can be, else by Apple's speech service.
/// iPhone and iPad only: Apple TV's remote already dictates into the keyboard, and on the Mac the system's dictation
/// works in the field (the Mac app isn't signed for the microphone).
@MainActor @Observable final class AssistantDictation {
    enum State: Equatable { case idle, starting, listening }
    private(set) var state: State = .idle
    /// Why listening didn't start or stopped early, for a line under the field; nil when all is well.
    var failure: String?

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var quiet: Task<Void, Never>?
    @ObservationIgnored private var restoredSession: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?
    /// Counts the times listening started, so a late answer from an earlier time is dropped.
    @ObservationIgnored private var round = 0
    /// Something was heard since listening started.
    @ObservationIgnored private var heard = false

    /// Starts listening, or stops it. `draft` is what the message holds now; `write` gets it with what was heard after it.
    func toggle(draft: String, write: @escaping @MainActor (String) -> Void) {
        if state == .idle { Task { await start(draft: draft, write: write) } } else { stop() }
    }

    private func start(draft: String, write: @escaping @MainActor (String) -> Void) async {
        failure = nil
        state = .starting
        round += 1
        let mine = round
        guard await Self.permitted() else {
            if round == mine { state = .idle; failure = L10n.text("Allow Yingxia to use the microphone and speech recognition in Settings to speak to the assistant.") }
            return
        }
        guard round == mine, state == .starting else { return }
        let identifier = SpeechLanguage.identifier(appLanguage: Bundle.main.preferredLocalizations.first ?? "en", current: Locale.current.identifier,
                                                   supported: SFSpeechRecognizer.supportedLocales().map { $0.identifier })
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: identifier)) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            state = .idle; failure = L10n.text("Speech recognition isn't available right now. Try again later.")
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        let engine = AVAudioEngine()
        do {
            let session = AVAudioSession.sharedInstance()
            restoredSession = (session.category, session.mode, session.categoryOptions)
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw AssistantDictationError.noMicrophone }
            input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.feeding(request))
            engine.prepare()
            try engine.start()
        } catch {
            Diagnostics.shared.record(.warning, "assistant", "dictation failed to start \(String(describing: error).prefix(120))")
            engine.inputNode.removeTap(onBus: 0)
            restoreSession()
            state = .idle; failure = L10n.text("The microphone couldn't start. Try again.")
            return
        }
        self.engine = engine; self.request = request
        state = .listening
        heard = false
        let lead = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        task = recognizer.recognitionTask(with: request, resultHandler: Self.answers { [weak self] text, final, failed in
            guard let self, self.round == mine, self.state != .idle else { return }
            if let text, !text.isEmpty {
                self.heard = true
                write(SpeechLanguage.joined(lead, text))
                self.waitForQuiet(mine, heard: true)
            }
            if failed, !self.heard { self.failure = L10n.text("Speech recognition isn't available right now. Try again later.") }
            if final || failed { self.stop() }
        })
        waitForQuiet(mine, heard: false)
        Diagnostics.shared.record(.info, "assistant", "dictation started onDevice=\(request.requiresOnDeviceRecognition)")
    }

    /// Stops listening; what was heard stays in the message.
    func stop() {
        guard state != .idle else { return }
        round += 1
        quiet?.cancel(); quiet = nil
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.finish()
        engine = nil; request = nil; task = nil
        restoreSession()
        state = .idle
    }

    /// Stops after a pause: 2.5 seconds once something was heard, 8 seconds of silence before anything was.
    private func waitForQuiet(_ mine: Int, heard: Bool) {
        quiet?.cancel()
        quiet = Task { [weak self] in
            try? await Task.sleep(for: .seconds(heard ? 2.5 : 8))
            guard !Task.isCancelled, let self, self.round == mine else { return }
            self.stop()
        }
    }

    private func restoreSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        if let restoredSession { try? session.setCategory(restoredSession.category, mode: restoredSession.mode, options: restoredSession.options) }
        restoredSession = nil
    }

    private static func permitted() async -> Bool {
        let speech = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    /// The microphone's buffers to the recognizer. Made outside the main actor: the audio thread calls it.
    nonisolated private static func feeding(_ request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        nonisolated(unsafe) let request = request
        return { buffer, _ in request.append(buffer) }
    }

    /// The recognizer's answers, handed to `handle` on the main actor: the best text so far, whether it is final, and
    /// whether recognition failed.
    nonisolated private static func answers(_ handle: @escaping @MainActor (String?, Bool, Bool) -> Void) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in handle(text, final, failed) }
        }
    }
}

private enum AssistantDictationError: Error { case noMicrophone }
#endif
