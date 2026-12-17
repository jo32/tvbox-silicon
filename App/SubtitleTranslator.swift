import SwiftUI
import TVCore
#if canImport(Translation) && !os(tvOS)
import Translation
#endif

extension View {
    /// Hosts the device's subtitle translation (`OnDeviceSubtitleTranslator`) while the player is up: Apple's
    /// Translation only translates inside a view, and it asks there to download a language the first time. Nothing
    /// runs until a translated subtitle is chosen.
    /// `active` false holds no session: a video page hosts one only while its title and synopsis are translated.
    @ViewBuilder func subtitleTranslation(active: Bool = true) -> some View {
        #if canImport(Translation) && !os(tvOS)
        if #available(iOS 18.0, macOS 15.0, *) { modifier(SubtitleTranslationHost(active: active)) } else { self }
        #else
        self
        #endif
    }
}

enum SubtitleTranslationSetup {
    /// Gives the repackager the device's translator where Apple's Translation runs (iOS 18 and macOS 15 on; not on
    /// Apple TV), into the language the app is shown in.
    static func install() {
        #if canImport(Translation) && !os(tvOS)
        if #available(iOS 18.0, macOS 15.0, *) {
            SubtitleTranslation.translator = OnDeviceSubtitleTranslator(target: Locale.Language(identifier: L10n.resolvedLanguage()))
        }
        #if DEBUG
        // `-qaDeviceTranslator stub`: a stand-in for Apple's Translation, which the simulator doesn't have, marking each
        // line "⟦<target>⟧ …" and logging what it was asked, for the on-device engine's QA (#3616).
        if UserDefaults.standard.string(forKey: "qaDeviceTranslator") == "stub" {
            SubtitleTranslation.translator = QAStubTranslator(target: Locale.Language(identifier: L10n.resolvedLanguage()))
        }
        #endif
        #endif
    }

    /// Lets a language whose download was declined be asked for again (`SubtitleTranslationQueue` pauses it): the
    /// viewer turned Translate on again, or another subtitle is translated.
    @MainActor static func askAgain() {
        #if canImport(Translation) && !os(tvOS)
        if #available(iOS 18.0, macOS 15.0, *) { SubtitleTranslationQueue.shared.askAgain() }
        #endif
    }
}

#if DEBUG
private struct QAStubTranslator: SubtitleTranslating {
    let target: Locale.Language
    func supports(_ source: Locale.Language) async -> Bool { true }
    func translate(_ lines: [String], from source: Locale.Language) async throws -> [String] {
        Diagnostics.shared.record(.info, "qa", "stub translator lines=\(lines.count) from=\(source.minimalIdentifier)")
        try await Task.sleep(for: .milliseconds(300))
        return lines.map { "⟦\(target.minimalIdentifier)⟧ " + $0 }
    }
}
#endif

#if canImport(Translation) && !os(tvOS)
/// Apple's on-device Translation, for the translated subtitles the repackager offers (`SubtitleTranslating`).
@available(iOS 18.0, macOS 15.0, *)
struct OnDeviceSubtitleTranslator: SubtitleTranslating {
    let target: Locale.Language

    func supports(_ source: Locale.Language) async -> Bool {
        await LanguageAvailability().status(from: source, to: target) != .unsupported
    }

    func translate(_ lines: [String], from source: Locale.Language) async throws -> [String] {
        try await SubtitleTranslationQueue.shared.translate(lines, from: source, to: target)
    }
}

/// The repackager's requests, in order, for the session the player's view holds (`subtitleTranslation()`). A session
/// translates one pair of languages, so a request in another pair starts a new one once this one has nothing left.
@available(iOS 18.0, macOS 15.0, *)
@MainActor @Observable final class SubtitleTranslationQueue {
    static let shared = SubtitleTranslationQueue()
    /// The pair the view's session translates; nil until the first request.
    private(set) var configuration: TranslationSession.Configuration?
    @ObservationIgnored private var jobs: [Job] = []
    @ObservationIgnored private var wake: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var serving = false
    /// Pairs that failed lately (a language download declined, say), with when: their requests fail at once for a
    /// while instead of asking again for every segment.
    @ObservationIgnored private var failed: [String: Date] = [:]
    private static let pause: TimeInterval = 120

