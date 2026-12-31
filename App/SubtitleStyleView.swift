import SwiftUI
import TVCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Settings › Subtitle Style (#547): a picture with a sample subtitle on it, and the choices beside it, like a
/// presentation app's text panel. On iPhone, iPad and the Mac the subtitle is dragged where it should sit; on Apple TV
/// it is moved with the remote over a full-screen picture. Every change is saved at once and the player picks it up
/// (`SubtitleStyle.changed`).
struct SubtitleStyleView: View {
    @State private var primary = SubtitleStyle.load()
    @State private var secondary = SubtitleStyle.load(for: .secondary)
    @State private var slot = SubtitleStyle.Slot.primary

    private var selectedStyle: Binding<SubtitleStyle> { slot == .primary ? $primary : $secondary }
    /// How late subtitles show (#599), saved as the slider moves.
    @State private var delay = SubtitleDelay.load()
    /// While a drag or a slider is moving, the style is saved once, when it stops.
    @State private var adjusting = false

    var body: some View {
        page
            .onChange(of: primary) { _, new in if !adjusting { new.save(for: .primary) } }
            .onChange(of: secondary) { _, new in if !adjusting { new.save(for: .secondary) } }
            .onChange(of: adjusting) { _, now in if !now { selectedStyle.wrappedValue.save(for: slot) } }
            .onChange(of: delay) { _, new in SubtitleDelay.save(new) }
            .onChange(of: slot) { _, _ in
                // An unsaved secondary style still inherits the primary appearance. Read it when selected.
                if slot == .secondary { secondary = SubtitleStyle.load(for: .secondary) }
            }
            .onDisappear { if adjusting { selectedStyle.wrappedValue.save(for: slot) } }
            // The player's menu steps the delay too (the Mac shows Settings beside the player).
            .onReceive(NotificationCenter.default.publisher(for: SubtitleDelay.changed)) { _ in delay = SubtitleDelay.load() }
    }

    @ViewBuilder private var page: some View {
        #if os(tvOS)
        TVSubtitleStylePage(style: selectedStyle, slot: $slot, delay: $delay)
        #else
        FormSubtitleStylePage(style: selectedStyle, slot: $slot, adjusting: $adjusting, delay: $delay)
        #endif
    }
}

/// The same editor is reachable without leaving the playing video.
struct SubtitleSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            SubtitleStyleView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
                }
        }
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 620, idealHeight: 760)
        #endif
    }
}

extension SubtitleStyle.Slot {
    var title: String { self == .primary ? L10n.text("Primary Subtitles") : L10n.text("Secondary Subtitles") }
    var standardStyle: SubtitleStyle { SubtitleStyle.defaultStyle(for: self) }
}

extension SubtitleStyle.RGBA {
    var swiftUIColor: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
    #if !os(tvOS)
    init(_ color: Color) {
        #if canImport(UIKit)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        self.init(red: Double(red), green: Double(green), blue: Double(blue), alpha: Double(alpha))
        #else
        let value = NSColor(color).usingColorSpace(.sRGB) ?? .white
        self.init(red: Double(value.redComponent), green: Double(value.greenComponent), blue: Double(value.blueComponent), alpha: Double(value.alphaComponent))
        #endif
    }
    #endif
}

/// The positions one choice puts a subtitle back to, centred across.
enum SubtitleSpot: CaseIterable, Hashable {
    case top, middle, bottom
    private var y: Double {
        switch self {
        case .top: SubtitleStyle.top
        case .middle: SubtitleStyle.middle
        case .bottom: SubtitleStyle.bottom
        }
    }
    var title: String {
        switch self {
        case .top: L10n.text("Top")
        case .middle: L10n.text("Middle")
        case .bottom: L10n.text("Bottom")
        }
    }
    /// The spot `style` sits at, or nil when it was moved somewhere else.
    static func of(_ style: SubtitleStyle) -> SubtitleSpot? {
        allCases.first { abs(style.x - 0.5) < 0.001 && abs(style.y - $0.y) < 0.001 }
    }

    func apply(to style: inout SubtitleStyle) {
        style.place(at: CGPoint(x: 0.5, y: y))
    }
}

extension SubtitleStyle {
    var positionTitle: String { SubtitleSpot.of(self)?.title ?? L10n.text("Custom") }
    /// The size as a share of the standard one: 100% is the standard size.
    var sizeTitle: String { relativeSize.formatted(.percent.precision(.fractionLength(0))) }
    /// Moved by `dx` and `dy` (fractions of the picture) and kept on the picture. A drag `snaps` to the centre line
    /// when it comes close; the remote's steps land on it by themselves.
    func moved(dx: Double, dy: Double, from start: SubtitleStyle, snaps: Bool = true) -> SubtitleStyle {
        guard dx != 0 || dy != 0 else { return start }
        var moved = self
        var x = start.x + dx, y = start.y + dy
        if snaps, abs(x - 0.5) < 0.025 { x = 0.5 }
        if !snaps { x = (x * 1000).rounded() / 1000; y = (y * 1000).rounded() / 1000 }
        moved.place(at: CGPoint(x: x, y: y))
        return moved.clamped
    }
}

/// The font families a subtitle can use: the ones on this list installed on the device, which AVPlayer's subtitle
/// renderer finds too. Letters a family lacks (Chinese in a Latin font) come from the system's font.
enum SubtitleFonts {
    private static let candidates = [
        "PingFang SC", "PingFang TC", "Songti SC", "Kaiti SC", "Hiragino Sans", "Helvetica Neue", "Avenir Next",
        "Futura", "Gill Sans", "Optima", "Georgia", "Baskerville", "Times New Roman", "American Typewriter",
        "Menlo", "Courier New", "Marker Felt", "Noteworthy", "Chalkboard SE",
    ]
    static let installed: [String] = {
        #if canImport(UIKit)
        let families = Set(UIFont.familyNames)
        #else
        let families = Set(NSFontManager.shared.availableFontFamilies)
        #endif
        return candidates.filter(families.contains)
    }()
    /// The system's font first, as nil.
    static var choices: [String?] { [nil] + installed.map(Optional.some) }
    static func title(_ family: String?) -> String { family ?? L10n.text("System") }
}

