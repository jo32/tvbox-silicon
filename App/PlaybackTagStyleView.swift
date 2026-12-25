import SwiftUI
import TVCore

/// Settings › Playback › Video Tag Style (#3935): how the tags over the seek bar look (plain type, dark capsules,
/// colored capsules or a badge pack's pictures, #6001), their size, and which tags show, with a preview of them
/// over a picture. The badge pack's address is kept whichever look is picked, and editable only for badges, as is
/// the switch that takes the glass tile from behind each badge (#6480).
struct PlaybackTagStyleView: View {
    @StoredSetting(PlaybackTagStyle.lookKey) private var look = PlaybackTagStyle.Look.badges.rawValue
    @StoredSetting(PlaybackTagStyle.sizeKey) private var size = PlaybackTagStyle.Size.standard.rawValue
    @StoredSetting(PlaybackTagStyle.hiddenKey) private var hidden = ""
    @StoredSetting(BadgePack.addressKey) private var badgePack = BadgePack.defaultAddress
    /// The packs kept to switch between (#6386).
    @StoredSetting(BadgePack.savedKey) private var savedPacks = ""
    /// Glass behind each badge (#6480); read through `PlaybackTagStyle.badgeBackground`, as the player reads it.
    @StoredSetting(PlaybackTagStyle.badgeBackgroundKey) private var badgeBackground = true
    /// Whether the pack at the address loads: how many badges it has, or that it can't be read.
    @State private var packStatus = ""
    /// The pack's badges for the preview's tags.
    @State private var packBadges: [BadgePack.Badge] = []
    /// Bumped by Refresh Badge Pack (#6386): the pack is fetched again without leaving the page, for a pack
    /// whose pictures failed to load or whose file changed at the same address.
    @State private var packRefresh = 0

    private var packFooter: String {
        let about = L10n.text("A badge pack is a JSON file of patterns and pictures, as UZN and Rex use. Its badges show in place of the tags when the style above is Badges.")
            + "\n" + L10n.text("Turn off Badge Background to show each badge's picture alone, without the glass behind it.")
        return packStatus.isEmpty ? about : packStatus + "\n" + about
    }

    /// Reads the pack again after the address changes (after a pause, while it is typed).
    private func checkPack() async {
        // A task cancelled before it starts must not write status or fetch.
        guard !Task.isCancelled else { return }
        // Only the badges look shows the pack; the other looks must not
        // fetch it. `packBadges` stays as a cache for switching back, and
        // the preview is passed no badges outside the badges look.
        guard style.look == .badges else {
            packStatus = ""
            return
        }
        let address = badgePack.trimmingCharacters(in: .whitespacesAndNewlines)
        packStatus = ""
        packBadges = []
        guard !address.isEmpty else { return }
        guard let url = URL(string: address), url.scheme?.hasPrefix("http") == true else {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            packStatus = L10n.text("This badge pack can't be read.")
            return
        }
        // The saved copy first (#8073): the preview used to wait for a fresh
        // fetch of the whole pack — through the relay, on a slow network a
        // long wait with plain tags showing — even though the player was
        // already drawing this same pack from its saved copy. The fetch
        // still runs below and replaces what is shown if the pack changed.
        var showingSaved = false
        if let saved = await BadgePacks.shared.saved(url) {
            guard !Task.isCancelled else { return }
            await show(saved)
            guard !Task.isCancelled else { return }
            showingSaved = true
        }
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        // A pack can take a while on a slow network: say it is on its way,
        // unless the saved copy is already showing.
        if !showingSaved { packStatus = L10n.text("Loading…") }
        await BadgePacks.shared.refresh(url)
        guard !Task.isCancelled else { return }
        if let pack = await BadgePacks.shared.saved(url) {
            guard !Task.isCancelled else { return }
            await show(pack)
        } else {
            packStatus = L10n.text("This badge pack can't be read.")
            packBadges = []
        }
    }

    /// Fetches the pack and its pictures again: the ones already drawn are kept in memory by address, and a picture that
    /// changed there would stay the old one until the app restarts.
    private func refreshPack() {
        PlaybackBadgeRow.forget(packBadges.map(\.image))
        packRefresh += 1
    }

    /// Shows `pack` in the preview: its badge count, and its badges for the sample tags.
    private func show(_ pack: BadgePack) async {
        guard !Task.isCancelled else { return }
        packStatus = L10n.text("%@ badges", String(pack.count))
        let text = BadgePack.text(episode: nil, line: nil, address: nil, tags: PlaybackTagStyle.samples.map(\.text), sound: "E-AC-3 5.1")
        let badges = await Task.detached(priority: .utility) { pack.badges(for: text) }.value
        guard !Task.isCancelled else { return }
        packBadges = badges
    }

