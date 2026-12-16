import SwiftUI
import TVCore

/// Settings › Subtitle Languages (#6262): which languages online subtitle search shows, in what order. Ticked ones
/// lead, dragged into order (held and moved on Apple TV); the rest wait in Other Languages, and their results behind
/// a "Show All Languages" row at the end of the results.
struct SubtitleLanguagesView: View {
    @State private var list = SubtitleLanguageList.load()
    @State private var saved = SubtitleLanguageList.isSaved()

    private var shown: [SubtitleLanguageList.Language] { list.languages.filter(\.shown) }
    private var others: [SubtitleLanguageList.Language] { list.languages.filter { !$0.shown } }

    var body: some View {
        #if os(tvOS)
        SettingsPage(title: L10n.text("Subtitle Languages"), symbol: "character.bubble") {
            TVSettingsSection(title: L10n.text("Shown in Results"), footer: L10n.text("Online subtitle search lists results in these languages, in this order. Press and hold a language to move it; untick it to put its results behind Show All Languages.")) {
                ForEach(shown) { language in row(language).contextMenu { moves(language) } }
            }
            TVSettingsSection(title: L10n.text("Other Languages")) {
                ForEach(others) { row($0) }
            }
            TVSettingsSection {
                TVSettingsAction(title: L10n.text("Reset to Standard")) { reset() }.disabled(!saved)
            }
        }
        #else
        List {
            Section {
                ForEach(shown) { language in row(language).contextMenu { moves(language) } }
                    .onMove(perform: move)
            } header: {
                Text(L10n.text("Shown in Results"))
            } footer: {
                Text(L10n.text("Online subtitle search lists results in these languages, in this order. Drag a language to move it; untick it to put its results behind Show All Languages."))
            }
            Section(L10n.text("Other Languages")) {
                ForEach(others) { row($0) }
            }
            Section {
                Button(L10n.text("Reset to Standard")) { reset() }
                    .disabled(!saved)
                    .accessibilityIdentifier("subtitleLanguages.reset")
            }
        }
        #if os(iOS)
        // The drag handles from the start: the page is for arranging, as Discover's layout is.
        .environment(\.editMode, .constant(.active))
        #endif
        .settingsForm(L10n.text("Subtitle Languages"))
        #endif
    }

    @ViewBuilder private func moves(_ language: SubtitleLanguageList.Language) -> some View {
        let index = shown.firstIndex(of: language) ?? 0
        Button { step(language, by: -1) } label: { Label(L10n.text("Move Up"), menuIcon: "arrow.up") }
            .disabled(index == 0)
        Button { step(language, by: 1) } label: { Label(L10n.text("Move Down"), menuIcon: "arrow.down") }
            .disabled(index == shown.count - 1)
    }

    private func reset() {
        SubtitleLanguageList.reset()
        list = SubtitleLanguageList.load()
        saved = false
    }

    private func row(_ language: SubtitleLanguageList.Language) -> some View {
        Button { toggle(language) } label: {
            #if os(tvOS)
            TVSettingsRowLabel(title: Self.name(language.code), detail: Self.nativeName(language.code)) {
                Image(systemName: "checkmark").font(.system(size: 26, weight: .semibold)).opacity(language.shown ? 1 : 0)
            }
            #else
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.name(language.code)).foregroundStyle(.primary)
                    if let native = Self.nativeName(language.code) {
                        Text(native).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "checkmark").foregroundStyle(.tint).opacity(language.shown ? 1 : 0)
            }
            .contentShape(Rectangle())
            #endif
        }
        .glassRow()
        // The last language ticked stays: with none, every result would wait behind Show All Languages.
        .disabled(language.shown && shown.count == 1)
        .accessibilityAddTraits(language.shown ? .isSelected : [])
        .accessibilityIdentifier("subtitleLanguages." + language.code)
    }

    /// The language in the app's language: "Chinese, Traditional", "日语".
    static func name(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    /// The language in its own words ("繁體中文", "日本語"), when that reads differently.
    static func nativeName(_ code: String) -> String? {
        guard let native = Locale(identifier: code).localizedString(forIdentifier: code), native != name(code) else { return nil }
        return native
    }

    private func toggle(_ language: SubtitleLanguageList.Language) {
        guard let index = list.languages.firstIndex(of: language) else { return }
        var languages = list.languages
        var item = languages.remove(at: index)
        item.shown.toggle()
        // Ticked, it joins the end of the ticked ones; unticked, it leads the others.
        let end = languages.firstIndex { !$0.shown } ?? languages.count
        languages.insert(item, at: end)
        save(languages)
    }

    private func move(_ offsets: IndexSet, _ destination: Int) {
        var ticked = shown
        ticked.move(fromOffsets: offsets, toOffset: destination)
        save(ticked + others)
    }

    private func step(_ language: SubtitleLanguageList.Language, by offset: Int) {
        var ticked = shown
        guard let index = ticked.firstIndex(of: language), ticked.indices.contains(index + offset) else { return }
        ticked.swapAt(index, index + offset)
        save(ticked + others)
    }

    private func save(_ languages: [SubtitleLanguageList.Language]) {
        list = SubtitleLanguageList(languages: languages)
        list.save()
        saved = true
    }
}