/// A still of a film with the sample subtitle on it, drawn and placed as the player draws a subtitle in `style`
/// (`SubtitleLines`, `subtitlePlacement`).
struct SubtitlePreview: View {
    @Binding var style: SubtitleStyle
    /// Drags the subtitle (iPhone, iPad and Mac); `adjusting` is true while a finger or the pointer holds it.
    var draggable = false
    var adjusting: Binding<Bool> = .constant(false)
    /// The title-safe frame and the centre line, while the subtitle is being moved.
    var guides = false
    var cornerRadius: CGFloat = 12
    @State private var start: SubtitleStyle?

    private static let picture = "subtitlePreview.picture"
    private static let wideFilm = 2.39
    static var sample: [String] { [L10n.text("This is how subtitles will look"), L10n.text("on every video you play")] }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let shown = style.effectiveTextStyle
            let moving = guides || start != nil
            // With the black bars in use the picture is a wide film's, so the subtitle can be dragged into them (#11460).
            let film = shown.usesScreenMargins ? size.width / Self.wideFilm : size.height
            ZStack(alignment: .topLeading) {
                Color.black
                SubtitleScene().frame(width: size.width, height: film).clipped().offset(y: (size.height - film) / 2)
                if moving {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(.white.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .padding(.horizontal, size.width * 0.05).padding(.vertical, size.height * 0.05)
                    if shown.x == 0.5 {
                        Rectangle().fill(Brand.amber).frame(width: 1.5, height: size.height).offset(x: size.width / 2 - 0.75)
                    }
                }
                // Converted like the player's lines (#2725), so choosing Traditional or Simplified shows in the preview.
                SubtitleLines(lines: shown.script.convert(Self.sample), style: shown, letters: film * shown.size / 100, oneLine: true)
                    .contentShape(Rectangle())
                    #if !os(tvOS)
                    .gesture(drag(in: size), including: draggable ? .all : .none)
                    #endif
                    .subtitlePlacement(shown, in: CGRect(origin: .zero, size: size))
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .coordinateSpace(.named(Self.picture))
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        #if !os(tvOS)
        .sensoryFeedback(.alignment, trigger: style.x == 0.5) { _, centred in centred && start != nil }
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Subtitle Style"))
        .accessibilityValue(style.positionTitle)
    }

    #if !os(tvOS)
    /// Measured on the picture, which stays put. In the subtitle's own space (the default) every step it moved
    /// shifted the finger's position inside it back, so the drag came out short, then jumped: a jittery drag.
    private func drag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.picture))
            .onChanged { value in
                if start == nil { start = style; adjusting.wrappedValue = true }
                guard let start, size.width > 0, size.height > 0 else { return }
                style = style.moved(dx: value.translation.width / size.width, dy: value.translation.height / size.height, from: start)
            }
            .onEnded { _ in start = nil; adjusting.wrappedValue = false }
    }
    #endif
}

/// A dusk sky over dark hills: bright and dark parts, so a subtitle can be judged over both.
struct SubtitleScene: View {
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(colors: [Color(red: 0.09, green: 0.12, blue: 0.3), Color(red: 0.5, green: 0.3, blue: 0.5),
                                        Color(red: 0.97, green: 0.6, blue: 0.38), Color(red: 1, green: 0.8, blue: 0.55)],
                               startPoint: .top, endPoint: .bottom)
                Circle().fill(Color(red: 1, green: 0.93, blue: 0.75))
                    .frame(width: proxy.size.height * 0.2)
                    .position(x: proxy.size.width * 0.68, y: proxy.size.height * 0.6)
                Hills(top: 0.62, phase: 0.8).fill(Color(red: 0.24, green: 0.16, blue: 0.3))
                Hills(top: 0.74, phase: 2.6).fill(Color(red: 0.07, green: 0.06, blue: 0.13))
            }
        }
        .accessibilityHidden(true)
    }

    private struct Hills: Shape {
        let top: Double, phase: Double
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            for step in 0...32 {
                let t = Double(step) / 32
                let height = top + 0.05 * sin(t * 9 + phase) + 0.025 * sin(t * 23 + phase * 2)
                path.addLine(to: CGPoint(x: rect.minX + rect.width * t, y: rect.minY + rect.height * height))
            }
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }
}

#if !os(tvOS)
// MARK: iPhone, iPad and Mac

/// The preview pinned over a settings form: drag the subtitle on the picture, and pick the rest below it.
private struct FormSubtitleStylePage: View {
    @Binding var style: SubtitleStyle
    @Binding var slot: SubtitleStyle.Slot
    @Binding var adjusting: Bool
    @Binding var delay: Double
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    /// The picture sits over the choices; on a phone held sideways it sits beside them instead (#3916): above, its
    /// 16:9 frame took nearly the whole height of the screen and left the choices no room to show or scroll.
    var body: some View {
        #if os(iOS)
        if verticalSizeClass == .compact {
            form
                .safeAreaInset(edge: .leading, spacing: 0) {
                    preview
                        .padding(.leading, Layout.gutter).padding(.trailing, 12)
                        .containerRelativeFrame(.horizontal) { width, _ in width * 0.42 }
                        .frame(maxHeight: .infinity)
                        .background(.bar)
                }
                .settingsForm(L10n.text("Subtitle Settings"))
        } else {
            stacked
        }
        #else
        stacked
        #endif
    }

