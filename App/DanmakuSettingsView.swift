import SwiftUI
import TVCore

/// Settings › Danmaku (#768, #789, #924): every choice about bullet comments on one page, as Subtitle Style is for
/// subtitles. A picture with sample comments crossing it sits on top, drawn by the player's own renderer
/// (`DanmakuCanvas`), so each change shows there at once. The keys are the ones the player's danmaku menus and its
/// Danmaku Settings sheet set, and they apply to every track (matched or imported comments, Bilibili videos, live
/// rooms), including one that is playing. The service rows are `DanmakuServiceSettings`, shared with that sheet.
struct DanmakuSettingsView: View {
    var body: some View {
        #if os(tvOS)
        TVDanmakuSettingsPage()
        #else
        FormDanmakuSettingsPage()
        #endif
    }
}

/// The look and filters as stored, under the keys `DanmakuCanvas` and the player's menus read.
struct DanmakuSettings: DynamicProperty {
    @AppStorage(DanmakuArea.key) var area = DanmakuArea.standard
    @AppStorage(DanmakuStyle.fontSizeKey) var fontSize = DanmakuStyle.standardFontSize
    @AppStorage(DanmakuStyle.opacityKey) var opacity = DanmakuStyle.standardOpacity
    @AppStorage(DanmakuStyle.speedKey) var speed = DanmakuStyle.standardSpeed
    @AppStorage(DanmakuStyle.scrollKey) var scrolling = true
    @AppStorage(DanmakuStyle.topKey) var top = true
    @AppStorage(DanmakuStyle.bottomKey) var bottom = true
    @AppStorage(DanmakuFilter.colorsKey) var colors = true
    @AppStorage(DanmakuFilter.wordsKey) var storedWords = ""
    @AppStorage(DanmakuStyle.spacingKey) var spacing = DanmakuStyle.standardSpacing
    @AppStorage(DanmakuDensity.key) var density = DanmakuDensity.standard
    @AppStorage(DanmakuStyle.scriptKey) var script = DanmakuStyle.standardScript
    @AppStorage(DanmakuFancy.key) var fancy = false
    @AppStorage(DanmakuFancy.ratioKey) var fancyRatio = DanmakuFancy.standardRatio

    var words: [String] { DanmakuFilter.words(storedWords) }

    func add(_ word: String) {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, !words.contains(word) else { return }
        storedWords = DanmakuFilter.stored(words + [word])
    }

    func remove(_ word: String) { storedWords = DanmakuFilter.stored(words.filter { $0 != word }) }

    /// The speeds offered, slowest first, and the place of the stored one among them.
    var speeds: [Double] { DanmakuStyle.speeds(including: speed) }
    var speedIndex: Int { speeds.firstIndex { abs($0 - DanmakuStyle.clampedSpeed(speed)) < 0.001 } ?? 0 }

    /// Every choice a preset writes, as stored; blocked words and the service are not part of it.
    var values: DanmakuPreset.Values {
        DanmakuPreset.Values(area: area, fontSize: fontSize, opacity: opacity, speed: speed,
                             scrolling: scrolling, top: top, bottom: bottom, colors: colors,
                             spacing: DanmakuStyle.lineSpacing(spacing), density: density)
    }

    /// The preset the choices are exactly, or nil for a mix of the viewer's own (Custom, #10105).
    var preset: DanmakuPreset? { DanmakuPreset.matching(values) }

    func apply(_ preset: DanmakuPreset) {
        let values = preset.values
        area = values.area; fontSize = values.fontSize; opacity = values.opacity; speed = values.speed
        scrolling = values.scrolling; top = values.top; bottom = values.bottom; colors = values.colors
        spacing = values.spacing; density = values.density
    }

    /// The look and the kinds shown are as they come; blocked words and the service are not part of it.
    var isStandard: Bool { preset == .standard }

    func reset() { apply(.standard) }