    private var style: PlaybackTagStyle {
        // The look in force, not just the saved one: before badges were a look, no saved look meant the default
        // pack's badges, and a cleared address meant the plain tags (PlaybackTagStyle.look). Reading the two
        // settings here is what redraws this page when either changes; the badges' tiles likewise.
        _ = look; _ = badgePack; _ = badgeBackground
        let effective = PlaybackTagStyle.look(stored: UserDefaults.standard.string(forKey: PlaybackTagStyle.lookKey),
                                               badgeAddress: UserDefaults.standard.string(forKey: BadgePack.addressKey))
        return PlaybackTagStyle(look: effective, size: .init(rawValue: size) ?? .standard, hidden: PlaybackTagStyle.hidden(hidden),
                                badgeBackground: PlaybackTagStyle.badgeBackground(UserDefaults.standard.object(forKey: PlaybackTagStyle.badgeBackgroundKey)))
    }

    /// The badges' tiles as the player draws them: a value a switch can't hold shows on here too, and flipping
    /// the switch saves a real on or off over it.
    private var badgeBackgroundBinding: Binding<Bool> {
        Binding(get: { style.badgeBackground }, set: { badgeBackground = $0 })
    }

    /// The pack is fetched only in the badges look, so a look switch must
    /// rerun (and cancel) the fetch task just as an address change does.
    private var packTaskID: String { "\(style.look.rawValue)\n\(badgePack)\n\(packRefresh)" }

    /// Picking a look saves it; the badge pack's address stays for when badges are picked again (#6001).
    private var lookBinding: Binding<String> {
        Binding(get: { style.look.rawValue }, set: { look = $0 })
    }