    private struct Job: Sendable {
        let id: UUID, source: Locale.Language, target: Locale.Language, lines: [String]
        let continuation: CheckedContinuation<[String], Error>
        var pair: String { "\(source.minimalIdentifier)>\(target.minimalIdentifier)" }
    }

    nonisolated func translate(_ lines: [String], from source: Locale.Language, to target: Locale.Language) async throws -> [String] {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Task { @MainActor in self.add(Job(id: id, source: source, target: target, lines: lines, continuation: continuation)) }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    private func add(_ job: Job) {
        if let when = failed[job.pair], Date().timeIntervalSince(when) < Self.pause {
            return job.continuation.resume(throwing: TVError.unsupported("translation paused after a failure"))
        }
        jobs.append(job)
        if !serving, configuration?.source != job.source || configuration?.target != job.target {
            configuration = TranslationSession.Configuration(source: job.source, target: job.target)
        }
        wake?.resume()
        wake = nil
    }

    func askAgain() { failed = [:] }

    private func cancel(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Runs inside the view's `translationTask` for as long as there is work in the session's languages. It stays off
    /// the main actor, which holds only the queue: the session is the task's, and Translation works it elsewhere.
    nonisolated func serve(_ session: TranslationSession) async {
        guard let (source, target) = await begin() else { return }
        while !Task.isCancelled {
            switch await next(source: source, target: target) {
            case .job(let job):
                do {
                    let requests = job.lines.enumerated().map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
                    var lines = job.lines
                    for response in try await session.translations(from: requests) {
                        if let index = response.clientIdentifier.flatMap(Int.init), lines.indices.contains(index) { lines[index] = response.targetText }
                    }
                    job.continuation.resume(returning: lines)
                } catch {
                    job.continuation.resume(throwing: error)
                    // The others in this pair would fail the same way.
                    if !(error is CancellationError), !Task.isCancelled { await fail(job.pair, error) }
                }
            case .elsewhere: return await end()
            case .none: await waitForWork()
            }
        }
        await end()
    }

    private enum Next { case job(Job), elsewhere, none }

    private func begin() -> (Locale.Language?, Locale.Language?)? {
        guard let configuration else { return nil }
        serving = true
        return (configuration.source, configuration.target)
    }

    private func end() { serving = false }

    private func next(source: Locale.Language?, target: Locale.Language?) -> Next {
        if let index = jobs.firstIndex(where: { $0.source == source && $0.target == target }) { return .job(jobs.remove(at: index)) }
        guard let next = jobs.first else { return .none }
        // Another pair of languages: a session of its own.
        configuration = TranslationSession.Configuration(source: next.source, target: next.target)
        return .elsewhere
    }

    private func fail(_ pair: String, _ error: any Error) {
        failed[pair] = Date()
        for other in jobs where other.pair == pair { other.continuation.resume(throwing: error) }
        jobs.removeAll { $0.pair == pair }
    }

    private func waitForWork() async {
        guard jobs.isEmpty else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { wake = $0 }
        } onCancel: {
            Task { @MainActor in self.wake?.resume(); self.wake = nil }
        }
    }
}

@available(iOS 18.0, macOS 15.0, *)
private struct SubtitleTranslationHost: ViewModifier {
    let active: Bool
    @State private var queue = SubtitleTranslationQueue.shared
    func body(content: Content) -> some View {
        content.translationTask(active ? queue.configuration : nil) { @Sendable [queue] session in await queue.serve(session) }
    }
}
#endif

/// A video page's title and synopsis in the app's language, on request (#6673): Translate under the synopsis. The
/// device translates them, as it translates subtitles (`LiveSubtitleTranslator`), and they are kept with its
/// subtitle lines (`SubtitleTranslationMemory`), so the page opened again shows them at once and asks nothing.
/// Offered only where the device translates (iPhone and iPad from iOS 18, Mac from macOS 15; not Apple TV), and only
/// for words in another language than the app's.
@MainActor @Observable final class DetailTranslation {
    enum Phase: Equatable { case original, translating, translated, failed(String) }
    private(set) var phase: Phase = .original
    /// What the page shows instead of each original, once translated.
    private var translations: [String: String] = [:]
    @ObservationIgnored private var originals: [String] = []
    @ObservationIgnored private var translator: LiveSubtitleTranslator?
    /// The last words `offers` read, and what it found: the page asks while it draws.
    @ObservationIgnored private var offered: (texts: [String], offers: Bool)?

