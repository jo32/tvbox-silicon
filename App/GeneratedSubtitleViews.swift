#if !os(tvOS)
import SwiftUI
import TVCore

/// Generate Subtitles in the player's Subtitles menu (primary subtitles only): it opens the sheet, or while listening
/// runs, stops it and says how far ahead the lines are ready.
struct GeneratedSubtitleItems: View {
    let generated: GeneratedSubtitles
    /// The status as it stood when the menu opened, not live (#8873): the listening status
    /// changes every second, and each change rebuilt the Mac's right-click Subtitles submenu
    /// under the pointer, closing it while generation ran — pausing was the only way in.
    @State private var shownStatus: String?

    var body: some View {
        Section {
            if generated.isRunning {
                Button(L10n.text("Stop Generating"), menuIcon: "xmark") { generated.stop() }
                    .accessibilityIdentifier("player.subtitles.stopGenerating")
                if let shownStatus { Text(shownStatus) }
            } else {
                Button(L10n.text("Generate Subtitles…"), menuIcon: "waveform") { generated.showsSheet = true }
                    .accessibilityIdentifier("player.subtitles.generate")
                if let shownStatus { Text(shownStatus) }
            }
        }
        .onAppear {
            if generated.isRunning {
                shownStatus = generated.status
            } else if case .failed(let message) = generated.phase {
                shownStatus = message
            } else {
                shownStatus = nil
            }
        }
    }
}

/// Generate Subtitles: the language spoken (or Automatic), the speech model (downloaded once, with its size and
/// progress), and whether to translate the lines too. Start listens from the playhead; lines appear as they are ready.
struct GenerateSubtitlesSheet: View {
    let subtitles: ExternalSubtitles
    @Environment(\.dismiss) private var dismiss
    @State private var language = GeneratedSubtitles.lastLanguage
    @State private var translates = AssistantSubtitles.isOn(.primary)
    /// Download and Generate was chosen: it starts once the model is in.
    @State private var startsWhenReady = false
    private var model: SpeechModel { SpeechModel.shared }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(selection: $language) {
                        ForEach(SpokenLanguage.allCases) { Text(GeneratedSubtitles.title($0)).tag($0) }
                    } label: {
                        FormLabel(symbol: "character.bubble", tint: .blue, title: L10n.text("Spoken Language"))
                    }
                    .accessibilityIdentifier("generate.language")
                } footer: {
                    Text(L10n.text("Automatic tells Chinese, Cantonese, English, Japanese and Korean apart by itself."))
                }
                Section {
                    modelRow
                } footer: {
                    Text(L10n.text("The speech model runs on this device: the video's sound is never sent anywhere. Lines appear as they're ready, and the next time this video plays they're there at once."))
                }
                if let engine = SubtitleTranslationEngine.current {
                    Section {
                        Toggle(isOn: $translates) {
                            FormLabel(symbol: "translate", tint: .orange, title: L10n.text("Translate into %@", AssistantSubtitles.languageName), subtitle: engine.title)
                        }
                        .accessibilityIdentifier("generate.translate")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(L10n.text("Generate Subtitles"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.isReady ? L10n.text("Generate") : L10n.text("Download and Generate"), action: confirm)
                        .disabled(isDownloading)
                        .accessibilityIdentifier("generate.start")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 400)
        #endif
        .task { await model.loadSize() }
        .onChange(of: model.state) { _, state in
            if state == .ready, startsWhenReady { begin() }
        }
    }

    private var isDownloading: Bool { if case .downloading = model.state { true } else { false } }

    @ViewBuilder private var modelRow: some View {
        switch model.state {
        case .ready:
            FormLabel(symbol: "cpu", tint: .teal, title: L10n.text("Speech Model"), subtitle: L10n.text("SenseVoice Small, on this device"))
            // Not while it listens: the model is in use.
            Button(L10n.text("Delete Speech Model"), role: .destructive) { model.remove() }
                .disabled(subtitles.generated.isRunning)
        case .missing:
            FormLabel(symbol: "cpu", tint: .teal, title: L10n.text("Speech Model"),
                      subtitle: model.downloadSize.map { L10n.text("Downloads once: %@", Self.bytes($0)) } ?? L10n.text("Downloads once"))
        case .downloading(let done):
            VStack(alignment: .leading, spacing: 8) {
                FormLabel(symbol: "cpu", tint: .teal, title: L10n.text("Speech Model"),
                          subtitle: L10n.text("Downloading… %@ of %@", Self.bytes(model.downloadedBytes), Self.bytes(model.downloadSize ?? 0)))
                ProgressView(value: done)
                    .accessibilityIdentifier("generate.progress")
            }
        case .failed(let message):
            FormLabel(symbol: "cpu", tint: .teal, title: L10n.text("Speech Model"), subtitle: message)
            Button(L10n.text("Try Again")) { model.download() }
        }
    }

    private func confirm() {
        guard model.isReady else {
            startsWhenReady = true
            model.download()
            return
        }
        begin()
    }

    private func begin() {
        startsWhenReady = false
        if SubtitleTranslationEngine.current != nil, let renderer = subtitles.renderer(in: .primary) { renderer.setTranslates(translates) }
        subtitles.generated.start(language)
        dismiss()
    }

    static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
}
#endif
