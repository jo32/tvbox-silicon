import SwiftUI
import TVCore

// Reached from the voice picker, which Apple TV doesn't have.
#if !os(tvOS)

/// Where the viewer sets up a speech service of their own for Read Aloud (#8192). Reached from the voice picker.
/// The key is put in the Keychain on Save and never shown again; the other fields stay editable.
struct NovelAISpeechSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var provider: NovelAISpeechProvider
    @State private var endpoint: String
    @State private var model: String
    @State private var voice: String
    @State private var apiKey: String
    @State private var message: String?
    @State private var busy = false

    private let reading = NovelReadAloud.shared

    init() {
        let saved = NovelAISpeechSettings.stored
        let provider = saved?.provider ?? .openAI
        _provider = State(initialValue: provider)
        _endpoint = State(initialValue: saved?.endpoint ?? provider.defaultEndpoint)
        _model = State(initialValue: saved?.model ?? provider.defaultModel)
        _voice = State(initialValue: saved?.voice ?? provider.defaultVoice)
        _apiKey = State(initialValue: "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L10n.text("Service"), selection: $provider) {
                        ForEach(NovelAISpeechProvider.allCases) { Text($0.title).tag($0) }
                    }
                    #if os(macOS)
                    .pickerStyle(.menu)
                    #endif
                    .onChange(of: provider) { _, new in applyPreset(new) }
                } footer: {
                    Text(L10n.text("Use your own API key to read with MiMo, Doubao, OpenAI or a compatible service."))
                }

                Section(L10n.text("Connection")) {
                    LabeledContent(L10n.text("Endpoint")) {
                        TextField("https://", text: $endpoint)
                            .textFieldStyle(.roundedBorder)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            #endif
                            .disableAutocorrection(true)
                            .accessibilityIdentifier("novel.aiSpeech.endpoint")
                    }
                    LabeledContent(L10n.text("Model")) {
                        TextField(NovelAISpeechProvider.openAI.defaultModel, text: $model)
                            .textFieldStyle(.roundedBorder)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .disableAutocorrection(true)
                            .accessibilityIdentifier("novel.aiSpeech.model")
                    }
                    LabeledContent(L10n.text("Voice")) {
                        TextField("alloy", text: $voice)
                            .textFieldStyle(.roundedBorder)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .disableAutocorrection(true)
                            .accessibilityIdentifier("novel.aiSpeech.voice")
                    }
                }

                Section(L10n.text("API Key")) {
                    SecureField(provider.keyPlaceholder, text: $apiKey)
                        .textFieldStyle(.roundedBorder)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .disableAutocorrection(true)
                        .accessibilityIdentifier("novel.aiSpeech.key")
                    if NovelAISpeechSettings.apiKey != nil {
                        Text(L10n.text("A key is saved on this device. Leave this blank to keep it."))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(L10n.text("Stored in the Keychain, never shared."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if let message {
                    Section {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("novel.aiSpeech.message")
                    }
                }

                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        if busy { ProgressView().appControlSize(.small) }
                        else { Text(L10n.text("Test Voice")) }
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("novel.aiSpeech.test")
                    Button(L10n.text("Clear")) { clear() }
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle(L10n.text("AI Voice"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Save")) { save() } }
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 520)
        #endif
    }

    private func applyPreset(_ new: NovelAISpeechProvider) {
        endpoint = new.defaultEndpoint
        model = new.defaultModel
        voice = new.defaultVoice
        message = nil
    }

    private func currentConfig() -> NovelAISpeechConfig {
        NovelAISpeechConfig(provider: provider, endpoint: endpoint, model: model, voice: voice,
                            apiKey: apiKey.isEmpty ? (NovelAISpeechSettings.apiKey ?? "") : apiKey)
    }

    private func save() {
        NovelAISpeechSettings.save(currentConfig())
        message = L10n.text("Saved. Pick AI Voice to read with this service.")
    }

    private func clear() {
        NovelAISpeechSettings.clear()
        apiKey = ""
        message = L10n.text("AI Voice settings cleared.")
        // Neither voice may stay the AI voice once its key is gone: the narration falls back to the system
        // voice, and dialogue is read in the narration voice again.
        if reading.voice == .ai { reading.voice = .system }
        if reading.dialogueVoice == .ai { reading.dialogueVoice = nil }
    }

    private func test() async {
        busy = true
        defer { busy = false }
        let config = currentConfig()
        do {
            let samples = try await NovelAISpeechClient.shared.audio(for: L10n.text("Hello, this is a voice test."), config: config)
            guard !samples.isEmpty else { throw NovelAISpeechError(.noAudio, L10n.text("The service returned no audio.")) }
            NovelAISpeechSettings.save(config)
            message = L10n.text("Test succeeded. This service is ready to read your books.")
        } catch let error as NovelAISpeechError {
            message = error.message
        } catch {
            message = error.novelMessage
        }
    }
}
#endif