    static var presetNote: String {
        L10n.text("A preset sets the area, size, opacity, speed, spacing, density and comment types together. Changing any of them makes it Custom.")
    }
    static var colorsNote: String { L10n.text("Turn off Colored Comments to draw every comment in white, which stays readable over bright pictures.") }
    static var fancyNote: String {
        L10n.text("Fancy Comments draws some of them as a badge, a meteor, a glitch, a comic burst or a sheet of ice.")
    }
    static var wordsNote: String {
        L10n.text("Comments containing any of these words are hidden in every video. Put a pattern between slashes, like /^哈+$/, to match it as a regular expression.")
    }
    static var densityNote: String {
        L10n.text("Fewer and Fewest hide a comment repeated within a few seconds and let fewer comments start scrolling each second.")
    }
    static var appliesNote: String { L10n.text("Applies to comments in every video, including one that is playing.") }
}

/// The Subtitle Style picture with sample comments crossing it, over and over. For a moment after the area changes, a
/// frame shows what it covers. (A sample subtitle under them read as a glitch where bottom comments crossed it.)
struct DanmakuPreview: View {
    var cornerRadius: CGFloat = 12
    @AppStorage(DanmakuArea.key) private var area = DanmakuArea.standard
    @AppStorage(DanmakuStyle.fontSizeKey) private var fontSize = DanmakuStyle.standardFontSize
    @AppStorage(DanmakuStyle.opacityKey) private var opacity = DanmakuStyle.standardOpacity
    @AppStorage(DanmakuStyle.spacingKey) private var spacing = DanmakuStyle.standardSpacing
    @State private var start = Date()
    @State private var showsArea = false
    @State private var appeared = false
    /// A 720p screen: comments are 4% of its height, as over any video playing full screen.
    private static let screen = CGSize(width: 1280, height: 720)

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                SubtitleScene()
                if showsArea {
                    let frame = DanmakuEngine.areaFrame(in: Self.screen, area: area, textScale: DanmakuStyle.textScale(fontSize), spacing: spacing)
                    let shrink = size.width / Self.screen.width
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Brand.amber.opacity(0.12))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Brand.amber, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                        .frame(width: max(0, size.width - 8), height: frame.height * shrink)
                        .offset(x: 4, y: frame.minY * shrink)
                        .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            // Drawn on a full-size screen and shrunk: comments are sized from the screen with a smallest size, so drawn
            // on the small picture itself they came out far larger, and fewer rows fit, than over a video playing.
            .overlay(alignment: .topLeading) {
                DanmakuCanvas(comments: DanmakuSamples.comments, revision: DanmakuSamples.revision, opacity: opacity) {
                    Date().timeIntervalSince(start).truncatingRemainder(dividingBy: DanmakuSamples.length)
                }
                .frame(width: Self.screen.width, height: Self.screen.height)
                .scaleEffect(size.width / Self.screen.width, anchor: .topLeading)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Danmaku"))
        .accessibilityValue(area.title)
        .task(id: area) {
            guard appeared else { appeared = true; return }
            withAnimation(.easeOut(duration: 0.2)) { showsArea = true }
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.4)) { showsArea = false }
        }
    }
}

/// Comments for the preview: everyday ones, two a second, a few in Bilibili's colours, a few pinned to the top or
/// the bottom, looping.
enum DanmakuSamples {
    static let revision = "preview"
    static let length = 60.0
    static let comments: [Danmaku] = {
        let texts = [
            L10n.text("Here it comes!"), L10n.text("This scene is incredible"), L10n.text("Hahahahaha"),
            L10n.text("Third time watching"), L10n.text("The music is so good"), L10n.text("Plot twist!"),
            L10n.text("Classic moment"), L10n.text("Welcome back, everyone"), L10n.text("Who else is watching tonight?"),
        ]
        let colors: [UInt32] = [0xFE0302, 0xFFD302, 0x00CD00, 0x89D5FF, 0xCC0273, 0xFF7204]
        return (0..<Int(length * 2)).map { index in
            let position: Danmaku.Position = index % 13 == 4 ? .top : index % 13 == 10 ? .bottom : .scroll
            let color = index % 4 == 1 ? colors[(index / 4) % colors.count] : 0xFFFFFF
            return Danmaku(time: Double(index) / 2 + 0.2, position: position, color: color, text: texts[(index * 7) % texts.count])
        }
    }()
}

