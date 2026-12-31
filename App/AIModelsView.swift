import SwiftUI
import TVCore

/// Something the app does with a downloaded model, as the viewer knows it: one row of Settings › Advanced › Downloaded Models.
/// Anime4K is several small files and Waifu2x one per denoise level, so a row stands for all of a feature's files.
enum AIModelFeature: String, CaseIterable, Identifiable {
    case coloring, pageText, anime4k, waifu2x, voice, speech, music

    var id: String { rawValue }

    var title: String {
        switch self {
        case .coloring: L10n.text("AI Coloring")
        case .pageText: L10n.text("Text Recognition")
        case .anime4k: AIUpscaler.anime4k.title
        case .waifu2x: AIUpscaler.waifu2x.title
        case .voice: L10n.text("Natural Voice")
        case .speech: L10n.text("Generate Subtitles")
        case .music: L10n.text("Music Enhancement")
        }
    }

    var purpose: String {
        switch self {
        case .coloring: L10n.text("Colors black-and-white comic pages")
        case .pageText: L10n.text("Reads comic pages for Translate Page")
        case .anime4k: L10n.text("Sharpens anime and comic pages quickly")
        case .waifu2x: L10n.text("Sharpens the most and removes compression noise")
        case .voice: L10n.text("Reads novels aloud")
        case .speech: L10n.text("Turns speech in videos into subtitles")
        case .music: L10n.text("Estimates the detail low-bitrate songs lost")
        }
    }

    var symbol: String {
        switch self {
        case .coloring: "paintpalette.fill"
        case .pageText: "character.bubble"
        case .anime4k: "sparkles"
        case .waifu2x: "wand.and.sparkles"
        case .voice: "waveform"
        case .speech: "captions.bubble.fill"
        case .music: "music.note"
        }
    }

    var tint: Color {
        switch self {
        case .coloring, .anime4k, .waifu2x: .purple
        case .pageText: .blue
        case .voice, .music: .pink
        case .speech: .orange
        }
    }

    /// The files Download fetches: what the feature would use as it is set now.
    var wanted: [String] {
        switch self {
        case .coloring: [MangaColorModel.modelID]
        case .pageText: [MangaTextModel.modelID]
        case .anime4k: (VideoEnhancement.canUpscaleWithAI ? VideoUpscaler.anime4k.modelIDs : []) + AIUpscaler.anime4k.models(for: .pages)
        case .waifu2x: AIUpscaler.waifu2x.chosenModels(for: .pages)
        case .music: [MusicEnhanceModel.modelID]
        case .voice, .speech: []
        }
    }

    /// How its files' names start: Delete also takes the ones an earlier choice downloaded.
    var family: String {
        switch self {
        case .coloring: MangaColorModel.modelID
        case .pageText: MangaTextModel.modelID
        case .anime4k: "anime4k-"
        case .waifu2x: "waifu2x-"
        case .music: MusicEnhanceModel.modelID
        case .voice, .speech: ""
        }
    }

    @MainActor var isOffered: Bool {
        switch self {
        case .coloring, .pageText: true
        case .music: MusicEnhancer.isAvailable
        case .anime4k, .waifu2x: VideoEnhancement.canUpscaleWithAI || MangaPageUpscaling.available
        #if os(tvOS)
        case .voice, .speech: false
        #else
        case .voice: Kokoro.isAvailable
        case .speech: SpeechRecognition.isAvailable && SpeechModel.shared.isOffered
        #endif
        }
    }

    @MainActor var state: AIUpscaleModels.State {
        switch self {
        case .voice:
            switch KokoroModel.shared.state {
            case .missing: .missing
            case .downloading(let done): .downloading(done)
            case .ready: .ready
            case .failed(let message): .failed(message)
            }
        case .speech:
            switch SpeechModel.shared.state {
            case .missing: .missing
            case .downloading(let done): .downloading(done)
            case .ready: .ready
            case .failed(let message): .failed(message)
            }
        default: AIUpscaleModels.shared.state(of: wanted)
        }
    }

    /// What Download would fetch, once the list has been read.
    @MainActor var downloadSize: Int64? {
        switch self {
        case .voice: KokoroModel.shared.downloadSize
        case .speech: SpeechModel.shared.downloadSize
        default: AIUpscaleModels.shared.downloadSize(of: wanted)
        }
    }

    /// What it takes on the device now.
    nonisolated func storedSize() -> Int64 {
        switch self {
        case .voice: KokoroModel.size()
        case .speech: SpeechModel.size()
        case .coloring: AIUpscaleModels.size(family: MangaColorModel.modelID)
        case .pageText: AIUpscaleModels.size(family: MangaTextModel.modelID)
        case .anime4k: AIUpscaleModels.size(family: "anime4k-")
        case .waifu2x: AIUpscaleModels.size(family: "waifu2x-")
        case .music: AIUpscaleModels.size(family: MusicEnhanceModel.modelID)
        }
    }

