import SwiftUI
import TVCore
#if os(iOS)
import AVKit
#endif

/// Music Settings › Lyrics: how lyrics look in every player style (#4604, #5176), with a preview that follows each
/// change; Show Next Line (#4848); and Floating Lyrics (#5169) on the Mac, iPhone and iPad. Every option left alone keeps
/// each style's own look.
struct MusicLyricsSettingsView: View {
    @AppStorage(MusicLyricTranslation.key) private var showsTranslation = true

    var body: some View {
        @Bindable var look = MusicLyricsLook.shared
        #if os(tvOS)
        TVSettingsSubpage(title: L10n.text("Lyrics"), hero: { MusicLyricsPreview().frame(width: 620, height: 300) }) {
            TVSettingsSection(title: L10n.text("Appearance"), footer: Self.colorNote) {
                TVSettingsAction(title: L10n.text("Font"), value: fontValue) {
                    look.appearance.font = Self.cycle(MusicLyricsFace.offered.map(\.rawValue), after: look.face.rawValue)
                }
                TVSettingsAction(title: L10n.text("Text Size"), value: MusicLyricsStyle.title(look.appearance.scale)) {
                    look.appearance.scale = Self.cycle(MusicLyricsAppearance.scales, after: look.appearance.scale)
                }
                TVSettingsAction(title: L10n.text("Line Spacing"), value: MusicLyricsStyle.title(look.appearance.lineSpacing)) {
                    look.appearance.lineSpacing = Self.cycle(MusicLyricsAppearance.spacings, after: look.appearance.lineSpacing)
                }
                TVSettingsAction(title: L10n.text("Font Weight"), value: Self.weightTitle(look.appearance.weight)) {
                    look.appearance.weight = Self.cycle([""] + MusicLyricsAppearance.weights, after: look.appearance.weight)
                }
                TVSettingsAction(title: L10n.text("Text Alignment"), value: Self.alignmentTitle(look.appearance.alignment)) {
                    look.appearance.alignment = Self.cycle([""] + MusicLyricsAppearance.alignments, after: look.appearance.alignment)
                }
                colorAction(L10n.text("Sung Line Color"), \.sungColor)
                colorAction(L10n.text("Other Lines Color"), \.upcomingColor)
                colorAction(L10n.text("Word Highlight Color"), \.highlightColor)
            }
            TVSettingsSection(footer: Self.nextLineNote) {
                TVSettingsToggle(title: L10n.text("Show Next Line"), isOn: $look.appearance.showsNextLine)
            }
            TVSettingsSection(footer: Self.translationNote) {
                TVSettingsToggle(title: L10n.text("Show Lyrics Translation"), isOn: $showsTranslation)
            }
            if !look.appearance.isStandard {
                TVSettingsSection {
                    TVSettingsAction(title: L10n.text("Reset Lyrics Look")) { look.appearance = .standard }
                }
            }
        }
        #else
        MusicSheet(title: L10n.text("Lyrics"), symbol: "paintpalette") {
            Form {
                Section {
                    MusicLyricsPreview()
                        .frame(height: 210)
                        .listRowInsets(EdgeInsets())
                        .accessibilityIdentifier("music.lyricsLook.preview")
                } footer: {
                    Text(L10n.text("The preview uses the Standard player style. Colors you leave at Default keep each style's own."))
                }
                // Right under the preview, so its outer lines can be watched softening while the slider moves.
                if #available(iOS 18, macOS 15, *) {
                    Section {
                        MusicLyricsBlurRow(strength: $look.appearance.blurStrength)
                    } footer: {
                        Text(L10n.text("Softens the lines around the one being sung, in the Standard and Turntable styles. Off keeps every line sharp."))
                    }
                }
                Section {
                    Picker(selection: fontSelection) {
                        ForEach(MusicLyricsFace.offered) { Text($0.title).tag($0.rawValue) }
                    } label: {
                        HStack(spacing: 8) {
                            Text(L10n.text("Font"))
                            if look.face.isDownloading { ProgressView().appControlSize(.small) }
                        }
                    }
                    .accessibilityIdentifier("music.lyricsLook.font")
                    Picker(L10n.text("Text Size"), selection: $look.appearance.scale) {
                        ForEach(Self.withCurrent(MusicLyricsAppearance.scales, look.appearance.scale), id: \.self) {
                            Text(MusicLyricsStyle.title($0)).tag($0)
                        }
                    }
                    .accessibilityIdentifier("music.lyricsLook.size")
                    Picker(L10n.text("Line Spacing"), selection: $look.appearance.lineSpacing) {
                        ForEach(Self.withCurrent(MusicLyricsAppearance.spacings, look.appearance.lineSpacing), id: \.self) {
                            Text(MusicLyricsStyle.title($0)).tag($0)
                        }
                    }
                    .accessibilityIdentifier("music.lyricsLook.spacing")
                    Picker(L10n.text("Font Weight"), selection: $look.appearance.weight) {
                        ForEach([""] + MusicLyricsAppearance.weights, id: \.self) { Text(Self.weightTitle($0)).tag($0) }
                    }
                    .accessibilityIdentifier("music.lyricsLook.weight")
                    Picker(L10n.text("Text Alignment"), selection: $look.appearance.alignment) {
                        ForEach([""] + MusicLyricsAppearance.alignments, id: \.self) { Text(Self.alignmentTitle($0)).tag($0) }
                    }
                    .accessibilityIdentifier("music.lyricsLook.alignment")
                    colorRow(L10n.text("Sung Line Color"), \.sungColor, style: .white, id: "sung")
                    colorRow(L10n.text("Other Lines Color"), \.upcomingColor, style: .white.opacity(0.32), id: "upcoming")
                    colorRow(L10n.text("Word Highlight Color"), \.highlightColor, style: Color(look.appearance.sungColor ?? MusicLyricsColor(red: 1, green: 1, blue: 1)), id: "highlight")
                    if !look.appearance.isStandard {
                        Button(L10n.text("Reset Lyrics Look")) { withAnimation(.smooth) { look.appearance = .standard } }
                            .accessibilityIdentifier("music.lyricsLook.reset")
                    }
                } header: {
                    Text(L10n.text("Appearance"))
                } footer: {
                    Text(Self.colorNote)
                }
                Section {
                    Toggle(L10n.text("Show Next Line"), isOn: $look.appearance.showsNextLine).settingsSwitch()
                        .accessibilityIdentifier("music.lyricsLook.nextLine")
                } footer: {
                    Text(Self.nextLineNote)
                }
                Section {
                    Toggle(L10n.text("Show Lyrics Translation"), isOn: $showsTranslation).settingsSwitch()
                        .accessibilityIdentifier("music.lyricsLook.translation")
                } footer: {
                    Text(Self.translationNote)
                }
                MusicFloatingLyricsSection()
            }
            #if DEBUG
            // `-qaLyricsLookBottom 1` opens the page scrolled to its end, for screenshots.
            .defaultScrollAnchor(UserDefaults.standard.bool(forKey: "qaLyricsLookBottom") ? .bottom : nil)
            #endif
            #if os(macOS)
            .formStyle(.grouped)
            // Ideal, not minimum, height (#7773): a 640pt floor plus MusicSheet's header outgrew a
            // shorter window's sheet, which clipped the header — Done included — off the top.
            .frame(minWidth: 520, minHeight: 420, idealHeight: 640)
            #endif
        }
        #endif
    }

    /// The face in effect: a stored My Font whose file was removed shows as Default, the face actually
    /// used, instead of a picker with no matching option.
    private var fontSelection: Binding<String> {
        Binding(get: { MusicLyricsLook.shared.face.rawValue },
                set: { MusicLyricsLook.shared.appearance.font = $0 })
    }

    private var fontValue: String {
        let look = MusicLyricsLook.shared
        return look.face.title + (look.face.isDownloading ? " …" : "")
    }

    static func weightTitle(_ weight: String) -> String {
        switch weight {
        case "light": L10n.text("Lyrics Light")
        case "regular": L10n.text("Regular")
        case "medium": L10n.text("Lyrics Medium")
        case "semibold": L10n.text("Semibold")
        case "bold": L10n.text("Bold")
        default: L10n.text("Default")
        }
    }

    static func alignmentTitle(_ alignment: String) -> String {
        switch alignment {
        case "leading": L10n.text("Left")
        case "center": L10n.text("Center")
        case "trailing": L10n.text("Right")
        default: L10n.text("Default")
        }
    }

    static var colorNote: String {
        L10n.text("Word Highlight colors each word as it is sung, in lyrics timed word by word. Without it, the sung line lights up in its own color.")
    }
    static var nextLineNote: String {
        #if os(tvOS)
        L10n.text("Where lyrics show as one or two lines, the next line shows under the one being sung.")
        #else
        L10n.text("Where lyrics show as one or two lines, such as Studio on iPhone and the player under iPad pages, the next line shows under the one being sung.")
        #endif
    }
    static var translationNote: String {
        L10n.text("Shows translated lyrics under each line when the song's lyrics include a translation.")
    }

    /// The listed values, and the saved one if it isn't among them, so a picker never shows blank.
    private static func withCurrent(_ values: [Double], _ current: Double) -> [Double] {
        values.contains(current) ? values : (values + [current]).sorted()
    }

    private static func cycle<T: Equatable>(_ values: [T], after current: T) -> T {
        guard let index = values.firstIndex(of: current) else { return values.first ?? current }
        return values[(index + 1) % values.count]
    }

    #if os(tvOS)
    /// Apple TV has no colour well: Default, then the presets in turn.
    private func colorAction(_ title: String, _ key: WritableKeyPath<MusicLyricsAppearance, MusicLyricsColor?>) -> some View {
        let look = MusicLyricsLook.shared
        let current = look.appearance[keyPath: key]
        return TVSettingsAction(title: title, value: current.map(Self.name) ?? L10n.text("Default")) {
            let choices: [MusicLyricsColor?] = [nil] + MusicLyricsColor.presets.map { Optional($0) }
            look.appearance[keyPath: key] = Self.cycle(choices, after: current)
        }
    }
    #else
    private func colorRow(_ title: String, _ key: WritableKeyPath<MusicLyricsAppearance, MusicLyricsColor?>,
                          style: Color, id: String) -> some View {
        let look = MusicLyricsLook.shared
        let current = look.appearance[keyPath: key]
        return HStack(spacing: 12) {
            ColorPicker(selection: Binding(get: { current.map(Color.init) ?? style },
                                           set: { look.appearance[keyPath: key] = MusicLyricsColor($0) }),
                        supportsOpacity: true) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(current == nil ? L10n.text("Default") : Self.name(current!)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("music.lyricsLook.color." + id)
            if current != nil {
                Button(L10n.text("Default")) { look.appearance[keyPath: key] = nil }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("music.lyricsLook.color." + id + ".default")
            }
        }
    }
    #endif

    /// A preset's name, or its hex value.
    static func name(_ color: MusicLyricsColor) -> String {
        let names = [L10n.text("White"), L10n.text("Yellow"), L10n.text("Orange"), L10n.text("Pink"), L10n.text("Red"),
                     L10n.text("Purple"), L10n.text("Blue"), L10n.text("Green"), L10n.text("Gray"), L10n.text("Black")]
        if let index = MusicLyricsColor.presets.firstIndex(of: color), names.indices.contains(index) { return names[index] }
        return String(color.hex.dropLast(color.alpha >= 1 ? 2 : 0))
    }
}

