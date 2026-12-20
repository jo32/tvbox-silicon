import SwiftUI
import TVCore
#if canImport(Vision) && !os(tvOS)
import Vision
#endif

/// Translating one manga page on request: the page as shown is read with Vision's text recognition, and its
/// lines are translated into the app's language by the engine subtitles use (`AssistantSubtitles`: the device's
/// own translation, or the assistant's model), then drawn over the page where the words were. One page at a
/// time, only when asked; what a page said is kept in memory for the sitting, so turning back to it shows the
/// translation at once. Nothing is read or sent until Translate Page is tapped.
@MainActor @Observable final class MangaPageTranslation {
    /// One recognised line and where it sits on the page, in fractions of the page as shown, from its top left.
    struct Block: Identifiable, Sendable {
        let id: Int
        let box: CGRect
        let original: String
        var translated: String?
    }

    enum Phase: Equatable { case idle, reading, translating, shown, failed(String) }

    private(set) var phase: Phase = .idle
    /// The translation is on the page (the button then hides it).
    private(set) var showing = false
    /// Pages that failed, by key, with why: shown once, and retried when translation is turned on again
    /// instead of spinning on "Translating…" for good.
    private var failures: [String: String] = [:]
    /// Pages waiting their turn, in the order they came on screen. One translator runs at a time: starting
    /// a second page used to stop the first page's translator, which then never finished.
    @ObservationIgnored private var queue: [(key: String, title: String)] = []
    @ObservationIgnored private var timeout: Task<Void, Never>?
    /// What each page part read, by `key(url:part:trim:)`.
    private var pages: [String: [Block]] = [:]
    /// Page parts being read or translated now, so a page shown twice (upscaled, say) isn't read twice.
    @ObservationIgnored private var working: Set<String> = []
    @ObservationIgnored private var translator: LiveSubtitleTranslator?
    @ObservationIgnored private var translatingKey: String?

    /// Offered where a translation engine runs and Vision reads text: not on Apple TV.
    static var isAvailable: Bool {
        #if canImport(Vision) && !os(tvOS)
        return AssistantSubtitles.isAvailable
        #else
        return false
        #endif
    }

    /// The device's translation session is wanted while it translates (`subtitleTranslation(active:)`).
    var needsSession: Bool { showing && SubtitleTranslationEngine.current == .onDevice }

    /// What the reader says under the page while this works, or when it couldn't.
    var message: String? {
        switch phase {
        case .reading, .translating: L10n.text("Translating…")
        case .failed(let message): message
        case .idle, .shown: nil
        }
    }

    func key(url: String, part: MangaPiece.Part, trim: Bool) -> String { "\(url)|\(part.rawValue)|\(trim)" }

    /// The blocks to draw on this page part, while the translation shows.
    func blocks(url: String, part: MangaPiece.Part, trim: Bool) -> [Block] {
        showing ? pages[key(url: url, part: part, trim: trim)] ?? [] : []
    }

    /// Translate tapped: every page that comes on screen is read and translated while it is on, so turning
    /// a page needs no second tap; tapped again, it hides and the queue stops. Pages already done stay
    /// cached for the sitting, and a page that failed is retried on the next turn-on.
    func toggle(url: String) {
        if showing {
            showing = false
            phase = .idle
            queue = []
            timeout?.cancel()
            translator?.stop()
            translator = nil
            translatingKey = nil
            return
        }
        failures = [:]
        showing = true
        phase = .reading
    }

    /// A page image is on screen: if it is the page asked for and hasn't been read, read and translate it.
    /// `image` is the picture as shown, so the blocks line up with what the reader sees.
    func pageShown(url: String, part: MangaPiece.Part, trim: Bool, title: String, image: CGImage) {
        let key = key(url: url, part: part, trim: trim)
        guard showing, pages[key] == nil, failures[key] == nil, !working.contains(key) else { return }
        working.insert(key)
        phase = .reading
        Task {
            let blocks = await Self.read(image)
            working.remove(key)
            guard showing else { return }
            guard !blocks.isEmpty else {
                failures[key] = L10n.text("No text found on this page.")
                phase = .failed(failures[key] ?? "")
                return
            }
            pages[key] = blocks
            queue.append((key, title))
            next()
        }
    }

    /// The page's lines through the subtitle engines, as a video page's title and synopsis go
    /// (`DetailTranslation`): the lines are cues at time zero, and each shows translated as its answer lands.
    private func next() {
        guard translatingKey == nil, let first = queue.first else {
            if translatingKey == nil, phase == .reading || phase == .translating { phase = .shown }
            return
        }
        queue.removeFirst()
        translate(key: first.key, title: first.title)
    }