    @MainActor func download() {
        switch self {
        case .voice: KokoroModel.shared.download()
        case .speech: SpeechModel.shared.download()
        default:
            let ids = wanted
            Task { try? await AIUpscaleModels.shared.prepare(ids, retry: true) }
        }
    }

    @MainActor func cancel() {
        switch self {
        case .voice: KokoroModel.shared.cancel()
        case .speech: SpeechModel.shared.cancel()
        default: AIUpscaleModels.shared.cancel(wanted)
        }
    }

    @MainActor func delete() async {
        switch self {
        case .voice:
            #if !os(tvOS)
            NovelReadAloud.shared.deleteVoices()
            #endif
        case .speech: SpeechModel.shared.remove()
        case .coloring:
            await MangaColorModel.shared.close()
            AIUpscaleModels.shared.remove(family: family)
        case .pageText:
            await MangaTextModel.shared.close()
            AIUpscaleModels.shared.remove(family: family)
        case .music:
            // Off with it: left on, the next song would download it again.
            UserDefaults.standard.set(false, forKey: MusicEnhancer.key)
            MusicEnhancer.shared.settingChanged()
            await MusicEnhanceModel.shared.close()
            AIUpscaleModels.shared.remove(family: family)
        case .anime4k, .waifu2x: AIUpscaleModels.shared.remove(family: family)
        }
    }
}

/// Settings › Advanced › Downloaded Models (#10307, #11006): every model the app can download, what it is for and what it takes, each
/// fetched ahead of time or deleted here. None is part of the app; a feature still downloads its own on first use.
struct AIModelsView: View {
    @State private var sizes: [AIModelFeature: Int64] = [:]
    @State private var deleting: AIModelFeature?

    private struct Shelf: Identifiable {
        let title: String
        let features: [AIModelFeature]
        var id: String { title }
    }

    private var shelves: [Shelf] {
        [Shelf(title: L10n.text("Comics"), features: [.coloring, .pageText]),
         Shelf(title: L10n.text("Sharper Picture"), features: [.anime4k, .waifu2x]),
         Shelf(title: L10n.text("Speech"), features: [.voice, .speech]),
         Shelf(title: L10n.text("Music"), features: [.music])]
            .map { Shelf(title: $0.title, features: $0.features.filter(\.isOffered)) }
            .filter { !$0.features.isEmpty }
    }

    var body: some View {
        let shelves = shelves
        SettingsPage(title: L10n.text("Downloaded Models"), symbol: "cpu", glassCards: true) {
            SettingsGroup(footer: L10n.text("These run on this device and aren't part of the app. Each one downloads the first time it's needed, or here ahead of time.")) {
                SettingsRow(symbol: "internaldrive", tint: Brand.cyan, title: L10n.text("On This Device")) {
                    Text(Self.bytes(sizes.values.reduce(0, +))).foregroundStyle(.secondary).monospacedDigit()
                        .contentTransition(.numericText())
                }
            }
            ForEach(shelves) { shelf in
                SettingsGroup(title: shelf.title) {
                    ForEach(shelf.features) { feature in
                        AIModelRow(feature: feature, stored: sizes[feature] ?? 0, deleting: $deleting, delete: delete)
                    }
                }
            }
        }
        #if os(tvOS)
        .modelDeleteConfirmation(deleting, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), perform: delete)
        #endif
        .task {
            await measure()
            await AIUpscaleModels.shared.loadSizes()
            #if !os(tvOS)
            if Kokoro.isAvailable { await KokoroModel.shared.loadSize() }
            if SpeechRecognition.isAvailable {
                await SpeechModel.shared.checkPublished()
                await SpeechModel.shared.loadSize()
            }
            #endif
        }
        .onChange(of: AIModelFeature.allCases.map { $0.state == .ready }) { Task { await measure() } }
    }

    private func delete(_ feature: AIModelFeature) {
        Task {
            await feature.delete()
            await measure()
        }
    }

    private func measure() async {
        let found = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: AIModelFeature.allCases.map { ($0, $0.storedSize()) })
        }.value
        withAnimation(ContinuousMotion.settle) { sizes = found }
    }

    /// "0 KB", not "Zero KB", with nothing downloaded.
    static func bytes(_ count: Int64) -> String {
        let format = ByteCountFormatter()
        format.countStyle = .file
        format.allowsNonnumericFormatting = false
        format.allowedUnits = [.useKB, .useMB, .useGB]
        return format.string(fromByteCount: count)
    }
}