#if !os(tvOS)
/// Lyrics Blur (#8405): how soft the lines around the one being sung are in Now Playing, from Off to twice the original
/// blur, which stays the default. The slider sits between a sharp dot and a soft one, so its ends read without words;
/// each step ticks, and the preview above blurs its outer lines to match.
private struct MusicLyricsBlurRow: View {
    @Binding var strength: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                FormLabel(symbol: "music.note", tint: .pink, title: L10n.text("Lyrics Blur"))
                Spacer()
                Text(Self.title(strength)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $strength, in: MusicLyricsAppearance.blurStrengths, step: MusicLyricsAppearance.blurStep) {
                Text(L10n.text("Lyrics Blur"))
            } minimumValueLabel: {
                dot(blur: 0)
            } maximumValueLabel: {
                dot(blur: 1.6)
            }
            .labelsHidden()
            .accessibilityLabel(L10n.text("Lyrics Blur"))
            .accessibilityValue(Self.title(strength))
            .accessibilityIdentifier("music.lyricsLook.blur")
        }
        .sensoryFeedback(.selection, trigger: strength)
    }

    private func dot(blur: CGFloat) -> some View {
        Image(systemName: "circle.fill").font(.system(size: 9)).foregroundStyle(.secondary).blur(radius: blur)
            .frame(width: 18, height: 18).accessibilityHidden(true)
    }

    /// Off, Default (the original blur), or a percentage of it.
    static func title(_ strength: Double) -> String {
        if strength == 0 { return L10n.text("Off") }
        if strength == MusicLyricsAppearance.standardBlurStrength { return L10n.text("Default") }
        return MusicLyricsStyle.title(strength)
    }
}