    /// The pack's address, editable only in the badges look, which an edit saves. With no look ever picked, the look in
    /// force came from the address: clearing it to type another turned the look plain and locked the field (#9549).
    private var addressBinding: Binding<String> {
        Binding(get: { badgePack }, set: { address in
            look = PlaybackTagStyle.Look.badges.rawValue
            badgePack = address.trimmingCharacters(in: .whitespacesAndNewlines)
        })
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
        TVSettingsSubpage(title: L10n.text("Video Tag Style"), hero: { PlaybackTagPreview(style: style, badges: style.look == .badges ? packBadges : []).frame(width: 560) }) {
            TVSettingsSection {
                TVSettingsAction(title: L10n.text("Style"), value: style.look.title) { look = Self.next(style.look).rawValue }
                TVSettingsAction(title: L10n.text("Size"), value: style.size.percentTitle) { size = Self.next(style.size).rawValue }
                    .accessibilityValue(style.size.percentTitle)
            }
            TVSettingsSection(title: L10n.text("Tags")) {
                ForEach(PlaybackTagStyle.Kind.allCases) { kind in
                    TVSettingsToggle(title: kind.title, detail: kind.sample, isOn: shows(kind))
                }
            }
            TVSettingsSection(title: L10n.text("Badge Pack"), footer: packFooter) {
                TVSettingsField(title: L10n.text("Badge Pack URL"), text: addressBinding, emptyValue: L10n.text("Off"))
                    .disabled(style.look != .badges)
                TVSettingsToggle(title: L10n.text("Badge Background"), isOn: badgeBackgroundBinding)
                    .disabled(style.look != .badges)
                TVSettingsAction(title: L10n.text("Refresh Badge Pack"), action: refreshPack)
                    .disabled(style.look != .badges || badgePack.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .task(id: packTaskID) { await checkPack() }
        #else
        SettingsPage(title: L10n.text("Video Tag Style"), symbol: "tag", glassCards: true) {
            SettingsGroup {
                PlaybackTagPreview(style: style, badges: style.look == .badges ? packBadges : [])
                    .accessibilityIdentifier("settings.tagStyle.preview")
            }
            SettingsGroup {
                Picker(selection: lookBinding) {
                    ForEach(PlaybackTagStyle.Look.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    FormLabel(symbol: "paintpalette.fill", tint: .pink, title: L10n.text("Style"))
                }
                .accessibilityIdentifier("settings.tagStyle.look")
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent {
                        Text(style.size.percentTitle).monospacedDigit().foregroundStyle(.secondary)
                    } label: {
                        FormLabel(symbol: "textformat.size", tint: .blue, title: L10n.text("Size"))
                    }
                    Slider(value: Binding(get: { style.size.percentage },
                                          set: { size = PlaybackTagStyle.Size.nearest(to: $0).rawValue }),
                           in: PlaybackTagStyle.Size.percentageRange, step: PlaybackTagStyle.Size.percentageStep) {
                        Text(L10n.text("Size"))
                    }
                    .labelsHidden()
                    .accessibilityValue(style.size.percentTitle)
                    .accessibilityIdentifier("settings.tagStyle.size")
                }
            }
            SettingsGroup(title: L10n.text("Tags"), footer: L10n.text("Each tag shows only when the player knows it: a stream, for example, has no file size.")) {
                ForEach(PlaybackTagStyle.Kind.allCases) { kind in
                    Toggle(isOn: shows(kind)) {
                        FormLabel(symbol: Self.symbol(kind), tint: PlaybackTagRow.tint(kind), title: kind.title, subtitle: kind.sample)
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("settings.tagStyle." + kind.rawValue)
                }
            }
            SettingsGroup(title: L10n.text("Badge Pack"), footer: packFooter) {
                TextField(L10n.text("Badge Pack URL"), text: addressBinding,
                          prompt: Text(L10n.text("Badge Pack URL")))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never).keyboardType(.URL)
                    #endif
                    .disabled(style.look != .badges)
                    .accessibilityIdentifier("settings.tagStyle.badgePack")
                packChoices
                Toggle(isOn: badgeBackgroundBinding) {
                    FormLabel(symbol: "rectangle.stack.fill", tint: .indigo, title: L10n.text("Badge Background"))
                }
                .settingsSwitch()
                .disabled(style.look != .badges)
                .accessibilityIdentifier("settings.tagStyle.badgeBackground")
                Button(action: refreshPack) {
                    FormLabel(symbol: "arrow.clockwise", tint: .teal, title: L10n.text("Refresh Badge Pack"))
                }
                .disabled(style.look != .badges || badgePack.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("settings.tagStyle.badgePackRefresh")
            }
        }
        .task(id: packTaskID) { await checkPack() }
        #endif
    }

    #if !os(tvOS)
    /// The packs kept, the default one first: a tap uses one, the trash forgets it. The pack in use stays in use when forgotten.
    @ViewBuilder private var packChoices: some View {
        let kept = BadgePack.saved(savedPacks)
        if !kept.isEmpty {
            ForEach([BadgePack.defaultAddress] + kept, id: \.self) { address in
                HStack(spacing: 10) {
                    Button { addressBinding.wrappedValue = address } label: {
                        HStack(spacing: 10) {
                            Image(systemName: address == badgePack ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(address == badgePack ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.tertiary))
                            Text(address == BadgePack.defaultAddress ? L10n.text("Default") : address)
                                .font(.callout).lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(address == badgePack ? .isSelected : [])
                    if address != BadgePack.defaultAddress {
                        Button { withAnimation(ContinuousMotion.rows) { savedPacks = BadgePack.removing(address, from: savedPacks) } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                            .help(L10n.text("Remove")).accessibilityLabel(L10n.text("Remove"))
                    }
                }
                .disabled(style.look != .badges)
            }
        }
        Button { withAnimation(ContinuousMotion.rows) { savedPacks = BadgePack.saving(badgePack, in: savedPacks) } } label: {
            FormLabel(symbol: "square.stack.3d.up.fill", tint: .orange, title: L10n.text("Save This Badge Pack"))
        }
        .disabled(style.look != .badges || BadgePack.saving(badgePack, in: savedPacks) == savedPacks)
        .accessibilityIdentifier("settings.tagStyle.badgePackSave")
    }
    #endif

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
    /// A badge pack's pictures for the sample tags, shown in their place.
    var badges: [BadgePack.Badge] = []
    var body: some View {
        let tags = style.shown(PlaybackTagStyle.samples)
        ZStack(alignment: .bottomTrailing) {
            LinearGradient(colors: [Color(red: 0.16, green: 0.22, blue: 0.32), Color(red: 0.05, green: 0.06, blue: 0.09)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if !badges.isEmpty {
                PlaybackBadgeRow(badges: badges, tags: tags, style: style)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(12)
            } else if tags.isEmpty {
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
        // A look switch replaces the row's structure (plain text, capsules,
        // badge pictures) and its spacing; animating it interpolates the
        // tags' positions while the new capsules already have their full
        // padded width, so neighbouring capsules overlap mid-animation.
        // Switch looks instantly; size and shown tags still animate.
        .animation(.smooth(duration: 0.25), value: style.size)
        .animation(.smooth(duration: 0.25), value: style.hidden)
        .animation(nil, value: style.look)
        .accessibilityElement(children: .combine)
    }
}
