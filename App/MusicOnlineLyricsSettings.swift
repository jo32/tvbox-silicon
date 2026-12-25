import SwiftUI
import TVCore

/// Online word timings are optional; a custom mirror is saved only after its template is valid.
struct MusicOnlineLyricsSection: View {
    @Environment(Store.self) private var store
    let editMirror: () -> Void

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
                TVSettingsAction(title: L10n.text("AMLL TTML DB Address"), value: source) { editMirror() }
                    .accessibilityIdentifier("music.lyrics.address")
                    .accessibilityValue(source)
            }
            #else
            Section {
                Toggle(L10n.text("Online TTML Lyrics"), isOn: enabled).settingsSwitch()
                Button { editMirror() } label: {
                    HStack {
                        Text(L10n.text("AMLL TTML DB Address"))
                        Spacer()
                        Text(source).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("music.lyrics.address")
                .accessibilityValue(source)
                Link("AMLL TTML DB", destination: URL(string: "https://github.com/amll-dev/amll-ttml-db")!)
            } header: {
                Text(L10n.text("TTML Lyrics"))
            } footer: {
                Text(note).formNote()
            }
            #endif
        }
    }
}

struct MusicLyricsMirrorEditor: View {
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
                        .accessibilityIdentifier("music.lyrics.mirror")
                        .accessibilityValue(draft)
                    TVSettingsAction(title: L10n.text("Save")) { save() }.disabled(!valid)
                        .accessibilityIdentifier("music.lyrics.save")
                    TVSettingsAction(title: L10n.text("Use Official Service")) { draft = ""; save() }
                        .accessibilityIdentifier("music.lyrics.official")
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
                            .accessibilityIdentifier("music.lyrics.mirror")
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
                            .accessibilityIdentifier("music.lyrics.save")
                        Button(L10n.text("Use Official Service")) { draft = ""; save() }
                            .accessibilityIdentifier("music.lyrics.official")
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

/// The listener's own lyrics server (#2026), such as LrcApi: asked by title, artist, album and length. Off by default.
struct MusicLyricsServerSection: View {
    @Environment(Store.self) private var store
    let edit: () -> Void

    private var enabled: Binding<Bool> {
        Binding(get: { store.music.lyricsAPISettings.enabled }, set: { store.music.lyricsAPISettings.enabled = $0 })
    }
    private var address: String {
        URLComponents(string: store.music.lyricsAPISettings.address)?.host ?? L10n.text("Not Set")
    }
    private var hasAddress: Bool { !store.music.lyricsAPISettings.address.isEmpty }
    static var note: String {
        L10n.text("Asks your own lyrics server, such as LrcApi, for each song's lyrics. It receives the song's title, artist, album and length. Timed lyrics from it replace the catalogs' lyrics; word-timed TTML still comes first.")
    }

    var body: some View {
        #if os(tvOS)
        TVSettingsSection(title: L10n.text("My Lyrics Server"), footer: Self.note) {
            TVSettingsToggle(title: L10n.text("Use My Lyrics Server"), isOn: enabled).disabled(!hasAddress)
            TVSettingsAction(title: L10n.text("Server Address"), value: address) { edit() }
                .accessibilityIdentifier("music.lyricsServer.address")
        }
        #else
        Section {
            Toggle(L10n.text("Use My Lyrics Server"), isOn: enabled).settingsSwitch().disabled(!hasAddress)
                .accessibilityIdentifier("music.lyricsServer.enabled")
            Button { edit() } label: {
                HStack {
                    Text(L10n.text("Server Address"))
                    Spacer()
                    Text(address).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .accessibilityIdentifier("music.lyricsServer.address")
        } header: {
            Text(L10n.text("My Lyrics Server"))
        } footer: {
            Text(Self.note).formNote()
        }
        #endif
    }
}

struct MusicLyricsServerEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { trimmed.isEmpty || MusicLyricsAPISettings.isValidAddress(trimmed) }
    private var note: String {
        L10n.text("An HTTPS address, such as https://example.com/lyrics. The song is sent as the title, artist, album and duration query items, or where {title}, {artist}, {album} and {duration} appear in the address. The server answers with LRC or TTML text, or JSON holding it.")
    }
    private var invalid: String { L10n.text("Enter an HTTPS address, or leave it empty.") }

    var body: some View {
        Group {
            #if os(tvOS)
            TVSettingsSubpage(symbol: "server.rack", title: L10n.text("My Lyrics Server")) {
                TVSettingsSection(footer: note) {
                    TVSettingsField(title: L10n.text("Server Address"), text: $draft, emptyValue: L10n.text("Not Set"))
                        .accessibilityIdentifier("music.lyricsServer.field")
                    TVSettingsAction(title: L10n.text("Save")) { save() }.disabled(!valid)
                }
                if !valid {
                    TVSettingsSection { Text(invalid).foregroundStyle(.secondary) }
                }
            }
            #else
            MusicSheet(title: L10n.text("My Lyrics Server"), symbol: "server.rack") {
                Form {
                    Section {
                        TextField(L10n.text("Server Address"), text: $draft)
                            .accessibilityIdentifier("music.lyricsServer.field")
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            #endif
                        if !valid {
                            Text(invalid).font(.footnote).foregroundStyle(.secondary)
                        }
                    } footer: { Text(note) }
                    Section {
                        Button(L10n.text("Save")) { save() }.disabled(!valid)
                            .accessibilityIdentifier("music.lyricsServer.save")
                    }
                }
                #if os(macOS)
                .formStyle(.grouped)
                #endif
            }
            #endif
        }
        .onAppear { draft = store.music.lyricsAPISettings.address }
    }

    private func save() {
        guard valid else { return }
        let firstTime = store.music.lyricsAPISettings.address.isEmpty
        store.music.lyricsAPISettings.address = trimmed
        // A server set for the first time is used at once; one removed stops being asked. Saving an
        // address that was already there keeps the switch as the listener left it.
        if trimmed.isEmpty {
            store.music.lyricsAPISettings.enabled = false
        } else if firstTime {
            store.music.lyricsAPISettings.enabled = true
        }
        dismiss()
    }
}