/// Floating Lyrics (#5169): a window over other apps on the Mac; Picture in Picture on iPhone and iPad.
struct MusicFloatingLyricsSection: View {
    var body: some View {
        @Bindable var look = MusicLyricsLook.shared
        Section {
            Toggle(L10n.text("Floating Lyrics"), isOn: $look.floating.enabled).settingsSwitch()
                .accessibilityIdentifier("music.floatingLyrics")
                #if os(iOS)
                .disabled(!AVPictureInPictureController.isPictureInPictureSupported())
                #endif
            if look.floating.enabled {
                Toggle(L10n.text("Two Lines"), isOn: $look.floating.twoLines).settingsSwitch()
                    .accessibilityIdentifier("music.floatingLyrics.twoLines")
                #if os(macOS)
                Toggle(L10n.text("Lock Floating Lyrics"), isOn: $look.floating.locked).settingsSwitch()
                    .accessibilityIdentifier("music.floatingLyrics.locked")
                #endif
            }
        } header: {
            Text(L10n.text("Floating Lyrics"))
        } footer: {
            #if os(macOS)
            Text(L10n.text("Shows the lyrics in a window above other apps while a song plays. Drag it where you like; locked, clicks go through it. Also in the song's More menu."))
            #else
            if AVPictureInPictureController.isPictureInPictureSupported() {
                Text(L10n.text("Shows the lyrics in Picture in Picture when you leave Yingxia while a song plays. It doesn't start while a video plays, and draws only when the line changes."))
            } else {
                Text(L10n.text("This device doesn't support Picture in Picture."))
            }
            #endif
        }
    }
}
#endif