/// One model: its size and the one thing that can be done with it now, in the same place in every state.
private struct AIModelRow: View {
    let feature: AIModelFeature
    let stored: Int64
    @Binding var deleting: AIModelFeature?
    let delete: (AIModelFeature) -> Void

    var body: some View {
        let state = feature.state
        #if os(tvOS)
        // The whole row is the button; its value says what pressing it does.
        Button { act(state) } label: {
            TVSettingsRowLabel(title: feature.title, detail: problem(state) ?? feature.purpose, value: value(state), warning: problem(state) != nil)
        }
        .glassRow()
        .accessibilityIdentifier("aiModels.\(feature.rawValue)")
        #else
        // Not a LabeledContent: a purpose of two lines made iPhone stack the size and button under it.
        HStack(spacing: 10) {
            FormLabel(symbol: feature.symbol, tint: feature.tint, title: feature.title, subtitle: problem(state) ?? feature.purpose, warning: problem(state) != nil)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                Text(value(state)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
                    .contentTransition(.numericText())
                    // As wide as "387.6 MB": "2%" gave the purpose more room and it lost a line, moving every row below.
                    .frame(minWidth: 68, alignment: .trailing)
                Button { act(state) } label: { mark(state).frame(width: 32, height: 32).contentShape(Rectangle()) }
                    .buttonStyle(.borderless)
                    .help(action(state))
                    .accessibilityLabel(action(state) + " " + feature.title)
                    .accessibilityIdentifier("aiModels.\(feature.rawValue)")
                    // On the button that asked: iPad shows it as a popover pointing at what it hangs on.
                    .modelDeleteConfirmation(feature, isPresented: Binding(get: { deleting == feature }, set: { if !$0, deleting == feature { deleting = nil } }), perform: delete)
            }
            .animation(ContinuousMotion.settle, value: step(state))
        }
        #endif
    }

    private func act(_ state: AIUpscaleModels.State) {
        switch state {
        case .missing, .failed: feature.download()
        case .downloading: feature.cancel()
        case .ready: deleting = feature
        }
    }

    private func action(_ state: AIUpscaleModels.State) -> String {
        switch state {
        case .missing: L10n.text("Download")
        case .failed: L10n.text("Try Again")
        case .downloading: L10n.text("Cancel")
        case .ready: L10n.text("Delete")
        }
    }

    private func value(_ state: AIUpscaleModels.State) -> String {
        let size: String? = switch state {
        case .downloading(let done): done.formatted(.percent.precision(.fractionLength(0)))
        case .ready: stored > 0 ? AIModelsView.bytes(stored) : nil
        case .missing, .failed: feature.downloadSize.map(AIModelsView.bytes)
        }
        #if os(tvOS)
        return [size, action(state)].compactMap { $0 }.joined(separator: " · ")
        #else
        return size ?? ""
        #endif
    }

    private func problem(_ state: AIUpscaleModels.State) -> String? {
        if case .failed(let message) = state { message } else { nil }
    }

    /// The state without how far the download has got: only a change of kind is animated.
    private func step(_ state: AIUpscaleModels.State) -> Int {
        switch state { case .missing: 0; case .downloading: 1; case .ready: 2; case .failed: 3 }
    }

    #if !os(tvOS)
    @ViewBuilder private func mark(_ state: AIUpscaleModels.State) -> some View {
        switch state {
        case .missing:
            Image(systemName: "arrow.down.circle").font(.title3).foregroundStyle(systemAccent)
        case .failed:
            Image(systemName: "arrow.clockwise.circle").font(.title3).foregroundStyle(systemAccent)
        case .downloading(let done):
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 2.5)
                Circle().trim(from: 0, to: max(0.03, done)).stroke(systemAccent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.25), value: done)
                RoundedRectangle(cornerRadius: 1.5).fill(systemAccent).frame(width: 7, height: 7)
            }
            .frame(width: 20, height: 20)
        case .ready:
            Image(systemName: "trash").font(.body).foregroundStyle(Color.secondary)
        }
    }
    #endif
}

private extension View {
    func modelDeleteConfirmation(_ feature: AIModelFeature?, isPresented: Binding<Bool>, perform: @escaping (AIModelFeature) -> Void) -> some View {
        confirmationDialog(feature.map { L10n.text("Delete %@?", $0.title) } ?? "", isPresented: isPresented, titleVisibility: .visible, presenting: feature) { feature in
            Button(L10n.text("Delete"), role: .destructive) { perform(feature) }
                .accessibilityIdentifier("aiModels.confirmDelete")
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { feature in
            Text(feature == .music ? L10n.text("This also turns off Enhance Low-Bitrate Songs and deletes the enhanced copies.")
                : L10n.text("It downloads again the next time it's needed."))
        }
    }
}