    /// Whether Translate is offered for these words: the device translates, and they aren't in the app's language.
    func offers(_ texts: [String]) -> Bool {
        if let offered, offered.texts == texts { return offered.offers }
        var offers = false
        if SubtitleTranslation.translator != nil, let language = SubtitleAITranslation.language(ofTexts: texts) {
            offers = language.languageCode != Locale.Language(identifier: AssistantSubtitles.target).languageCode
        }
        offered = (texts, offers)
        return offers
    }

    /// The translation the page shows instead of `original`, while Translate is on.
    func text(for original: String) -> String? { phase == .original ? nil : translations[original] }
    /// The device's translation session is wanted (`subtitleTranslation(active:)`).
    var needsSession: Bool { phase == .translating }

    func translate(_ texts: [String]) {
        guard let device = SubtitleTranslation.translator else { return }
        let cues = SubtitleAITranslation.cues(texts)
        guard !cues.isEmpty else { return }
        translator?.stop()
        originals = cues.map(\.text)
        translations = [:]
        SubtitleTranslationSetup.askAgain()
        let translator = LiveSubtitleTranslator(target: AssistantSubtitles.target, title: nil, cues: { _, _ in cues }, device: device)
        translator.linesChanged = { [weak self] in self?.update() }
        translator.stateChanged = { [weak self] in self?.update() }
        self.translator = translator
        phase = .translating
        Diagnostics.shared.record(.info, "translate", "page texts=\(cues.count) target=\(translator.target)")
        translator.advance(to: 0)
        update()
    }

    func showOriginal() {
        translator?.stop()
        translator = nil
        phase = .original
    }

    private func update() {
        guard let translator else { return }
        for (original, line) in zip(originals, translator.lines(originals)) where line != original { translations[original] = line }
        switch translator.state {
        case .translating: phase = .translating
        case .failed(let message): phase = .failed(message)
        case .ready, .sameLanguage: phase = translations.isEmpty ? .original : .translated
        }
    }
}

/// Translate (or Show Original) under a video page's synopsis (#6673), with what the translation is doing.
struct DetailTranslateButton: View {
    let translation: DetailTranslation
    /// The title and synopsis as the source gave them.
    let texts: [String]
    var body: some View {
        #if !os(tvOS)
        if translation.phase != .original || translation.offers(texts) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Button(L10n.text(translation.phase == .original ? "Translate" : "Show Original")) {
                        if translation.phase == .original { translation.translate(texts) } else { translation.showOriginal() }
                    }
                    .buttonStyle(.plain).font(.subheadline.weight(.semibold))
                    #if os(iOS)
                    .frame(minHeight: 44, alignment: .leading)
                    #endif
                    .accessibilityIdentifier("detail.translate")
                    if translation.phase == .translating { ProgressView().controlSize(.small) }
                }
                if case .failed(let message) = translation.phase {
                    Text(message).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            #if DEBUG
            // `-qaTranslatePage 1`: Translate tapped once the page offers it, for its QA.
            .task { if UserDefaults.standard.bool(forKey: "qaTranslatePage"), translation.phase == .original { translation.translate(texts) } }
            #endif
        }
        #endif
    }
}
