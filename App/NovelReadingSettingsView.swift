import SwiftUI
import TVCore

/// The reader's settings in one place under Settings and behind the Novels section's gear: the options that used to
/// be reachable only from inside a book, grouped by what they change. The reader panel keeps its own quick controls
/// and a link here, so nothing is taken away and there is a single, categorised home for the values. Every value
/// lives in `NovelStore`, so this page and the reader edit the same settings and defaults.
struct NovelReadingSettingsView: View {
    @State private var store = NovelStore.shared
    #if !os(tvOS)
    @State private var fonts = NovelFonts.shared
    #endif
    @State private var confirmingReset = false

    var body: some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "book.pages", title: L10n.text("Novel Reading"),
                          subtitle: L10n.text("Gestures, pages and text")) {
            TVSettingsSection(title: L10n.text("Pages & Scrolling"),
                              footer: L10n.text("Start the drag inside the screen edge. A swipe in the text still turns the page and a vertical drag still scrolls.")) {
                tvCycle($store.pageTurn, title: L10n.text("Reading Layout")) { $0.title }
                #if os(iOS)
                if store.pageTurn == .pages {
                    TVSettingsToggle(title: L10n.text("Curl"), isOn: $store.curl)
                }
                #endif
                tvStep($store.autoAdvancePagesPerMinute, title: L10n.text("Automatic Reading Speed"),
                       range: NovelStore.autoAdvanceRange, step: 1) { "\(Int($0)) \(L10n.text("pages per minute"))" }
            }
            TVSettingsSection(title: L10n.text("Text & Spacing")) {
                tvStep($store.fontSize, title: L10n.text("Font Size"), range: NovelStore.fontRange, step: 1) { "\(Int($0))" }
                tvStep($store.lineHeight, title: L10n.text("Line Spacing"), range: NovelStore.lineHeightRange, step: 0.05) { String(format: "%.2f", $0) }
                tvStep($store.paragraphSpacing, title: L10n.text("Paragraph Spacing"), range: NovelStore.paragraphSpacingRange, step: 0.1) { String(format: "%.1f", $0) }
                tvStep($store.margin, title: L10n.text("Side Margins"), range: NovelStore.marginRange, step: 2) { "\(Int($0))" }
                tvStep($store.verticalMargin, title: L10n.text("Top & Bottom"), range: NovelStore.verticalMarginRange, step: 2) { "\(Int($0))" }
                tvCycle($store.script, title: L10n.text("Chinese Script")) { $0.title }
            }
            TVSettingsSection(title: L10n.text("Theme & Background")) {
                tvCycle($store.appearance, title: L10n.text("Appearance")) { $0.title }
                tvCycle($store.theme, title: L10n.text("Theme")) { $0.title }
                tvCycle($store.textColor, title: L10n.text("Text Colour")) { $0.title }
                tvCycle($store.pageColor, title: L10n.text("Page Colour")) { $0.title }
                TVSettingsToggle(title: L10n.text("Always Show Status Bar"), isOn: $store.alwaysShowStatusBar)
            }
            TVSettingsSection(footer: L10n.text("Resets only reading settings to their defaults. Books, sources and the bookshelf are left alone.")) {
                TVSettingsAction(title: L10n.text("Reset Reading Settings"), destructive: true) { confirmingReset = true }
                    .accessibilityIdentifier("settings.novel.reset")
            }
        }
        .alert(L10n.text("Reset"), isPresented: $confirmingReset) {
            Button(L10n.text("Reset"), role: .destructive) { store.resetReaderSettings() }
            Button(L10n.text("Cancel"), role: .cancel) { }
        }
        #else
        SettingsPage(title: L10n.text("Novel Reading"), symbol: "book.pages",
                     subtitle: L10n.text("Gestures, pages and text")) {
            pageSection
            textSection
            appearanceSection
            resetSection
        }
        // An alert on the page root, not on a section of a pushed page: iOS 26 otherwise detaches it from its row.
        .alert(L10n.text("Reset"), isPresented: $confirmingReset) {
            Button(L10n.text("Reset"), role: .destructive) { store.resetReaderSettings() }
            Button(L10n.text("Cancel"), role: .cancel) { }
        }
        .task { fonts.prepare(store.font) }
        #endif
    }

    // MARK: Pages and scroll

    private var pageSection: some View {
        SettingsGroup(title: L10n.text("Pages & Scrolling")) {
            Picker(selection: $store.pageTurn) {
                ForEach(NovelPageTurn.allCases) { Text($0.title).tag($0) }
            } label: {
                FormLabel(symbol: "book.pages", tint: .cyan, title: L10n.text("Reading Layout"))
            }
            .accessibilityIdentifier("settings.novel.pageTurn")
            #if os(iOS)
            if store.pageTurn == .pages {
                Picker(selection: $store.curl) {
                    Text(L10n.text("Slide")).tag(false)
                    Text(L10n.text("Curl")).tag(true)
                } label: {
                    FormLabel(symbol: "book.pages", tint: .cyan, title: L10n.text("Page Turn"))
                }
            }
            #endif
            #if !os(tvOS)
            Toggle(isOn: $store.tapToTurn) {
                FormLabel(symbol: "hand.tap", tint: .teal, title: L10n.text("Tap to Turn Pages"))
            }
            .settingsSwitch()
            if store.tapToTurn, store.pageTurn == .pages {
                Picker(selection: $store.tapTurnMode) {
                    ForEach(NovelTapTurnMode.allCases) { Text($0.title).tag($0) }
                } label: {
                    FormLabel(symbol: "arrow.left.and.right", tint: .teal, title: L10n.text("Tap Turn Direction"))
                }
            }
            #endif
            Stepper(value: $store.autoAdvancePagesPerMinute, in: NovelStore.autoAdvanceRange, step: 1) {
                FormLabel(symbol: "timer", tint: .orange, title: L10n.text("Automatic Reading Speed"),
                          subtitle: "\(Int(store.autoAdvancePagesPerMinute)) \(L10n.text("pages per minute"))")
            }
            .accessibilityIdentifier("settings.novel.autoSpeed")
        }
    }

    // MARK: Text

    private var textSection: some View {
        SettingsGroup(title: L10n.text("Text & Spacing")) {
            Stepper(value: $store.fontSize, in: NovelStore.fontRange, step: 1) {
                FormLabel(symbol: "textformat.size", tint: .purple, title: L10n.text("Font Size"), subtitle: "\(Int(store.fontSize))")
            }
            Stepper(value: $store.lineHeight, in: NovelStore.lineHeightRange, step: 0.05) {
                FormLabel(symbol: "line.3.horizontal", tint: .purple, title: L10n.text("Line Spacing"),
                          subtitle: String(format: "%.2f", store.lineHeight))
            }
            Stepper(value: $store.paragraphSpacing, in: NovelStore.paragraphSpacingRange, step: 0.1) {
                FormLabel(symbol: "paragraphsign", tint: .purple, title: L10n.text("Paragraph Spacing"),
                          subtitle: String(format: "%.1f", store.paragraphSpacing))
            }
            Stepper(value: $store.margin, in: NovelStore.marginRange, step: 2) {
                FormLabel(symbol: "arrow.left.and.right.square", tint: .purple, title: L10n.text("Side Margins"), subtitle: "\(Int(store.margin))")
            }
            Stepper(value: $store.verticalMargin, in: NovelStore.verticalMarginRange, step: 2) {
                FormLabel(symbol: "arrow.up.and.down.square", tint: .purple, title: L10n.text("Top & Bottom"), subtitle: "\(Int(store.verticalMargin))")
            }
            Picker(selection: $store.script) {
                Text(L10n.text("Original Text")).tag(NovelScript.original)
                Text(L10n.text("Traditional")).tag(NovelScript.traditional)
                Text(L10n.text("Simplified")).tag(NovelScript.simplified)
            } label: {
                FormLabel(symbol: "character", tint: .purple, title: L10n.text("Chinese Script"))
            }
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        SettingsGroup(title: L10n.text("Theme & Background")) {
            Picker(selection: $store.appearance) {
                ForEach(NovelAppearance.allCases) { Text($0.title).tag($0) }
            } label: {
                FormLabel(symbol: "circle.lefthalf.filled", tint: .pink, title: L10n.text("Appearance"))
            }
            Picker(selection: $store.theme) {
                ForEach(NovelTheme.allCases) { Text($0.title).tag($0) }
            } label: {
                FormLabel(symbol: "paintpalette", tint: .pink, title: L10n.text("Theme"))
            }
            Picker(selection: $store.textColor) {
                ForEach(NovelTextColor.allCases) { Text($0.title).tag($0) }
            } label: {
                FormLabel(symbol: "textformat", tint: .pink, title: L10n.text("Text Colour"))
            }
            Picker(selection: $store.pageColor) {
                ForEach(NovelPageColor.allCases) { Text($0.title).tag($0) }
            } label: {
                FormLabel(symbol: "square.fill", tint: .pink, title: L10n.text("Page Colour"))
            }
            Toggle(isOn: $store.alwaysShowStatusBar) {
                FormLabel(symbol: "menu.bars.show", tint: .gray, title: L10n.text("Always Show Status Bar"))
            }
            .settingsSwitch()
        }
    }

    private var resetSection: some View {
        SettingsGroup(footer: L10n.text("Resets only reading settings to their defaults. Books, sources and the bookshelf are left alone.")) {
            Button { confirmingReset = true } label: {
                FormLabel(symbol: "arrow.counterclockwise", tint: .red, title: L10n.text("Reset Reading Settings"))
            }
            .accessibilityIdentifier("settings.novel.reset")
        }
    }

    #if os(tvOS)
    /// A choice that cycles through its cases on selection, drawn with the TV Settings row helpers.
    private func tvCycle<T: CaseIterable & Equatable>(_ binding: Binding<T>, title: String,
                                                      label: (T) -> String) -> some View {
        TVSettingsAction(title: title, value: label(binding.wrappedValue)) {
            let all = Array(T.allCases)
            guard let i = all.firstIndex(where: { $0 == binding.wrappedValue }) else { return }
            binding.wrappedValue = all[(i + 1) % all.count]
        }
    }

    /// A numeric stepper drawn as a TV Settings row that wraps at the top of its range.
    private func tvStep(_ binding: Binding<Double>, title: String, range: ClosedRange<Double>,
                        step: Double, format: (Double) -> String) -> some View {
        TVSettingsAction(title: title, value: format(binding.wrappedValue)) {
            let next = binding.wrappedValue + step
            binding.wrappedValue = next > range.upperBound ? range.lowerBound : next
        }
    }
    #endif
}