    private func translate(key: String, title: String) {
        guard let blocks = pages[key] else { return }
        let originals = blocks.map(\.original)
        // The device translates from a language it is told, and needs words enough to tell it by; the
        // assistant's model needs neither.
        if SubtitleTranslationEngine.current == .onDevice,
           SubtitleAITranslation.language(ofTexts: originals) == nil {
            failures[key] = L10n.text("Not enough text on this page to translate.")
            phase = .failed(failures[key] ?? "")
            next()
            return
        }
        let cues = SubtitleAITranslation.cues(originals)
        guard let translator = AssistantSubtitles.translator(title: title, cues: { _, _ in cues }) else {
            failures[key] = L10n.text("No text found on this page.")
            phase = .failed(failures[key] ?? "")
            next()
            return
        }
        self.translator = translator
        translatingKey = key
        translator.linesChanged = { [weak self] in self?.update() }
        translator.stateChanged = { [weak self] in self?.update() }
        phase = .translating
        Diagnostics.shared.record(.info, "translate", "manga page lines=\(cues.count) target=\(translator.target)")
        translator.advance(to: 0)
        update()
        // An engine that never answers (a model that hangs, a language download that never starts) must
        // not leave the page on "Translating…" for good.
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled, let self, self.translatingKey == key else { return }
            self.failures[key] = L10n.text("Translation timed out. Turn translation off and on to retry.")
            self.phase = .failed(self.failures[key] ?? "")
            self.translator?.stop()
            self.translator = nil
            self.translatingKey = nil
            self.next()
        }
    }

    private func update() {
        guard let translator, let key = translatingKey, var blocks = pages[key] else { return }
        let lines = translator.lines(blocks.map(\.original))
        for index in blocks.indices where lines[index] != blocks[index].original {
            blocks[index].translated = lines[index]
        }
        pages[key] = blocks
        switch translator.state {
        case .translating: phase = .translating
        case .failed, .sameLanguage:
            let message: String
            if case .failed(let text) = translator.state { message = text } else { message = AssistantSubtitles.status(.sameLanguage) ?? "" }
            failures[key] = message
            phase = .failed(message)
            finish(key)
        // Ready after `advance` means the batch is done (or every line was already kept): a line the engine
        // copied as it was (a name, a number) simply has no label.
        case .ready:
            phase = .shown
            finish(key)
        }
    }

    private func finish(_ key: String) {
        guard translatingKey == key else { return }
        timeout?.cancel()
        translator = nil
        translatingKey = nil
        next()
    }

    /// The words on a page picture, line by line, with where each sits. Vision reads the languages manga is
    /// printed in; a line it is unsure of is left out rather than translated into nonsense.
    private nonisolated static func read(_ image: CGImage) async -> [Block] {
        #if canImport(Vision) && !os(tvOS)
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.automaticallyDetectsLanguage = false
            let wanted = ["ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "en-US"]
            if let supported = try? request.supportedRecognitionLanguages() {
                let languages = wanted.filter { language in supported.contains { $0.hasPrefix(String(language.prefix(2))) } }
                if !languages.isEmpty { request.recognitionLanguages = languages }
            }
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            guard (try? handler.perform([request])) != nil, let observations = request.results else { return [] }
            var blocks: [Block] = []
            for observation in observations {
                guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.2 else { continue }
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                // Vision's boxes count from the bottom left; the reader draws from the top.
                let box = observation.boundingBox
                let flipped = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
                blocks.append(Block(id: blocks.count, box: flipped, original: text))
                if blocks.count == 60 { break }
            }
            return blocks
        }.value
        #else
        return []
        #endif
    }
}

/// A page's translation drawn over it: each line in a dark label where its words were, sized to the line it
/// covers. The labels take no touches, so taps still turn pages and show the controls.
struct MangaPageTranslationOverlay: View {
    let blocks: [MangaPageTranslation.Block]
    /// The page picture's shape (width over height), for the letterbox inside the frame.
    let aspect: CGFloat
    var alignment: Alignment = .center

    var body: some View {
        GeometryReader { proxy in
            let drawn = Self.drawn(in: proxy.size, aspect: aspect, alignment: alignment)
            ZStack(alignment: .topLeading) {
                ForEach(blocks) { block in
                    if let translated = block.translated {
                        let box = CGRect(x: drawn.minX + block.box.minX * drawn.width,
                                         y: drawn.minY + block.box.minY * drawn.height,
                                         width: block.box.width * drawn.width,
                                         height: block.box.height * drawn.height)
                        Text(translated)
                            .font(.system(size: min(max(box.height * 0.85, 9), 30), weight: .medium))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.45)
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4))
                            .frame(width: max(box.width, 24), height: max(box.height, 14))
                            .position(x: box.midX, y: box.midY)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// Where the page picture sits inside its frame, fitted and aligned as the reader aligns it.
    static func drawn(in size: CGSize, aspect: CGFloat, alignment: Alignment) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return CGRect(origin: .zero, size: size) }
        var width = size.width, height = width / aspect
        if height > size.height { height = size.height; width = height * aspect }
        let x: CGFloat = switch alignment.horizontal {
        case .leading: 0
        case .trailing: size.width - width
        default: (size.width - width) / 2
        }
        return CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)
    }
}