/// Three lines as Standard's Now Playing shows them, the middle one sung word by word, in the listener's face, size,
/// spacing, colours and blur. It loops while on screen; with Reduce Motion it holds the line half sung, and like Now
/// Playing then draws every line sharp.
struct MusicLyricsPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let lyrics = MusicLyrics.preview([L10n.text("The city lights fall like the rain"),
                                              L10n.text("Every word lights up as it is sung"),
                                              L10n.text("And the next line waits below")])
    #if os(tvOS)
    private let base: CGFloat = 30
    #else
    private let base: CGFloat = 22
    #endif

    var body: some View {
        let look = MusicLyricsLook.shared
        let size = base * look.scale
        let lit = look.sung(.white), rest = look.upcoming(.white.opacity(0.32))
        let soft = softness(look, size: size)
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 40)
            let alignment = look.pickedAlignment ?? .leading
            VStack(alignment: alignment.horizontal, spacing: size * 0.8 * look.lineSpacing) {
                Text(lyrics.lines[0].text).font(look.font(size: size, weight: .bold)).foregroundStyle(rest).blur(radius: soft)
                    .multilineTextAlignment(alignment.text)
                    .frame(maxWidth: .infinity, alignment: alignment.frame)
                MusicLyricsPreviewLine(line: lyrics.lines[1], size: size, width: width, lit: lit,
                                       highlight: look.highlight, reduceMotion: reduceMotion, faceKey: look.faceKey,
                                       font: look.lineFont(size: size), alignment: alignment)
                Text(lyrics.lines[2].text).font(look.font(size: size, weight: .bold)).foregroundStyle(rest).blur(radius: soft)
                    .multilineTextAlignment(alignment.text)
                    .frame(maxWidth: .infinity, alignment: alignment.frame)
            }
            .animation(.smooth(duration: 0.25), value: soft)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 20)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
        }
        .background(LinearGradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.32), Color(red: 0.05, green: 0.06, blue: 0.1)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(.rect(cornerRadius: 12))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Visual Preview"))
    }
}

extension MusicLyricsPreview {
    /// Match Now Playing: only spring lyrics blur the surrounding lines.
    private func softness(_ look: MusicLyricsLook, size: CGFloat) -> CGFloat {
        #if os(tvOS)
        0
        #else
        guard #available(iOS 18, macOS 15, *), !reduceMotion else { return 0 }
        return CGFloat(look.appearance.springBlurRadius(distance: 1, size: Double(size)))
        #endif
    }
}

/// The preview's sung line: the same CoreText sweep as Now Playing, on a three-second loop of its own.
private struct MusicLyricsPreviewLine: View {
    let line: MusicLyricLine
    let size: CGFloat
    let width: CGFloat
    let lit: Color
    let highlight: Color?
    let reduceMotion: Bool
    let faceKey: String
    let font: CTFont?
    var alignment: MusicLyricAlignment = .leading
    @State private var start = Date()

    var body: some View {
        let drawing = MusicLyricDrawing(line: line, fontSize: size, width: width, alignment: alignment, font: font)
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { context in
            let elapsed = context.date.timeIntervalSince(start).truncatingRemainder(dividingBy: 3.6)
            let time = reduceMotion ? line.time + 1.2 : line.time + min(elapsed, 3)
            Canvas { canvas, _ in
                let color = lit.resolve(in: canvas.environment).cgColor
                let sweep = highlight?.resolve(in: canvas.environment).cgColor
                canvas.withCGContext { cg in
                    drawing.draw(in: cg, time: time, active: true, color: color, sweep: sweep, reduceMotion: reduceMotion)
                }
            }
        }
        .frame(width: width, height: drawing.height, alignment: alignment.frame)
        .id(faceKey)
    }
}
