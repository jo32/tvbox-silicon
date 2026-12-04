import SwiftUI
import TVCore

/// Online word timings are optional; a custom mirror is saved only after its template is valid.
struct MusicOnlineLyricsSection: View {
    @Environment(Store.self) private var store
    @State private var editingMirror = false

    private var enabled: Binding<Bool> {
        Binding(get: { store.music.onlineLyricsSettings.enabled },
                set: { store.music.onlineLyricsSettings.enabled = $0 })
    }
    private var source: String {
        store.music.onlineLyricsSettings.mirrorTemplate.isEmpty
            ? L10n.text("Official AMLL Service") : L10n.text("Custom Mirror")
    }
    private var note: String {
        L10n.text("Automatically find word-timed lyrics in AMLL TTML DB. If no match is available, keep the existing lyrics. Imported and chosen lyrics take priority.")
        + "\n\n" + L10n.text("When enabled, sends the song ID to the lyric provider. The official service may also receive the song title to find a match.")
    }

    var body: some View {
        Group {
            #if os(tvOS)
            TVSettingsSection(title: L10n.text("TTML Lyrics"), footer: note) {
                TVSettingsToggle(title: L10n.text("Online TTML Lyrics"), isOn: enabled)
                TVSettingsAction(title: L10n.text("AMLL TTML DB Address"), value: source) { editingMirror = true }
            }
            #else
            Section {
                Toggle(L10n.text("Online TTML Lyrics"), isOn: enabled).settingsSwitch()
                Button { editingMirror = true } label: {
                    HStack {
                        Text(L10n.text("AMLL TTML DB Address"))
                        Spacer()
                        Text(source).foregroundStyle(.secondary)
                    }
                }
                Link("AMLL TTML DB", destination: URL(string: "https://github.com/amll-dev/amll-ttml-db")!)
            } header: {
                Text(L10n.text("TTML Lyrics"))
            } footer: {
                Text(note)
            }
            #endif
        }
        #if os(tvOS)
        .fullScreenCover(isPresented: $editingMirror) { MusicLyricsMirrorEditor() }
        #else
        .sheet(isPresented: $editingMirror) { MusicLyricsMirrorEditor() }
        #endif
    }
}

private struct MusicLyricsMirrorEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    private var valid: Bool { MusicOnlineTTMLSettings.isValidMirrorTemplate(draft) }
    private var note: String {
        L10n.text("Leave empty to use the official AMLL service. A mirror needs an HTTPS address with %s for the song ID and optional %p for ncm-lyrics or qq-lyrics. Mirrors are searched by song ID only.")
    }

    var body: some View {
        Group {
            #if os(tvOS)
            TVSettingsSubpage(symbol: "quote.bubble", title: L10n.text("AMLL TTML DB Address")) {
                TVSettingsSection(footer: note) {
                    TVSettingsField(title: L10n.text("Mirror Address"), text: $draft,
                                    emptyValue: L10n.text("Official AMLL Service"))
                    TVSettingsAction(title: L10n.text("Save")) { save() }.disabled(!valid)
                    TVSettingsAction(title: L10n.text("Use Official Service")) { draft = ""; save() }
                }
                if !valid {
                    TVSettingsSection {
                        Text(L10n.text("Enter an HTTPS address containing %s, or leave it empty."))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            #else
            MusicSheet(title: L10n.text("AMLL TTML DB Address"), symbol: "quote.bubble") {
                Form {
                    Section {
                        TextField(L10n.text("Mirror Address"), text: $draft)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            #endif
                        if !valid {
                            Text(L10n.text("Enter an HTTPS address containing %s, or leave it empty."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } footer: { Text(note) }
                    Section {
                        Button(L10n.text("Save")) { save() }.disabled(!valid)
                        Button(L10n.text("Use Official Service")) { draft = ""; save() }
                    }
                }
                #if os(macOS)
                .formStyle(.grouped)
                #endif
            }
            #endif
        }
        .onAppear { draft = store.music.onlineLyricsSettings.mirrorTemplate }
    }

    private func save() {
        guard valid else { return }
        store.music.onlineLyricsSettings.mirrorTemplate = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        dismiss()
    }
}