#if !os(tvOS)
// MARK: iPhone, iPad and Mac

/// The preview pinned over a settings form, as on Subtitle Style.
private struct FormDanmakuSettingsPage: View {
    private let settings = DanmakuSettings()
    @State private var newWord = ""

    var body: some View {
        Form {
            Group {
                SettingsCardSection {
                    Picker(selection: Binding(get: { settings.preset },
                                              set: { if let preset = $0 { settings.apply(preset) } })) {
                        ForEach(DanmakuPreset.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                        if settings.preset == nil {
                            Text(L10n.text("Custom")).tag(DanmakuPreset?.none)
                        }
                    } label: {
                        FormLabel(symbol: "slider.horizontal.3", tint: .teal, title: L10n.text("Preset"))
                    }
                    .accessibilityIdentifier("danmaku.preset")
                    Picker(selection: settings.$area) {
                        ForEach(DanmakuArea.allCases, id: \.self) { Text($0.title).tag($0) }
                    } label: {
                        // "Danmaku Area" beside "Top Three Quarters" put the value on a line of its own on iPhone.
                        FormLabel(symbol: "rectangle.tophalf.inset.filled", tint: .teal, title: L10n.text("Area"))
                    }
                    slider(symbol: "textformat.size", tint: .orange, title: L10n.text("Text Size"), value: DanmakuStyle.sizeTitle(settings.fontSize)) {
                        Slider(value: settings.$fontSize, in: DanmakuStyle.fontSizeRange, step: 2) {
                            Text(L10n.text("Text Size"))
                        } minimumValueLabel: {
                            Image(systemName: "textformat.size.smaller").accessibilityLabel(L10n.text("Smaller"))
                        } maximumValueLabel: {
                            Image(systemName: "textformat.size.larger").accessibilityLabel(L10n.text("Larger"))
                        }
                    }
                    slider(symbol: "circle.lefthalf.filled", tint: .indigo, title: L10n.text("Opacity"), value: DanmakuStyle.percent(settings.opacity)) {
                        Slider(value: settings.$opacity, in: 0.2...1, step: 0.05) {
                            Text(L10n.text("Opacity"))
                        } minimumValueLabel: {
                            Image(systemName: "circle.dotted")
                        } maximumValueLabel: {
                            Image(systemName: "circle.fill")
                        }
                    }
                    slider(symbol: "speedometer", tint: .green, title: L10n.text("Scroll Speed"), value: DanmakuStyle.speedTitle(settings.speed)) {
                        Slider(value: speedStep, in: 0...Double(settings.speeds.count - 1), step: 1) {
                            Text(L10n.text("Scroll Speed"))
                        } minimumValueLabel: {
                            Image(systemName: "tortoise.fill")
                        } maximumValueLabel: {
                            Image(systemName: "hare.fill")
                        }
                    }
                    Picker(selection: Binding(get: { DanmakuStyle.lineSpacing(settings.spacing) }, set: { settings.spacing = $0 })) {
                        ForEach(DanmakuStyle.spacings, id: \.self) { Text(DanmakuStyle.spacingTitle($0)).tag($0) }
                    } label: {
                        FormLabel(symbol: "arrow.up.and.down", tint: .orange, title: L10n.text("Line Spacing"))
                    }
                    Picker(selection: settings.$density) {
                        ForEach(DanmakuDensity.allCases, id: \.self) { Text($0.title).tag($0) }
                    } label: {
                        FormLabel(symbol: "line.3.horizontal.decrease", tint: .teal, title: L10n.text("Density"))
                    }
                    Picker(selection: settings.$script) {
                        Text(L10n.text("Original Text")).tag(NovelScript.original)
                        Text(L10n.text("Traditional")).tag(NovelScript.traditional)
                        Text(L10n.text("Simplified")).tag(NovelScript.simplified)
                    } label: {
                        FormLabel(symbol: "character.book.closed", tint: .indigo, title: L10n.text("Chinese Script"))
                    }
                    .accessibilityIdentifier("danmaku.script")
                } header: {
                    Text(L10n.text("Display"))
                } footer: {
                    Text(DanmakuSettings.presetNote + " " + DanmakuSettings.densityNote)
                }
                SettingsCardSection {
                    Toggle(isOn: settings.$scrolling) {
                        FormLabel(symbol: "arrow.left", tint: .blue, title: L10n.text("Scrolling Comments"))
                    }
                    .settingsSwitch()
                    Toggle(isOn: settings.$top) {
                        FormLabel(symbol: "arrow.up.to.line", tint: .blue, title: L10n.text("Top Comments"))
                    }
                    .settingsSwitch()
                    Toggle(isOn: settings.$bottom) {
                        FormLabel(symbol: "arrow.down.to.line", tint: .blue, title: L10n.text("Bottom Comments"))
                    }
                    .settingsSwitch()
                    Toggle(isOn: settings.$colors) {
                        FormLabel(symbol: "paintpalette.fill", tint: .purple, title: L10n.text("Colored Comments"))
                    }
                    .settingsSwitch()
                    Toggle(isOn: settings.$fancy) {
                        FormLabel(symbol: "sparkles", tint: .pink, title: L10n.text("Fancy Comments"))
                    }
                    .settingsSwitch()
                    .accessibilityIdentifier("danmaku.fancy")
                    if settings.fancy {
                        Picker(selection: Binding(get: { DanmakuFancy.clampedRatio(settings.fancyRatio) },
                                                  set: { settings.fancyRatio = $0 })) {
                            ForEach(DanmakuFancy.ratios, id: \.self) { Text(DanmakuStyle.percent($0)).tag($0) }
                        } label: {
                            FormLabel(symbol: "line.3.horizontal.decrease", tint: .pink, title: L10n.text("How Many Are Fancy"))
                        }
                        .accessibilityIdentifier("danmaku.fancyRatio")
                    }
                } header: {
                    Text(L10n.text("Comment Types"))
                } footer: {
                    Text(DanmakuSettings.colorsNote + " " + DanmakuSettings.fancyNote)
                }
                SettingsCardSection {
                    HStack {
                        TextField(L10n.text("Add a word or /pattern/"), text: $newWord)
                            .onSubmit(addWord)
                            #if os(iOS)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            #endif
                            .accessibilityIdentifier("danmaku.words.field")
                        Button(L10n.text("Add"), action: addWord)
                            .disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    ForEach(settings.words, id: \.self) { word in
                        HStack(spacing: 10) {
                            Label { Text(word).lineLimit(1).truncationMode(.middle) } icon: { SettingsIcon(symbol: "nosign", tint: .red) }
                            if DanmakuFilter.isPattern(word) {
                                Image(systemName: "chevron.left.forwardslash.chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Button { settings.remove(word) } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(.red).font(.title3)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.text("Remove"))
                        }
                    }
                } header: {
                    Text(L10n.text("Blocked Words"))
                } footer: {
                    Text(DanmakuSettings.wordsNote)
                }
                // Matching, the preferred platform and the server, as in the player's Danmaku Settings sheet.
                DanmakuServiceSettings(showsSwitch: false, showsDisplay: false)
                SettingsCardSection {
                    SettingsActionRow(symbol: "arrow.counterclockwise", title: L10n.text("Reset to Standard")) { settings.reset() }
                        .disabled(settings.isStandard)
                } header: {
                    EmptyView()
                } footer: {
                    Text(DanmakuSettings.appliesNote)
                }
            }
            .environment(\.settingsGlassCards, true)
            .settingsRows()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            DanmakuPreview()
                .frame(maxWidth: 560)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                .padding(.horizontal, Layout.gutter).padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(.bar)
        }
        .settingsForm(L10n.text("Danmaku"))
    }

    /// A row's title and value over its slider, as on Subtitle Style.
    private func slider<Content: View>(symbol: String, tint: Color, title: String, value: String,
                                       @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                Text(value).monospacedDigit().foregroundStyle(.secondary)
            } label: {
                FormLabel(symbol: symbol, tint: tint, title: title)
            }
            content().labelsHidden()
        }
    }

    /// The speeds as the slider's steps, slowest on the left.
    private var speedStep: Binding<Double> {
        let settings = settings
        return Binding(get: { Double(settings.speedIndex) },
                       set: { let speeds = settings.speeds; settings.speed = speeds[min(speeds.count - 1, max(0, Int($0.rounded())))] })
    }

    private func addWord() {
        settings.add(newWord)
        newWord = ""
    }
}
#endif

#if os(tvOS)
// MARK: Apple TV

/// A large preview on the left and the choices on the right, as on Subtitle Style: each row steps through its choices
/// with a press, as rows in the TV's own Settings do.
private struct TVDanmakuSettingsPage: View {
    private let settings = DanmakuSettings()
    @AppStorage(DanmakuService.automaticKey) private var automatic = true
    @AppStorage(DanmakuService.preferredSourceKey) private var preferredSource = ""
    @AppStorage(DanmakuService.serverKey) private var server = CatalogDanmakuClient.defaultServer
    @AppStorage(DanmakuService.officialLookupKey) private var officialLookup = true
    @AppStorage(ViewerDanmaku.enabledKey) private var viewers = true
    @AppStorage(ViewerDanmaku.openKey) private var viewersOpen = false
    @State private var failure: String?
    @State private var servers = DanmakuService.servers()
    /// Read again with the list: renaming a server (#5546) leaves the list as it was.
    @State private var names = DanmakuService.names()
    private static let opacities: [Double] = [0.3, 0.5, 0.7, 0.85, 1]

    private static func scriptTitle(_ script: NovelScript) -> String {
        switch script {
        case .original: L10n.text("Original Text")
        case .traditional: L10n.text("Traditional")
        case .simplified: L10n.text("Simplified")
        }
    }
    private static func nextScript(after script: NovelScript) -> NovelScript {
        NovelScript.allCases[((NovelScript.allCases.firstIndex(of: script) ?? 0) + 1) % NovelScript.allCases.count]
    }

    var body: some View {
        HStack(alignment: .center, spacing: 72) {
            VStack(spacing: 30) {
                DanmakuPreview(cornerRadius: 24)
                    .shadow(color: .black.opacity(0.35), radius: 30, y: 14)
                Text(L10n.text("Danmaku")).font(.system(size: 44, weight: .bold))
            }
            .frame(width: 860)
            .frame(maxHeight: .infinity)
            ScrollView {
                VStack(alignment: .leading, spacing: 48) {
                    TVSettingsSection(title: L10n.text("Display"),
                                      footer: DanmakuSettings.presetNote + " " + DanmakuSettings.densityNote) {
                        TVSettingsAction(title: L10n.text("Preset"),
                                         value: settings.preset?.title ?? L10n.text("Custom")) {
                            settings.apply(settings.preset?.next ?? .minimal)
                        }
                        TVSettingsAction(title: L10n.text("Danmaku Area"), value: settings.area.title) { settings.area = settings.area.next }
                        TVSettingsAction(title: L10n.text("Text Size"), value: DanmakuStyle.sizeTitle(settings.fontSize)) {
                            settings.fontSize = DanmakuStyle.nextFontSize(after: settings.fontSize)
                        }
                        TVSettingsAction(title: L10n.text("Opacity"), value: DanmakuStyle.percent(settings.opacity)) {
                            settings.opacity = Self.opacities.first { $0 > settings.opacity + 0.01 } ?? Self.opacities[0]
                        }
                        TVSettingsAction(title: L10n.text("Scroll Speed"), value: DanmakuStyle.speedTitle(settings.speed)) {
                            let speeds = settings.speeds
                            settings.speed = speeds[(settings.speedIndex + 1) % speeds.count]
                        }
                        TVSettingsAction(title: L10n.text("Line Spacing"), value: DanmakuStyle.spacingTitle(settings.spacing)) {
                            settings.spacing = DanmakuStyle.nextSpacing(after: settings.spacing)
                        }
                        TVSettingsAction(title: L10n.text("Density"), value: settings.density.title) { settings.density = settings.density.next }
                        TVSettingsAction(title: L10n.text("Chinese Script"), value: Self.scriptTitle(settings.script)) {
                            settings.script = Self.nextScript(after: settings.script)
                        }
                    }
                    TVSettingsSection(title: L10n.text("Comment Types"), footer: DanmakuSettings.colorsNote + " " + DanmakuSettings.fancyNote) {
                        TVSettingsToggle(title: L10n.text("Scrolling Comments"), isOn: settings.$scrolling)
                        TVSettingsToggle(title: L10n.text("Top Comments"), isOn: settings.$top)
                        TVSettingsToggle(title: L10n.text("Bottom Comments"), isOn: settings.$bottom)
                        TVSettingsToggle(title: L10n.text("Colored Comments"), isOn: settings.$colors)
                        TVSettingsToggle(title: L10n.text("Fancy Comments"), isOn: settings.$fancy)
                        if settings.fancy {
                            TVSettingsAction(title: L10n.text("How Many Are Fancy"),
                                             value: DanmakuStyle.percent(DanmakuFancy.clampedRatio(settings.fancyRatio))) {
                                settings.fancyRatio = DanmakuFancy.nextRatio(after: settings.fancyRatio)
                            }
                        }
                    }
                    TVSettingsSection {
                        TVSettingsLink(title: L10n.text("Blocked Words"), value: settings.words.count.formatted()) { TVDanmakuWordsPage() }
                    }
                    // Saved through `DanmakuService`, which checks the address and tells the player, as the iPhone's rows do.
                    TVSettingsSection(title: L10n.text("Danmaku Service"),
                                      footer: failure ?? L10n.text("Matching comments appear automatically. If none match or the service is unavailable, the video stays clear.")) {
                        TVSettingsToggle(title: L10n.text("Automatically match the current episode"),
                                         isOn: Binding(get: { automatic }, set: { save(automatic: $0) }))
                        TVSettingsAction(title: L10n.text("Preferred Source Platform"), value: source.title) {
                            let all = DanmakuProvider.allCases
                            save(source: all[((all.firstIndex(of: source) ?? 0) + 1) % all.count])
                        }
                        TVSettingsLink(title: L10n.text("Danmaku Servers"), value: servers.count == 1 ? (names[servers[0]] ?? DanmakuService.host(for: servers[0])) : servers.count.formatted()) {
                            TVDanmakuServersPage()
                        }
                    }
                    if viewersOpen {
                        TVSettingsSection(footer: ViewerDanmaku.note) {
                            TVSettingsToggle(title: L10n.text("Comments from Yingxia Viewers"), isOn: $viewers)
                        }
                    }
                    if servers.contains(CatalogDanmakuClient.defaultServer) {
                        TVSettingsSection(footer: DanmakuService.officialLookupNote) {
                            TVSettingsToggle(title: L10n.text("Find official episodes for dmku"), isOn: $officialLookup)
                        }
                    }
                    TVSettingsSection(footer: DanmakuSettings.appliesNote) {
                        TVSettingsAction(title: L10n.text("Reset to Standard")) { settings.reset() }
                            .disabled(settings.isStandard)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassRowInsets()
                .padding(.vertical, 40)
            }
            .scrollClipDisabled()
            .tvFocusSection()
        }
        .padding(.horizontal, Layout.gutter)
        .screenBackdrop()
        .screenTitle("")
        .onReceive(NotificationCenter.default.publisher(for: DanmakuService.changed)) { _ in
            servers = DanmakuService.servers(); names = DanmakuService.names()
        }
    }

    private var source: DanmakuProvider { DanmakuProvider(rawValue: preferredSource) ?? .automatic }

    private func save(server: String? = nil, source: DanmakuProvider? = nil, automatic: Bool? = nil) {
        do {
            try DanmakuService.save(server: server ?? self.server, preferredSource: source ?? self.source, automatic: automatic ?? self.automatic)
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// The danmaku servers on the TV (#1408): one row types a new address, saved after a local format check; each server
/// opens its own page to test, move or remove it (#4492).
private struct TVDanmakuServersPage: View {
    @State private var servers = DanmakuService.servers()
    /// Read again with the list: renaming a server (#5546) leaves the list as it was.
    @State private var names = DanmakuService.names()
    @State private var draft = ""
    @State private var failure: String?

    var body: some View {
        TVSettingsSubpage(symbol: "server.rack", title: L10n.text("Danmaku Servers")) {
            TVSettingsSection(footer: failure ?? DanmakuService.serversNote) {
                TVSettingsField(title: L10n.text("Add Server"), text: $draft, emptyValue: "")
                    .onChange(of: draft) { _, typed in add(typed) }
                if !servers.contains(CatalogDanmakuClient.defaultServer) {
                    TVSettingsAction(title: L10n.text("Add Built-in Services")) {
                        change { try DanmakuService.save(servers: servers + [CatalogDanmakuClient.defaultServer]) }
                    }
                }
            }
            TVSettingsSection(title: L10n.text("Order")) {
                ForEach(Array(servers.enumerated()), id: \.element) { index, server in
                    TVSettingsLink(title: names[server] ?? DanmakuService.host(for: server), value: (index + 1).formatted()) {
                        TVDanmakuServerPage(address: server)
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DanmakuService.changed)) { _ in
            servers = DanmakuService.servers(); names = DanmakuService.names()
        }
    }

    private func add(_ typed: String) {
        guard !typed.isEmpty else { return }
        draft = ""
        // #4492: save on a local format check; testing is now a manual action on the server's own page.
        do {
            let added = try DanmakuService.normalized(typed)
            try DanmakuService.save(servers: DanmakuService.servers() + [added])
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
    private func change(_ edit: () throws -> Void) {
        do { try edit(); failure = nil } catch { failure = error.localizedDescription }
    }
}

/// One danmaku server: move it in the order, or remove it.
private struct TVDanmakuServerPage: View {
    let address: String
    @Environment(\.dismiss) private var dismiss
    @State private var servers = DanmakuService.servers()
    /// The name given to this server (#5546), read again whenever the servers change.
    @State private var given: String?
    @State private var checking = false
    @State private var result: String?

    var body: some View {
        // With a single server the page has no focusable row at all, so on tvOS a Menu/Back press went to the system and
        // left the app instead of going back (#3341): claim focus and route the exit to dismiss, as the account pages do.
        // Only then: `loadingFocus` makes the whole page one focusable view, and with two or more servers that view took
        // the focus the Move and Remove rows inside it needed, so none of them could be selected (#3644, #3973).
        // A custom server now has a Test row (#4492), and every server a Name row (#5546), so each page has a row to
        // focus and keeps the normal page and its own focus.
        page
    }

    private var page: some View {
        let index = servers.firstIndex(of: address) ?? 0
        return TVSettingsSubpage(symbol: "server.rack", title: given ?? DanmakuService.host(for: address)) {
            // #4492: a slow server can be saved and tested later, by hand, from here.
            if address != CatalogDanmakuClient.defaultServer {
                TVSettingsSection(footer: result ?? L10n.text("Test when the server is ready; a slow first reply won't stop it being saved.")) {
                    TVSettingsAction(title: L10n.text("Test Server"), busy: checking) { Task { await test() } }
                }
            }
            // #5546: a name of the viewer's own in place of the host. Empty shows the host again.
            TVSettingsSection(footer: L10n.text("Leave the name empty to show the server's address again.")) {
                TVSettingsField(title: L10n.text("Name"), text: Binding(get: { given ?? "" }, set: { DanmakuService.rename(address, to: $0) }),
                                prose: true, emptyValue: DanmakuService.host(for: address))
            }
            if servers.count > 1 {
                TVSettingsSection(title: L10n.text("Order")) {
                    if index > 1 { TVSettingsAction(title: L10n.text("Move to Top")) { move(to: 0) } }
                    if index > 0 { TVSettingsAction(title: L10n.text("Move Up")) { move(to: index - 1) } }
                    if index < servers.count - 1 { TVSettingsAction(title: L10n.text("Move Down")) { move(to: index + 1) } }
                    if index < servers.count - 2 {
                        TVSettingsAction(title: L10n.text("Move to Bottom")) { move(to: servers.count - 1) }
                    }
                }
                TVSettingsSection(title: L10n.text("Remove")) {
                    // Only leave once it is removed: a failed save kept the server, and the page
                    // closing anyway said it was gone. The failure shows in the Test section's footer.
                    TVSettingsAction(title: L10n.text("Remove"), destructive: true) {
                        do { try DanmakuService.remove(address); dismiss() } catch { result = error.localizedDescription }
                    }
                }
            } else {
                TVSettingsSection(footer: L10n.text("Add another server to move or remove this one.")) { EmptyView() }
            }
        }
        .onAppear { given = DanmakuService.name(for: address) }
        .onReceive(NotificationCenter.default.publisher(for: DanmakuService.changed)) { _ in
            servers = DanmakuService.servers(); given = DanmakuService.name(for: address)
        }
    }

    private func move(to index: Int) {
        do { try DanmakuService.move(address, to: index); result = nil } catch { result = error.localizedDescription }
    }

    private func test() async {
        guard !checking else { return }
        checking = true; result = nil
        do {
            _ = try await DanmakuService.check(address)
            result = L10n.text("Server responded to the test.")
        } catch {
            result = error.localizedDescription
        }
        checking = false
    }
}

/// Blocked words on the TV: one row types a new one, and pressing a word removes it.
private struct TVDanmakuWordsPage: View {
    private let settings = DanmakuSettings()
    @State private var draft = ""

    var body: some View {
        TVSettingsSubpage(symbol: "nosign", title: L10n.text("Blocked Words"), subtitle: DanmakuSettings.wordsNote) {
            TVSettingsSection {
                TVSettingsField(title: L10n.text("Add Blocked Word"), text: $draft, prose: true, emptyValue: "")
                    .onChange(of: draft) { _, word in
                        guard !word.isEmpty else { return }
                        settings.add(word)
                        draft = ""
                    }
            }
            TVSettingsSection {
                if settings.words.isEmpty {
                    TVSettingsRowLabel(title: L10n.text("No blocked words")).foregroundStyle(.secondary).padding(.horizontal, 28)
                }
                ForEach(settings.words, id: \.self) { word in
                    TVSettingsAction(title: word, value: L10n.text("Remove")) { settings.remove(word) }
                }
            }
        }
    }
}
#endif

#if DEBUG
/// `-qaPage danmaku-server:<address>` (Apple TV): one danmaku server's own page, to check where focus lands (#4492).
struct QADanmakuServerPage: View {
    let address: String
    var body: some View {
        #if os(tvOS)
        NavigationStack { TVDanmakuServerPage(address: address) }
        #endif
    }
}
#endif