    private var stacked: some View {
        form
            .safeAreaInset(edge: .top, spacing: 0) {
                preview
                    .frame(maxWidth: 560)
                    .padding(.horizontal, Layout.gutter).padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
            .settingsForm(L10n.text("Subtitle Settings"))
    }

    private var preview: some View {
        SubtitlePreview(style: $style, draggable: true, adjusting: $adjusting)
            .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
    }

    private var form: some View {
        Form {
            Group {
                SettingsCardSection {
                    Picker(L10n.text("Subtitles"), selection: $slot) {
                        ForEach(SubtitleStyle.Slot.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(adjusting)
                    .accessibilityIdentifier("subtitles.style.slot")
                } header: {
                    EmptyView()
                } footer: {
                    EmptyView()
                }
                playbackSection
                hdrSection
                textSection
                effectsSection
                if slot == .primary {
                    SettingsCardSection {
                        SubtitleAdjustmentRow(title: L10n.text("Primary Subtitle Delay"), value: $delay,
                                              range: SubtitleDelay.range, step: SubtitleDelay.step, standard: 0,
                                              identifier: "subtitles.style.delay", format: SubtitleDelay.title)
                    } header: { Text(L10n.text("Timing")) } footer: {
                        Text(L10n.text("Where every show starts: positive values show the video's own primary subtitles later, negative values earlier. Subtitle & Sound Sync in the player adjusts a show for all its episodes."))
                    }
                }
                SettingsCardSection {
                    SettingsActionRow(symbol: "arrow.counterclockwise", title: L10n.text("Reset to Standard")) {
                        style = slot.standardStyle
                    }
                    .disabled(style == slot.standardStyle)
                    .accessibilityIdentifier("subtitles.style.reset")
                } header: {
                    EmptyView()
                } footer: {
                    Text(L10n.text("Saves a separate style for each subtitle track and applies it to videos already playing. ASS keeps its authored fonts and effects; PGS uses size, position and opacity."))
                }
            }
            .environment(\.settingsGlassCards, true)
            .settingsRows()
        }
    }

    private var playbackSection: some View {
        SettingsCardSection {
            Picker(L10n.text("Position"), selection: Binding(get: { SubtitleSpot.of(style) },
                                                          set: { if let spot = $0 { spot.apply(to: &style) } })) {
                ForEach(SubtitleSpot.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            .pickerStyle(.segmented)
            Toggle(isOn: $style.usesScreenMargins.animation(ContinuousMotion.settle)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text("Use Black Bars"))
                    Text(L10n.text("Subtitles can sit in the black bars above and below the picture, where a film has them."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .settingsSwitch()
            .accessibilityIdentifier("subtitles.style.screenMargins")
            SubtitleAdjustmentRow(title: L10n.text("Vertical Offset"), value: Binding(
                get: { (style.y - slot.standardStyle.y) * 100 },
                set: { style.place(at: CGPoint(x: style.x, y: slot.standardStyle.y + $0 / 100)) }),
                range: (-slot.standardStyle.y * 100)...((1 - slot.standardStyle.y) * 100), step: 1, standard: 0,
                identifier: "subtitles.style.position", adjusting: $adjusting,
                format: { String(format: "%+.0f%%", $0) })
            SubtitleAdjustmentRow(title: L10n.text("Size"), value: $style.size, range: SubtitleStyle.sizes, step: 0.25,
                                  standard: 5, identifier: "subtitles.style.size", adjusting: $adjusting,
                                  format: { ($0 / 5).formatted(.percent.precision(.fractionLength(0))) })
            SubtitleAdjustmentRow(title: L10n.text("Opacity"), value: $style.opacity, range: 0...1, step: 0.05,
                                  standard: 1, identifier: "subtitles.style.opacity", adjusting: $adjusting,
                                  format: { $0.formatted(.percent.precision(.fractionLength(0))) })
            Toggle(L10n.text("PGS Aspect Ratio Correction"), isOn: $style.correctsPGSAspectRatio)
                .settingsSwitch()
                .accessibilityIdentifier("subtitles.style.pgsAspect")
            if slot == .secondary {
                Toggle(L10n.text("Follow Primary Subtitles"), isOn: $style.followsPrimary)
                    .settingsSwitch()
                    .accessibilityIdentifier("subtitles.style.followsPrimary")
            }
            if slot == .primary {
                SettingsActionRow(symbol: "arrow.uturn.backward", title: L10n.text("Use Source Position")) { style.place(at: nil) }
                    .disabled(style.followsSourcePosition)
            }
        } header: { Text(L10n.text("Playback Adjustments")) } footer: {
            Text(L10n.text("Drag the subtitle on the picture to put it anywhere. It snaps to the center line."))
        }
    }

    private var hdrSection: some View {
        SettingsCardSection {
            Toggle(L10n.text("HDR Subtitles"), isOn: $style.hdrEnabled)
                .settingsSwitch()
                .accessibilityIdentifier("subtitles.style.hdr")
            SubtitleAdjustmentRow(title: L10n.text("HDR Subtitle Brightness"), value: $style.hdrBrightness,
                                  range: SubtitleStyle.hdrBrightnesses, step: 0.25, standard: 2,
                                  identifier: "subtitles.style.hdrBrightness", adjusting: $adjusting,
                                  format: { $0.formatted(.number.precision(.fractionLength(2))) + "×" })
                .disabled(!style.hdrEnabled)
        } header: {
            EmptyView()
        } footer: {
            Text(L10n.text("Requires an HDR display. Brightness is a multiple of SDR white; SDR displays limit the result."))
        }
    }

    private var textSection: some View {
        SettingsCardSection {
            Toggle(L10n.text("Use Custom Style"), isOn: $style.usesCustomStyle)
                .settingsSwitch()
                .accessibilityIdentifier("subtitles.style.custom")
            Toggle(L10n.text("Override ASS Style"), isOn: $style.overridesASS)
                .settingsSwitch()
                .accessibilityIdentifier("subtitles.style.overrideASS")
            Group {
                Picker(L10n.text("Font"), selection: $style.font) {
                    ForEach(SubtitleFonts.choices, id: \.self) { family in Text(SubtitleFonts.title(family)).tag(family) }
                }
                HStack {
                    Text(L10n.text("Style"))
                    Spacer()
                    StyleButton(symbol: "bold", title: L10n.text("Bold"), isOn: $style.bold)
                    StyleButton(symbol: "italic", title: L10n.text("Italic"), isOn: $style.italic)
                }
                ColorPicker(L10n.text("Font Color"), selection: Binding(get: { style.foregroundRGBA.swiftUIColor },
                                                                      set: { style.customColor = SubtitleStyle.RGBA($0) }), supportsOpacity: true)
                    .accessibilityIdentifier("subtitles.style.color")
                HStack(spacing: 10) {
                    ForEach(SubtitleStyle.TextColor.allCases, id: \.self) { color in
                        ColorSwatch(color: color, selected: style.customColor == nil && style.color == color) {
                            style.color = color; style.customColor = nil
                        }
                    }
                }
            }
            .disabled(!style.usesCustomStyle)
            Picker(L10n.text("Chinese Script"), selection: $style.script) {
                Text(L10n.text("Original Text")).tag(NovelScript.original)
                Text(L10n.text("Traditional")).tag(NovelScript.traditional)
                Text(L10n.text("Simplified")).tag(NovelScript.simplified)
            }
        } header: { Text(L10n.text("Custom Style")) } footer: {
            EmptyView()
        }
    }

    private var effectsSection: some View {
        SettingsCardSection {
            Picker(L10n.text("Text Edge"), selection: $style.edge) {
                ForEach(SubtitleStyle.Edge.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            ColorPicker(L10n.text("Outline Color"), selection: rgba(\.outlineColor), supportsOpacity: true)
            SubtitleAdjustmentRow(title: L10n.text("Outline Size"), value: $style.outlineWidth, range: 0...5, step: 0.25,
                                  standard: 1, identifier: "subtitles.style.outline", adjusting: $adjusting,
                                  format: { String(format: "%.2g", $0) })
            ColorPicker(L10n.text("Shadow Color"), selection: rgba(\.shadowColor), supportsOpacity: true)
            SubtitleAdjustmentRow(title: L10n.text("Shadow Size"), value: $style.shadowRadius, range: 0...5, step: 0.25,
                                  standard: 1, identifier: "subtitles.style.shadow", adjusting: $adjusting,
                                  format: { String(format: "%.2g", $0) })
            Picker(L10n.text("Background"), selection: Binding(get: { style.backdrop },
                                                                 set: { style.backdrop = $0; style.backgroundColor = nil })) {
                ForEach(SubtitleStyle.Backdrop.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            ColorPicker(L10n.text("Background Color"), selection: Binding(get: { style.backgroundRGBA.swiftUIColor },
                                                                         set: { style.backgroundColor = SubtitleStyle.RGBA($0) }), supportsOpacity: true)
        } header: { Text(L10n.text("Effects")) } footer: {
            EmptyView()
        }
        .disabled(!style.usesCustomStyle)
    }

    private func rgba(_ key: WritableKeyPath<SubtitleStyle, SubtitleStyle.RGBA>) -> Binding<Color> {
        Binding(get: { style[keyPath: key].swiftUIColor }, set: { style[keyPath: key] = SubtitleStyle.RGBA($0) })
    }
}

/// Precise steps, a slider and a reset, all operating on the same saved value.
struct SubtitleAdjustmentRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let standard: Double
    let identifier: String
    var adjusting: Binding<Bool> = .constant(false)
    let format: (Double) -> String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value)).monospacedDigit().foregroundStyle(.secondary)
                Button { value = standard } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.borderless)
                    .disabled(abs(value - standard) < 0.0001)
                    .accessibilityLabel(L10n.text("Reset") + " · " + title)
            }
            HStack {
                Slider(value: $value, in: range, step: step, onEditingChanged: { adjusting.wrappedValue = $0 })
                    .accessibilityLabel(title)
                    .accessibilityIdentifier(identifier)
                Stepper(title, value: $value, in: range, step: step).labelsHidden().fixedSize()
            }
        }
    }
}

/// A bold or italic switch drawn as a formatting button, like a word processor's.
private struct StyleButton: View {
    let symbol: String
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        Button { isOn.toggle() } label: {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 38, height: 30)
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .background(isOn ? AnyShapeStyle(systemAccent) : AnyShapeStyle(Color.primary.opacity(0.08)),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct ColorSwatch: View {
    let color: SubtitleStyle.TextColor
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            let (red, green, blue) = color.rgb
            Circle().fill(Color(red: red, green: green, blue: blue))
                .frame(width: 24, height: 24)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                .padding(3)
                .overlay(Circle().strokeBorder(systemAccent, lineWidth: 2).opacity(selected ? 1 : 0))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif

#if os(tvOS)
// MARK: Apple TV

/// A large preview on the left and the choices on the right. Each row steps through its choices with a press, as
/// rows in the TV's own Settings do; Adjust Position moves the subtitle over a full-screen picture.
private struct TVSubtitleStylePage: View {
    @Binding var style: SubtitleStyle
    @Binding var slot: SubtitleStyle.Slot
    @Binding var delay: Double
    @State private var positioning = false

    var body: some View {
        HStack(alignment: .center, spacing: 72) {
            VStack(spacing: 30) {
                SubtitlePreview(style: $style, cornerRadius: 24)
                    .shadow(color: .black.opacity(0.35), radius: 30, y: 14)
                Text(L10n.text("Subtitle Style")).font(.system(size: 44, weight: .bold))
            }
            .frame(width: 860)
            .frame(maxHeight: .infinity)
            ScrollView {
                VStack(alignment: .leading, spacing: 48) {
                    TVSettingsSection {
                        TVSettingsAction(title: L10n.text("Subtitles"), value: slot.title) {
                            slot = slot == .primary ? .secondary : .primary
                        }
                        TVSettingsToggle(title: L10n.text("Use Custom Style"), isOn: $style.usesCustomStyle)
                    }
                    TVSettingsSection(title: L10n.text("Position"),
                                      footer: L10n.text("Adjust Position shows the subtitle over the whole screen. Move it with the remote, then press Select.")) {
                        TVSettingsAction(title: L10n.text("Position"), value: style.positionTitle) {
                            let spots = SubtitleSpot.allCases
                            // From the default, the first press picks Bottom on purpose (PGS then follows it too);
                            // after that it steps through the spots as before.
                            let next = style.followsSourcePosition ? .bottom
                                : (SubtitleSpot.of(style).flatMap { spots.firstIndex(of: $0) }.map { spots[($0 + 1) % spots.count] } ?? .top)
                            next.apply(to: &style)
                        }
                        TVSettingsAction(title: L10n.text("Adjust Position")) { positioning = true }
                        TVSettingsToggle(title: L10n.text("Use Black Bars"), isOn: $style.usesScreenMargins.animation(ContinuousMotion.settle))
                        if slot == .secondary {
                            TVSettingsToggle(title: L10n.text("Follow Primary Subtitles"), isOn: $style.followsPrimary)
                        }
                        TVSettingsLink(title: L10n.text("Vertical Offset"), value: String(format: "%+.0f%%", (style.y - slot.standardStyle.y) * 100)) {
                            TVSubtitleValuePage(title: L10n.text("Vertical Offset"), value: Binding(
                                get: { (style.y - slot.standardStyle.y) * 100 },
                                set: { style.place(at: CGPoint(x: style.x, y: slot.standardStyle.y + $0 / 100)) }),
                                range: (-slot.standardStyle.y * 100)...((1 - slot.standardStyle.y) * 100), step: 1, standard: 0,
                                format: { String(format: "%+.0f%%", $0) })
                        }
                    }
                    TVSettingsSection(title: L10n.text("Text"), footer: L10n.text("PGS bitmap subtitles use this size and position.")) {
                        TVSettingsLink(title: L10n.text("Size"), value: style.sizeTitle) {
                            TVSubtitleValuePage(title: L10n.text("Size"), value: $style.size, range: SubtitleStyle.sizes,
                                                step: 0.25, standard: 5, format: { ($0 / 5).formatted(.percent.precision(.fractionLength(0))) })
                        }
                        TVSettingsLink(title: L10n.text("Opacity"), value: style.opacity.formatted(.percent)) {
                            TVSubtitleValuePage(title: L10n.text("Opacity"), value: $style.opacity, range: 0...1,
                                                step: 0.05, standard: 1, format: { $0.formatted(.percent.precision(.fractionLength(0))) })
                        }
                        TVSettingsToggle(title: L10n.text("Override ASS Style"), isOn: $style.overridesASS)
                        TVSettingsToggle(title: L10n.text("PGS Aspect Ratio Correction"), isOn: $style.correctsPGSAspectRatio)
                        TVSettingsLink(title: L10n.text("Font"), value: SubtitleFonts.title(style.font)) { TVSubtitleFontPage(style: $style) }
                        TVSettingsToggle(title: L10n.text("Bold"), isOn: $style.bold)
                        TVSettingsToggle(title: L10n.text("Italic"), isOn: $style.italic)
                        TVSettingsAction(title: L10n.text("Color"), value: style.customColor == nil ? style.color.title : L10n.text("Custom")) {
                            style.color = Self.next(style.color); style.customColor = nil
                        }
                        TVSettingsLink(title: L10n.text("Font Color")) {
                            TVSubtitleColorPage(title: L10n.text("Font Color"), color: $style.foregroundRGBA)
                        }
                        // #2725: a subtitle in Simplified characters read in Traditional, or the other way round.
                        TVSettingsAction(title: L10n.text("Chinese Script"), value: Self.scriptTitle(style.script)) {
                            style.script = Self.next(style.script)
                        }
                    }
                    TVSettingsSection(title: L10n.text("HDR Subtitles"),
                                      footer: L10n.text("Requires an HDR display. Brightness is a multiple of SDR white; SDR displays limit the result.")) {
                        TVSettingsToggle(title: L10n.text("HDR Subtitles"), isOn: $style.hdrEnabled)
                        TVSettingsLink(title: L10n.text("HDR Subtitle Brightness"), value: style.hdrBrightness.formatted() + "×") {
                            TVSubtitleValuePage(title: L10n.text("HDR Subtitle Brightness"), value: $style.hdrBrightness,
                                                range: SubtitleStyle.hdrBrightnesses, step: 0.25, standard: 2,
                                                format: { $0.formatted(.number.precision(.fractionLength(2))) + "×" })
                        }
                        .disabled(!style.hdrEnabled)
                    }
                    TVSettingsSection(title: L10n.text("Effects"),
                                      footer: L10n.text("Applies to subtitles in every video, including one that is playing.")) {
                        TVSettingsAction(title: L10n.text("Shadow"), value: style.edge.title) { style.edge = Self.next(style.edge) }
                        TVSettingsAction(title: L10n.text("Background"), value: style.backgroundColor == nil ? style.backdrop.title : L10n.text("Custom")) {
                            style.backdrop = Self.next(style.backdrop); style.backgroundColor = nil
                        }
                        TVSettingsLink(title: L10n.text("Background Color")) {
                            TVSubtitleColorPage(title: L10n.text("Background Color"), color: $style.backgroundRGBA)
                        }
                        TVSettingsLink(title: L10n.text("Outline Color")) {
                            TVSubtitleColorPage(title: L10n.text("Outline Color"), color: $style.outlineColor)
                        }
                        TVSettingsLink(title: L10n.text("Outline Size"), value: String(format: "%.2g", style.outlineWidth)) {
                            TVSubtitleValuePage(title: L10n.text("Outline Size"), value: $style.outlineWidth,
                                                range: 0...5, step: 0.25, standard: 1, format: { String(format: "%.2g", $0) })
                        }
                        TVSettingsLink(title: L10n.text("Shadow Color")) {
                            TVSubtitleColorPage(title: L10n.text("Shadow Color"), color: $style.shadowColor)
                        }
                        TVSettingsLink(title: L10n.text("Shadow Size"), value: String(format: "%.2g", style.shadowRadius)) {
                            TVSubtitleValuePage(title: L10n.text("Shadow Size"), value: $style.shadowRadius,
                                                range: 0...5, step: 0.25, standard: 1, format: { String(format: "%.2g", $0) })
                        }
                    }
                    if slot == .primary {
                        TVSettingsSection(title: L10n.text("Timing"),
                                          footer: L10n.text("Where every show starts: positive values show the video's own primary subtitles later, negative values earlier. Subtitle & Sound Sync in the player adjusts a show for all its episodes.")) {
                            TVSettingsLink(title: L10n.text("Primary Subtitle Delay"), value: SubtitleDelay.title(delay)) {
                                TVSubtitleValuePage(title: L10n.text("Primary Subtitle Delay"), value: $delay,
                                                    range: SubtitleDelay.range, step: SubtitleDelay.step, standard: 0, format: SubtitleDelay.title)
                            }
                        }
                    }
                    TVSettingsSection {
                        TVSettingsAction(title: L10n.text("Reset to Standard")) { style = slot.standardStyle }
                            .disabled(style == slot.standardStyle)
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
        .fullScreenCover(isPresented: $positioning) { TVSubtitlePositioner(style: $style) }
    }

    /// #2725: the row's value, named as the novel reader's script picker names the same three choices.
    private static func scriptTitle(_ script: NovelScript) -> String { TVSubtitleStyleMenu.scriptTitle(script) }

    private static func next<Choice: CaseIterable & Equatable>(_ choice: Choice) -> Choice where Choice.AllCases == [Choice] {
        let all = Choice.allCases
        return all[((all.firstIndex(of: choice) ?? 0) + 1) % all.count]
    }
}

/// The subtitle over the whole screen, at the size it plays: each press of an arrow (or swipe) moves it a step,
/// Select or Menu puts it down. The picture is the only thing that can be focused, so the arrows can't leave it.
private struct TVSubtitlePositioner: View {
    @Binding var style: SubtitleStyle
    @Environment(\.dismiss) private var dismiss
    private let step = 0.02

    var body: some View {
        ZStack(alignment: .top) {
            Color.black
            SubtitlePreview(style: $style, guides: true, cornerRadius: 0)
            Label(L10n.text("Swipe or press the arrows to move the subtitle. Press Select when it's in place."),
                  systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                .font(.system(size: 26, weight: .medium))
                .padding(.horizontal, 28).padding(.vertical, 14)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 60)
            // The one focusable thing on screen: it takes the arrows, and Select puts the subtitle down.
            Button { dismiss() } label: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                .buttonStyle(BareButtonStyle())
                .onMoveCommand { direction in
                    switch direction {
                    case .up: style = style.moved(dx: 0, dy: -step, from: style, snaps: false)
                    case .down: style = style.moved(dx: 0, dy: step, from: style, snaps: false)
                    case .left: style = style.moved(dx: -step, dy: 0, from: style, snaps: false)
                    case .right: style = style.moved(dx: step, dy: 0, from: style, snaps: false)
                    @unknown default: break
                    }
                }
                .accessibilityLabel(L10n.text("Adjust Position"))
        }
        .ignoresSafeArea()
    }

    private struct BareButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }
}

/// A TV remote can step in either direction without cycling past the minimum.
struct TVSubtitleValuePage: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let standard: Double
    let format: (Double) -> String
    /// The number last chosen here. A pushed page isn't drawn again for a binding made of closures, so it stood still
    /// while the colour under it changed (#10170).
    @State private var chosen: Double?

    var body: some View {
        let value = chosen ?? self.value
        TVSettingsSubpage(symbol: "slider.horizontal.3", title: title) {
            TVSettingsSection(title: format(value)) {
                TVSettingsAction(title: L10n.text("Smaller")) { choose(max(range.lowerBound, value - step)) }
                    .disabled(value <= range.lowerBound)
                TVSettingsAction(title: L10n.text("Larger")) { choose(min(range.upperBound, value + step)) }
                    .disabled(value >= range.upperBound)
                TVSettingsAction(title: L10n.text("Reset")) { choose(standard) }
                    .disabled(abs(value - standard) < 0.0001)
            }
        }
    }

    private func choose(_ new: Double) {
        chosen = new
        value = new
    }
}

/// tvOS has no ColorPicker: edit the same RGBA components with focusable native rows.
private struct TVSubtitleColorPage: View {
    let title: String
    @Binding var color: SubtitleStyle.RGBA
    var body: some View {
        TVSettingsSubpage(symbol: "paintpalette", title: title) {
            TVSettingsSection {
                RoundedRectangle(cornerRadius: 12).fill(color.swiftUIColor).frame(height: 80)
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.4)))
                channel("Red", \.red)
                channel("Green", \.green)
                channel("Blue", \.blue)
                channel("Opacity", \.alpha)
            }
        }
    }
    private func channel(_ title: String, _ key: WritableKeyPath<SubtitleStyle.RGBA, Double>) -> some View {
        TVSettingsLink(title: L10n.text(title), value: color[keyPath: key].formatted(.percent.precision(.fractionLength(0)))) {
            TVSubtitleValuePage(title: L10n.text(title), value: $color[dynamicMember: key],
                                range: 0...1, step: 0.05, standard: key == \.alpha ? 1 : 0,
                                format: { $0.formatted(.percent.precision(.fractionLength(0))) })
        }
    }
}

/// The fonts installed on the TV, the chosen one ticked.
private struct TVSubtitleFontPage: View {
    @Binding var style: SubtitleStyle
    var body: some View {
        TVSettingsSubpage(symbol: "textformat", title: L10n.text("Font")) {
            TVSettingsSection {
                ForEach(SubtitleFonts.choices, id: \.self) { family in
                    Button { style.font = family } label: {
                        TVSettingsRowLabel(title: SubtitleFonts.title(family)) {
                            if style.font == family { Image(systemName: "checkmark").font(.system(size: 26, weight: .semibold)) }
                        }
                    }
                    .glassRow()
                }
            }
        }
    }
}

/// The player's Subtitle Style menu (#3734, #3560): the common choices of the editor above, saved at once, so the
/// playing video's subtitles take them live (`SubtitleStyle.changed`) while it plays on. The rest of the editor
/// stays in Settings.
enum TVSubtitleStyleMenu {
    @MainActor static func make(secondary: Bool) -> UIMenu {
        var children = items(for: .primary)
        if secondary {
            children.append(UIMenu(title: SubtitleStyle.Slot.secondary.title, image: MenuIcon.uiImage("captions.bubble"),
                                   children: items(for: .secondary)))
        }
        return UIMenu(title: L10n.text("Subtitle Style"), image: MenuIcon.uiImage("textformat.size"), children: children)
    }

    @MainActor private static func items(for slot: SubtitleStyle.Slot) -> [UIMenuElement] {
        let style = SubtitleStyle.load(for: slot)
        let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0))
        var sizes: [Double] = [3, 3.5, 4, 4.5, 5, 5.5, 6, 7, 8, 9]
        if !sizes.contains(where: { abs($0 - style.size) < 0.001 }) { sizes.append(style.size); sizes.sort() }
        var opacities: [Double] = [0.25, 0.5, 0.75, 1]
        if !opacities.contains(where: { abs($0 - style.opacity) < 0.001 }) { opacities.append(style.opacity); opacities.sort() }
        let spot = SubtitleSpot.of(style)
        return [
            choices(L10n.text("Size"), "textformat.size", sizes, slot: slot, title: { ($0 / 5).formatted(percent) },
                    isOn: { abs($0 - style.size) < 0.001 }) { $0.size = $1 },
            choices(L10n.text("Position"), "arrow.up.and.down", SubtitleSpot.allCases, slot: slot, title: \.title,
                    isOn: { $0 == spot }) { $1.apply(to: &$0) },
            choices(L10n.text("Opacity"), "circle.lefthalf.filled", opacities, slot: slot, title: { $0.formatted(percent) },
                    isOn: { abs($0 - style.opacity) < 0.001 }) { $0.opacity = $1 },
            UIAction(title: L10n.text("Use Custom Style"), state: style.usesCustomStyle ? .on : .off) { _ in
                change(slot) { $0.usesCustomStyle.toggle() }
            },
            choices(L10n.text("Color"), "paintpalette", SubtitleStyle.TextColor.allCases, slot: slot, title: \.title,
                    isOn: { style.customColor == nil && $0 == style.color }) { $0.color = $1; $0.customColor = nil },
            UIAction(title: L10n.text("Bold"), state: style.bold ? .on : .off) { _ in change(slot) { $0.bold.toggle() } },
            choices(L10n.text("Shadow"), "shadow", SubtitleStyle.Edge.allCases, slot: slot, title: \.title,
                    isOn: { $0 == style.edge }) { $0.edge = $1 },
            choices(L10n.text("Background"), "rectangle.fill", SubtitleStyle.Backdrop.allCases, slot: slot, title: \.title,
                    isOn: { style.backgroundColor == nil && $0 == style.backdrop }) { $0.backdrop = $1; $0.backgroundColor = nil },
            choices(L10n.text("Chinese Script"), "character", NovelScript.allCases, slot: slot, title: scriptTitle,
                    isOn: { $0 == style.script }) { $0.script = $1 },
            UIMenu(options: .displayInline, children: [
                UIAction(title: L10n.text("Reset to Standard"), image: MenuIcon.uiImage("arrow.counterclockwise"),
                         attributes: style == slot.standardStyle ? [.disabled] : []) { _ in slot.standardStyle.save(for: slot) },
            ]),
        ]
    }

    @MainActor private static func choices<Choice: Sendable>(_ title: String, _ symbol: String, _ options: [Choice], slot: SubtitleStyle.Slot,
                                                              title name: (Choice) -> String, isOn: (Choice) -> Bool,
                                                              set: @escaping @MainActor @Sendable (inout SubtitleStyle, Choice) -> Void) -> UIMenu {
        UIMenu(title: title, image: MenuIcon.uiImage(symbol), children: options.map { option in
            UIAction(title: name(option), state: isOn(option) ? .on : .off) { _ in change(slot) { set(&$0, option) } }
        })
    }

    /// The style saved after `edit`, which the player's subtitles follow at once.
    @MainActor private static func change(_ slot: SubtitleStyle.Slot, _ edit: (inout SubtitleStyle) -> Void) {
        var style = SubtitleStyle.load(for: slot)
        edit(&style)
        style.save(for: slot)
    }

    /// #2725: the choice named as the novel reader's script picker names the same three.
    static func scriptTitle(_ script: NovelScript) -> String {
        switch script {
        case .original: L10n.text("Original Text")
        case .traditional: L10n.text("Traditional")
        case .simplified: L10n.text("Simplified")
        }
    }
}
#endif

#if !os(tvOS)
/// Subtitle Style in the player's menus on iPhone, iPad and the Mac (#6578), as Apple TV has it (`TVSubtitleStyleMenu`):
/// the size, place and opacity, and the second line's when one shows, changed on the playing video
/// (`SubtitleStyle.changed`). More… opens the whole editor over the player.
struct PlayerSubtitleStyleMenu: View {
    /// A second line is showing: its look is offered too.
    var secondary: Bool
    /// The choices as rows of the player panel's Subtitles page (`PlayerPanel`), the second line's in a section
    /// of their own, rather than a submenu.
    var inline = false
    let more: () -> Void
    @State private var primary = SubtitleStyle.load()
    @State private var second = SubtitleStyle.load(for: .secondary)

    var body: some View {
        if inline { rows } else { menu }
    }

    private var rows: some View {
        Group {
            Section(L10n.text("Subtitle Style")) {
                choices(for: .primary)
                Button(action: more) { Label(L10n.text("More…"), menuIcon: "slider.horizontal.3") }
                    .accessibilityIdentifier("player.subtitleSettings")
            }
            if secondary {
                Section(SubtitleStyle.Slot.secondary.title) { choices(for: .secondary) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: SubtitleStyle.changed)) { _ in
            primary = SubtitleStyle.load(); second = SubtitleStyle.load(for: .secondary)
        }
    }

    private var menu: some View {
        Menu {
            choices(for: .primary)
            if secondary {
                Menu { choices(for: .secondary) } label: { Label(SubtitleStyle.Slot.secondary.title, menuIcon: "captions.bubble") }
            }
            Divider()
            Button(action: more) { Label(L10n.text("More…"), menuIcon: "slider.horizontal.3") }
                .accessibilityIdentifier("player.subtitleSettings")
        } label: {
            Label(L10n.text("Subtitle Style"), menuIcon: "textformat.size")
        }
        .accessibilityIdentifier("player.subtitleStyle")
        .onReceive(NotificationCenter.default.publisher(for: SubtitleStyle.changed)) { _ in
            primary = SubtitleStyle.load(); second = SubtitleStyle.load(for: .secondary)
        }
    }

    @ViewBuilder private func choices(for slot: SubtitleStyle.Slot) -> some View {
        let style = slot == .primary ? primary : second
        let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0))
        Picker(selection: Binding(get: { Self.option(style.size, in: Self.sizes) }, set: { size in change(slot) { $0.size = size } })) {
            ForEach(Self.with(style.size, Self.sizes), id: \.self) { Text(($0 / 5).formatted(percent)).tag($0) }
        } label: { Label(L10n.text("Size"), menuIcon: "textformat.size") }
        .pickerStyle(.menu)
        Picker(selection: Binding(get: { SubtitleSpot.of(style) }, set: { spot in if let spot { change(slot) { spot.apply(to: &$0) } } })) {
            ForEach(SubtitleSpot.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            // Dragged somewhere else in the editor: said so, not offered.
            if SubtitleSpot.of(style) == nil { Text(L10n.text("Custom")).tag(SubtitleSpot?.none) }
        } label: { Label(L10n.text("Position"), menuIcon: "arrow.up.and.down") }
        .pickerStyle(.menu)
        Picker(selection: Binding(get: { Self.option(style.opacity, in: Self.opacities) }, set: { opacity in change(slot) { $0.opacity = opacity } })) {
            ForEach(Self.with(style.opacity, Self.opacities), id: \.self) { Text($0.formatted(percent)).tag($0) }
        } label: { Label(L10n.text("Opacity"), menuIcon: "circle.lefthalf.filled") }
        .pickerStyle(.menu)
    }

    /// Apple TV's steps: 60% to 180% of the standard size, and four opacities.
    static let sizes: [Double] = [3, 3.5, 4, 4.5, 5, 5.5, 6, 7, 8, 9]
    static let opacities: [Double] = [0.25, 0.5, 0.75, 1]

    /// The steps with `value` among them when the editor set one between them, so it shows as chosen.
    static func with(_ value: Double, _ steps: [Double]) -> [Double] {
        steps.contains { abs($0 - value) < 0.001 } ? steps : (steps + [value]).sorted()
    }

    /// The step `value` is, give or take rounding, else `value` itself.
    static func option(_ value: Double, in steps: [Double]) -> Double {
        steps.first { abs($0 - value) < 0.001 } ?? value
    }

    /// Saved after `edit`, which the playing video's subtitles follow at once.
    private func change(_ slot: SubtitleStyle.Slot, _ edit: (inout SubtitleStyle) -> Void) {
        var style = SubtitleStyle.load(for: slot)
        edit(&style)
        style.save(for: slot)
        if slot == .primary { primary = style.clamped } else { second = style.clamped }
    }
}
#endif
