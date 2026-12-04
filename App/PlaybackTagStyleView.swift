import SwiftUI
import TVCore

/// Settings › Playback › Video Tag Style (#3935): how the tags over the seek bar look (plain type, dark capsules or
/// colored capsules), their size, and which tags show, with a preview of them over a picture.
struct PlaybackTagStyleView: View {
    @StoredSetting(PlaybackTagStyle.lookKey) private var look = PlaybackTagStyle.Look.plain.rawValue
    @StoredSetting(PlaybackTagStyle.sizeKey) private var size = PlaybackTagStyle.Size.standard.rawValue
    @StoredSetting(PlaybackTagStyle.hiddenKey) private var hidden = ""

    private var style: PlaybackTagStyle {
        PlaybackTagStyle(look: .init(rawValue: look) ?? .plain, size: .init(rawValue: size) ?? .standard, hidden: PlaybackTagStyle.hidden(hidden))
    }

    private func shows(_ kind: PlaybackTagStyle.Kind) -> Binding<Bool> {
        Binding(get: { !style.hidden.contains(kind) }, set: { on in
            var kinds = style.hidden
            if on { kinds.remove(kind) } else { kinds.insert(kind) }
            hidden = PlaybackTagStyle.text(kinds)
        })
    }

    var body: some View {
        #if os(tvOS)
        TVSettingsSubpage(title: L10n.text("Video Tag Style"), hero: { PlaybackTagPreview(style: style).frame(width: 560) }) {
            TVSettingsSection {
                TVSettingsAction(title: L10n.text("Style"), value: style.look.title) { look = Self.next(style.look).rawValue }
                TVSettingsAction(title: L10n.text("Size"), value: style.size.title) { size = Self.next(style.size).rawValue }
            }
            TVSettingsSection(title: L10n.text("Tags")) {
                ForEach(PlaybackTagStyle.Kind.allCases) { kind in
                    TVSettingsToggle(title: kind.title, detail: kind.sample, isOn: shows(kind))
                }
            }
        }
        #else
        SettingsPage(title: L10n.text("Video Tag Style"), symbol: "tag", glassCards: true) {
            SettingsGroup {
                PlaybackTagPreview(style: style)
                    .accessibilityIdentifier("settings.tagStyle.preview")
                    .settingsCardRow()
            }
            SettingsGroup {
                Picker(selection: $look) {
                    ForEach(PlaybackTagStyle.Look.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    FormLabel(symbol: "paintpalette.fill", tint: .pink, title: L10n.text("Style"))
                }
                .accessibilityIdentifier("settings.tagStyle.look")
                .settingsCardRow()
                SettingsCardDivider()
                Picker(selection: $size) {
                    ForEach(PlaybackTagStyle.Size.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    FormLabel(symbol: "textformat.size", tint: .blue, title: L10n.text("Size"))
                }
                .accessibilityIdentifier("settings.tagStyle.size")
                .settingsCardRow()
            }
            SettingsGroup(title: L10n.text("Tags"), footer: L10n.text("Each tag shows only when the player knows it: a stream, for example, has no file size.")) {
                ForEach(Array(PlaybackTagStyle.Kind.allCases.enumerated()), id: \.element.id) { index, kind in
                    if index > 0 { SettingsCardDivider() }
                    Toggle(isOn: shows(kind)) {
                        FormLabel(symbol: Self.symbol(kind), tint: PlaybackTagRow.tint(kind), title: kind.title, subtitle: kind.sample)
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.tagStyle." + kind.rawValue)
                    .settingsCardRow()
                }
            }
        }
        #endif
    }

    static func symbol(_ kind: PlaybackTagStyle.Kind) -> String {
        switch kind {
        case .decoding: "cpu.fill"
        case .range: "sun.max.fill"
        case .codec: "film.fill"
        case .resolution: "rectangle.expand.vertical"
        case .frameRate: "speedometer"
        case .bitrate: "waveform"
        case .fileSize: "internaldrive.fill"
        }
    }

    static func next<T: CaseIterable & Equatable>(_ value: T) -> T where T.AllCases == [T] {
        let all = T.allCases
        let index = all.firstIndex(of: value) ?? 0
        return all[(index + 1) % all.count]
    }
}

/// The tags as the player draws them in `style`, at the bottom right of a dark picture.
struct PlaybackTagPreview: View {
    let style: PlaybackTagStyle
    var body: some View {
        let tags = style.shown(PlaybackTagStyle.samples)
        ZStack(alignment: .bottomTrailing) {
            LinearGradient(colors: [Color(red: 0.16, green: 0.22, blue: 0.32), Color(red: 0.05, green: 0.06, blue: 0.09)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if tags.isEmpty {
                Text(L10n.text("No Tags")).font(.callout).foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // On a narrow screen the row breaks in two rather than run off the picture.
                ViewThatFits(in: .horizontal) {
                    PlaybackTagRow(tags: tags, style: style).fixedSize()
                    VStack(alignment: .trailing, spacing: 8) {
                        PlaybackTagRow(tags: Array(tags.prefix((tags.count + 1) / 2)), style: style).fixedSize()
                        PlaybackTagRow(tags: Array(tags.dropFirst((tags.count + 1) / 2)), style: style).fixedSize()
                    }
                }
                .foregroundStyle(.white)
                .padding(12)
            }
        }
        .aspectRatio(16 / 7, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(.smooth(duration: 0.25), value: style)
        .accessibilityElement(children: .combine)
    }
}
