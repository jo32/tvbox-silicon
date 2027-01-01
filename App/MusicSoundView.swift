import SwiftUI
import TVCore

/// Music Settings › Sound (and Sound in Now Playing's menu): the equalizer, effects, volume levelling and crossfade
/// (#1861, #4396, #4407, #4480). Everything starts off; turning something on changes nothing else.
struct MusicSoundView: View {
    var body: some View {
        #if os(tvOS)
        MusicSoundTVPage()
        #else
        MusicSheet(title: L10n.text("Sound"), symbol: "slider.vertical.3") { MusicSoundForm() }
        #endif
    }
}

enum MusicSoundText {
    /// A band's name: "31 Hz" ... "1 kHz" ... "16 kHz".
    static func band(_ index: Int) -> String {
        let label = MusicEqualizerDesign.labels[index]
        return label.hasSuffix("K") ? L10n.text("%@ kHz", String(label.dropLast())) : L10n.text("%@ Hz", label)
    }
    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
    static func decibels(_ value: Double) -> String { value == 0 ? "0 dB" : String(format: "%+.1f dB", value) }
    static func effect(_ value: Double, neutral: Double = 0) -> String { value == neutral ? L10n.text("Off") : percent(value) }
    static func seconds(_ value: Double) -> String { L10n.text("%lld sec", Int(value.rounded())) }
    static var headroomNote: String { L10n.text("Boosts are balanced automatically: the loudest part of the curve is taken off the whole song, so nothing distorts.") }
    static var bassDetail: String { L10n.text("Deeper bass, with overtones small speakers can play.") }
    static var vocalDetail: String { L10n.text("Brings voices forward without changing the instruments at the sides.") }
    static var widthDetail: String { L10n.text("Wider or narrower stereo; the bass stays in the center. 0% is mono.") }
    static var crossfeedDetail: String { L10n.text("For headphones: each ear also hears a little of the other side, as with speakers.") }
    static var levellingNote: String {
        L10n.text("Plays every song at about the same loudness. Songs are measured as they play, and downloaded songs before they start; a song heard for the first time settles within its first seconds.")
    }
    static var mixNote: String {
        L10n.text("Music keeps playing when another app plays sound, and starting music doesn't stop the other app.")
    }
    /// Apple: only an app whose audio session doesn't mix becomes the Now Playing app (WWDC22, session 110338).
    static var mixControlsNote: String {
        L10n.text("While this is on, the Lock Screen, Control Center and headphone buttons may not control music.")
    }
    static var crossfadeNote: String {
        L10n.text("Fades each song into the next. Never between tracks of an album played in order, and not with Repeat One.")
    }
    static var unreachableNote: String { L10n.text("This stream can't be changed by Sound (it is HLS). Songs from music channels and downloaded songs can.") }

    /// The headroom the automatic gain keeps for the current settings.
    static func headroom(_ settings: MusicSoundSettings) -> Double {
        let params = MusicEqualizerDesign.parameters(settings)
        return params.gain_db - (settings.equalizer ? settings.curve.preamp : 0)
    }
}

/// The equalizer's response as a curve over 20 Hz to 20 kHz, with a handle on each band; dragging a handle sets its
/// band. On Apple TV it only shows (the rows beside it set the bands), the band in focus marked.
struct MusicEqualizerGraph: View {
    let settings: MusicSoundSettings
    var focusedBand: Int?
    var onChange: ((Int, Double) -> Void)?
    @State private var dragging: Int?

    private static let samples: [Double] = (0...120).map { 20 * pow(1000, Double($0) / 120) }
    private static func x(_ frequency: Double, width: CGFloat) -> CGFloat {
        CGFloat(log2(frequency / 20) / log2(1000)) * width
    }

    var body: some View {
        let response = MusicEqualizerDesign.response(settings, at: Self.samples)
        let bands = settings.curve.bands
        let preamp = settings.curve.preamp
        GeometryReader { proxy in
            let width = proxy.size.width, height = proxy.size.height
            let inset: CGFloat = 12
            let plot = height - inset * 2
            let y = { (db: Double) -> CGFloat in inset + CGFloat((12 - min(15, max(-15, db))) / 24) * plot }
            Canvas { context, _ in
                for db in [-12.0, -6, 0, 6, 12] {
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y(db))); line.addLine(to: CGPoint(x: width, y: y(db)))
                    context.stroke(line, with: .color(.secondary.opacity(db == 0 ? 0.45 : 0.18)), lineWidth: db == 0 ? 1 : 0.5)
                }
                for frequency in MusicEqualizerDesign.frequencies {
                    var line = Path()
                    let at = Self.x(frequency, width: width)
                    line.move(to: CGPoint(x: at, y: inset)); line.addLine(to: CGPoint(x: at, y: height - inset))
                    context.stroke(line, with: .color(.secondary.opacity(0.1)), lineWidth: 0.5)
                }
                var curve = Path()
                for (index, frequency) in Self.samples.enumerated() {
                    let point = CGPoint(x: Self.x(frequency, width: width), y: y(response[index]))
                    if index == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
                }
                var area = curve
                area.addLine(to: CGPoint(x: width, y: y(0))); area.addLine(to: CGPoint(x: 0, y: y(0))); area.closeSubpath()
                context.fill(area, with: .color(Brand.accent.opacity(0.14)))
                context.stroke(curve, with: .color(Brand.accent), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                for band in bands.indices {
                    let center = CGPoint(x: Self.x(MusicEqualizerDesign.frequencies[band], width: width), y: y(bands[band] + preamp))
                    let active = band == dragging || band == focusedBand
                    let radius: CGFloat = active ? 9 : 6
                    let dot = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                    context.fill(dot, with: .color(active ? Brand.accent : Color(white: 0.97)))
                    context.stroke(dot, with: .color(Brand.accent), lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            #if !os(tvOS)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    guard let onChange, width > 0 else { return }
                    let band = dragging ?? Self.nearest(drag.startLocation.x, width: width)
                    dragging = band
                    let db = 12 - Double((drag.location.y - inset) / plot) * 24 - preamp
                    onChange(band, min(12, max(-12, db)))
                }
                .onEnded { _ in dragging = nil }, including: onChange != nil ? .all : .subviews)
            #endif
        }
        #if os(tvOS)
        // The rows beside it set the bands.
        .accessibilityHidden(true)
        #else
        .accessibilityRepresentation {
            VStack {
                ForEach(bands.indices, id: \.self) { band in
                    Slider(value: Binding(get: { bands[band] }, set: { onChange?(band, $0) }), in: -12...12, step: 0.5) {
                        Text(MusicSoundText.band(band))
                    }
                    .accessibilityValue(MusicSoundText.decibels(bands[band]))
                }
            }
        }
        #endif
    }

    private static func nearest(_ x: CGFloat, width: CGFloat) -> Int {
        MusicEqualizerDesign.frequencies.indices.min { abs(Self.x(MusicEqualizerDesign.frequencies[$0], width: width) - x) < abs(Self.x(MusicEqualizerDesign.frequencies[$1], width: width) - x) } ?? 0
    }
}

#if !os(tvOS)
/// The bands' names and values under the curve, each under its handle.
private struct MusicEqualizerLabels: View {
    let bands: [Double]
    var body: some View {
        GeometryReader { proxy in
            ForEach(bands.indices, id: \.self) { band in
                VStack(spacing: 1) {
                    Text(MusicEqualizerDesign.labels[band]).font(.caption2.weight(.semibold))
                    Text(bands[band] == 0 ? "0" : String(format: "%+.1f", bands[band])).font(.caption2).foregroundStyle(.secondary)
                }
                .monospacedDigit()
                .fixedSize()
                .position(x: CGFloat(log2(MusicEqualizerDesign.frequencies[band] / 20) / log2(1000)) * proxy.size.width, y: proxy.size.height / 2)
            }
        }
        .frame(height: 30)
        .accessibilityHidden(true)
    }
}

struct MusicSoundForm: View {
    @State private var naming = false
    @State private var renaming = false
    @State private var draftName = ""

    var body: some View {
        let sound = MusicSoundController.shared
        Form {
            Section {
                Toggle(L10n.text("Equalizer"), isOn: binding(\.equalizer)).settingsSwitch()
                    .accessibilityIdentifier("music.sound.equalizer")
                if sound.settings.equalizer {
                    VStack(spacing: 4) {
                        MusicEqualizerGraph(settings: sound.settings) { band, value in sound.setBand(band, to: value) }
                            .frame(height: 190)
                        MusicEqualizerLabels(bands: sound.settings.curve.bands)
                    }
                    .padding(.vertical, 6)
                    presetMenu(sound)
                    HStack(spacing: 12) {
                        Text(L10n.text("Preamp"))
                        Slider(value: Binding(get: { sound.settings.curve.preamp }, set: { sound.setPreamp($0) }), in: -12...12)
                        Text(MusicSoundText.decibels(sound.settings.curve.preamp)).monospacedDigit().foregroundStyle(.secondary)
                            .frame(minWidth: 64, alignment: .trailing)
                    }
                }
            } footer: {
                if sound.settings.equalizer {
                    let headroom = MusicSoundText.headroom(sound.settings)
                    Text(MusicSoundText.headroomNote + (headroom < -0.05 ? " " + L10n.text("Now: %@.", MusicSoundText.decibels(headroom)) : ""))
                }
            }
            Section {
                effect(L10n.text("Bass Boost"), MusicSoundText.bassDetail, binding(\.bass), 0...1) { MusicSoundText.effect($0) }
                effect(L10n.text("Vocal Clarity"), MusicSoundText.vocalDetail, binding(\.vocal), 0...1) { MusicSoundText.effect($0) }
                effect(L10n.text("Stereo Width"), MusicSoundText.widthDetail, binding(\.width), 0...2) { MusicSoundText.effect($0, neutral: 1) }
                effect(L10n.text("Headphone Crossfeed"), MusicSoundText.crossfeedDetail, binding(\.crossfeed), 0...1) { MusicSoundText.effect($0) }
            } header: {
                Text(L10n.text("Effects"))
            }
            Section {
                Toggle(L10n.text("Volume Leveling"), isOn: binding(\.levelling)).settingsSwitch()
                    .accessibilityIdentifier("music.sound.levelling")
            } footer: {
                Text(MusicSoundText.levellingNote)
            }
            Section {
                Toggle(L10n.text("Crossfade"), isOn: binding(\.crossfade)).settingsSwitch()
                    .accessibilityIdentifier("music.sound.crossfade")
                if sound.settings.crossfade {
                    HStack(spacing: 12) {
                        Text(L10n.text("Length"))
                        Slider(value: binding(\.crossfadeSeconds), in: MusicSoundSettings.crossfadeRange, step: 1)
                        Text(MusicSoundText.seconds(sound.settings.crossfadeSeconds)).monospacedDigit().foregroundStyle(.secondary)
                            .frame(minWidth: 52, alignment: .trailing)
                    }
                }
            } footer: {
                Text(MusicSoundText.crossfadeNote)
            }
            #if !os(macOS)
            // No audio session to mix on the Mac: apps already play alongside each other there (#8266).
            Section {
                Toggle(L10n.text("Play Alongside Other Apps"), isOn: binding(\.mixWithOthers)).settingsSwitch()
                    .accessibilityIdentifier("music.sound.mixWithOthers")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(MusicSoundText.mixNote)
                    Text(MusicSoundText.mixControlsNote)
                }
            }
            #endif
            if sound.unreachable {
                Section {
                    Label(MusicSoundText.unreachableNote, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Brand.amber)
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .alert(L10n.text("Save as Preset"), isPresented: $naming) {
            TextField(L10n.text("Name"), text: $draftName)
            Button(L10n.text("Save")) { sound.savePreset(named: draftName) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        .alert(L10n.text("Rename Preset"), isPresented: $renaming) {
            TextField(L10n.text("Name"), text: $draftName)
            Button(L10n.text("Save")) { if let id = sound.settings.preset { sound.renamePreset(id, to: draftName) } }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<MusicSoundSettings, Value>) -> Binding<Value> {
        Binding(get: { MusicSoundController.shared.settings[keyPath: path] }, set: { MusicSoundController.shared.settings[keyPath: path] = $0 })
    }

    private func presetMenu(_ sound: MusicSoundController) -> some View {
        Menu {
            Section {
                ForEach(MusicSoundPreset.presets) { preset in presetButton(preset, sound) }
            }
            if !sound.customPresets.isEmpty {
                Section(L10n.text("My Presets")) {
                    ForEach(sound.customPresets) { preset in presetButton(preset, sound) }
                }
            }
            Section {
                Button { draftName = ""; naming = true } label: { Label(L10n.text("Save as Preset…"), menuIcon: "plus") }
                    .disabled(!sound.canSavePreset)
                if let current = sound.currentPreset, current.isCustom {
                    Button { draftName = current.name ?? ""; renaming = true } label: { Label(L10n.text("Rename Preset…"), menuIcon: "pencil") }
                    Button(role: .destructive) { sound.deletePreset(current.id) } label: { Label(L10n.text("Delete Preset"), menuIcon: "trash") }
                }
            }
        } label: {
            HStack {
                Text(L10n.text("Preset")).foregroundStyle(.primary)
                Spacer()
                Text(sound.presetName).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("music.sound.preset")
    }

    private func presetButton(_ preset: MusicSoundPreset, _ sound: MusicSoundController) -> some View {
        Button { sound.choose(preset) } label: {
            if sound.settings.preset == preset.id { Label(MusicSoundController.title(preset), menuIcon: "checkmark") }
            else { Text(MusicSoundController.title(preset)) }
        }
    }

    private func effect(_ title: String, _ detail: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        text: @escaping (Double) -> String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(text(value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: 0.05)
                .accessibilityLabel(title)
                .accessibilityValue(text(value.wrappedValue))
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
#endif

#if os(tvOS)
/// Sound on Apple TV: the curve on the left, rows on the right. Each band is a row; left and right on the remote move
/// it a decibel (as every value row here does), up and down go between bands.
struct MusicSoundTVPage: View {
    @FocusState private var focusedBand: Int?
    @State private var showsPresets = false

    var body: some View {
        let sound = MusicSoundController.shared
        TVSettingsSubpage(title: L10n.text("Sound"), subtitle: sound.summary) {
            if sound.settings.equalizer {
                MusicEqualizerGraph(settings: sound.settings, focusedBand: focusedBand)
                    .frame(width: 520, height: 300)
            } else {
                TVSettingsSymbol(name: "slider.vertical.3")
            }
        } content: {
            TVSettingsSection(footer: sound.settings.equalizer ? MusicSoundText.headroomNote : nil) {
                TVSettingsToggle(title: L10n.text("Equalizer"), isOn: binding(\.equalizer))
                if sound.settings.equalizer {
                    Button { showsPresets = true } label: {
                        TVSettingsRowLabel(title: L10n.text("Preset"), value: sound.presetName, chevron: true)
                    }
                    .glassRow()
                    ForEach(MusicEqualizerDesign.frequencies.indices, id: \.self) { band in
                        MusicSoundStepper(title: MusicSoundText.band(band),
                                          value: Binding(get: { sound.settings.curve.bands[band] }, set: { sound.setBand(band, to: $0) }),
                                          range: -12...12, step: 1, text: MusicSoundText.decibels)
                            .focused($focusedBand, equals: band)
                    }
                    MusicSoundStepper(title: L10n.text("Preamp"), value: Binding(get: { sound.settings.curve.preamp }, set: { sound.setPreamp($0) }),
                                      range: -12...12, step: 1, text: MusicSoundText.decibels)
                }
            }
            TVSettingsSection(title: L10n.text("Effects")) {
                MusicSoundStepper(title: L10n.text("Bass Boost"), detail: MusicSoundText.bassDetail, value: binding(\.bass), range: 0...1, step: 0.1) { MusicSoundText.effect($0) }
                MusicSoundStepper(title: L10n.text("Vocal Clarity"), detail: MusicSoundText.vocalDetail, value: binding(\.vocal), range: 0...1, step: 0.1) { MusicSoundText.effect($0) }
                MusicSoundStepper(title: L10n.text("Stereo Width"), detail: MusicSoundText.widthDetail, value: binding(\.width), range: 0...2, step: 0.1) { MusicSoundText.effect($0, neutral: 1) }
                MusicSoundStepper(title: L10n.text("Headphone Crossfeed"), detail: MusicSoundText.crossfeedDetail, value: binding(\.crossfeed), range: 0...1, step: 0.1) { MusicSoundText.effect($0) }
            }
            TVSettingsSection(footer: MusicSoundText.levellingNote) {
                TVSettingsToggle(title: L10n.text("Volume Leveling"), isOn: binding(\.levelling))
            }
            TVSettingsSection(footer: MusicSoundText.crossfadeNote) {
                TVSettingsToggle(title: L10n.text("Crossfade"), isOn: binding(\.crossfade))
                if sound.settings.crossfade {
                    MusicSoundStepper(title: L10n.text("Length"), value: binding(\.crossfadeSeconds), range: MusicSoundSettings.crossfadeRange, step: 1,
                                      text: MusicSoundText.seconds)
                }
            }
            TVSettingsSection(footer: MusicSoundText.mixNote) {
                TVSettingsToggle(title: L10n.text("Play Alongside Other Apps"), isOn: binding(\.mixWithOthers))
            }
            if sound.unreachable {
                TVSettingsSection(footer: MusicSoundText.unreachableNote) { EmptyView() }
            }
        }
        .fullScreenCover(isPresented: $showsPresets) { MusicSoundTVPresets() }
    }

    private func binding<Value>(_ path: WritableKeyPath<MusicSoundSettings, Value>) -> Binding<Value> {
        Binding(get: { MusicSoundController.shared.settings[keyPath: path] }, set: { MusicSoundController.shared.settings[keyPath: path] = $0 })
    }
}

/// A value as a row: left and right on the remote step it; selecting the row steps it up, wrapping round.
struct MusicSoundStepper: View {
    let title: String
    var detail: String? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let text: (Double) -> String

    var body: some View {
        Button { set(value + step > range.upperBound + 1e-9 ? range.lowerBound : value + step) } label: {
            TVSettingsRowLabel(title: title, detail: detail, value: text(value)) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").opacity(value > range.lowerBound ? 1 : 0.25)
                    Image(systemName: "chevron.right").opacity(value < range.upperBound ? 1 : 0.25)
                }
                .font(.system(size: 20, weight: .semibold)).foregroundStyle(.tertiary)
            }
        }
        .glassRow()
        .onMoveCommand { direction in
            switch direction {
            case .left: set(value - step)
            case .right: set(value + step)
            default: break
            }
        }
        .accessibilityValue(text(value))
        .accessibilityAdjustableAction { direction in set(value + (direction == .increment ? step : -step)) }
    }

    private func set(_ new: Double) {
        let stepped = (new / step).rounded() * step
        value = min(range.upperBound, max(range.lowerBound, stepped))
    }
}

/// The presets, the app's and the listener's; selecting one uses it. Hold a preset of yours to delete it.
private struct MusicSoundTVPresets: View {
    @State private var naming = false
    @State private var draftName = ""

    var body: some View {
        let sound = MusicSoundController.shared
        TVSettingsSubpage(title: L10n.text("Preset"), subtitle: sound.presetName) {
            MusicEqualizerGraph(settings: sound.settings).frame(width: 520, height: 300)
        } content: {
            TVSettingsSection {
                ForEach(MusicSoundPreset.presets) { preset in row(preset, sound) }
            }
            if !sound.customPresets.isEmpty {
                TVSettingsSection(title: L10n.text("My Presets")) {
                    ForEach(sound.customPresets) { preset in
                        row(preset, sound).contextMenu {
                            Button(role: .destructive) { sound.deletePreset(preset.id) } label: { Label(L10n.text("Delete Preset"), menuIcon: "trash") }
                        }
                    }
                }
            }
            if sound.canSavePreset {
                TVSettingsSection {
                    TVSettingsAction(title: L10n.text("Save as Preset…")) { draftName = ""; naming = true }
                }
            }
        }
        .alert(L10n.text("Save as Preset"), isPresented: $naming) {
            TextField(L10n.text("Name"), text: $draftName)
            Button(L10n.text("Save")) { sound.savePreset(named: draftName) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
    }

    private func row(_ preset: MusicSoundPreset, _ sound: MusicSoundController) -> some View {
        Button { sound.choose(preset) } label: {
            TVSettingsRowLabel(title: MusicSoundController.title(preset)) {
                if sound.settings.preset == preset.id { Image(systemName: "checkmark").font(.system(size: 24, weight: .semibold)) }
            }
        }
        .glassRow()
    }
}
#endif

/// The song's quality in Now Playing (#4882): what plays now, read from the audio, and the quality for this song or as
/// the default (Music Settings › Audio Quality).
enum MusicQualityChoice: CaseIterable, Identifiable {
    case hiRes, lossless, high, standard
    var id: Self { self }
    var preference: MusicQualityPreference {
        switch self {
        case .hiRes: .hiResPreferred
        case .lossless: .losslessOnly
        case .high: .high
        case .standard: .standard
        }
    }
    var title: String {
        switch self {
        case .hiRes: L10n.text("Hi-Res")
        case .lossless: L10n.text("Lossless")
        case .high: L10n.text("High (320 kbps)")
        case .standard: L10n.text("Standard (128 kbps)")
        }
    }
    /// The tier a stream's format belongs to.
    static func of(_ format: MusicAudioFormat?) -> MusicQualityChoice? {
        guard let format, format.codec != .unknown else { return nil }
        if format.isHiRes { return .hiRes }
        if format.isLossless { return .lossless }
        guard let bitrate = format.bitrate else { return nil }
        return bitrate >= 250 ? .high : .standard
    }
}

#if !os(tvOS)
/// One of the per-place audio quality pickers (#8155): Wi‑Fi streaming, cellular streaming or downloads. Follow
/// Default leaves it to the single Audio Quality choice.
struct MusicSlotQualityPicker: View {
    let slot: MusicQualitySlot
    @Binding var selection: MusicQualityPreference?
    var inMenu = false

    var body: some View {
        Picker(selection: $selection) {
            Text(L10n.text("Follow Default")).tag(MusicQualityPreference?.none)
            ForEach(MusicQualityPreference.allCases, id: \.self) { choice in
                Text(choice.name).tag(Optional(choice))
            }
        } label: {
            if inMenu {
                Label(slot.title, menuIcon: slot == .wifi ? "globe" : slot.symbol)
            } else {
                Label { Text(slot.title) } icon: { SettingsIcon(symbol: slot.symbol, tint: .blue) }
            }
        }
        .accessibilityIdentifier("music.quality." + slot.rawValue)
    }
}

struct MusicQualityMenu: View {
    @Environment(Store.self) private var store

    var body: some View {
        let music = store.music
        let format = music.selection?.probe.format
        let current = MusicQualityChoice.of(format)
        Menu {
            Section(L10n.text("This Song")) {
                ForEach(MusicQualityChoice.allCases) { choice in
                    Button { music.playQuality(choice.preference) } label: {
                        if choice == current { Label(choice.title, menuIcon: "checkmark") } else { Text(choice.title) }
                    }
                    .disabled(music.selection == nil || music.changingQuality)
                }
            }
            Picker(selection: Binding(get: { music.preferences.quality }, set: { music.preferences.quality = $0 })) {
                ForEach(MusicQualityPreference.allCases, id: \.self) { Text($0.name).tag($0) }
            } label: {
                Text(L10n.text("Default Audio Quality"))
            }
            .pickerStyle(.menu)
            // Wi‑Fi, cellular and download quality, each following the default until chosen (#8155).
            Section(L10n.text("Per Network")) {
                ForEach(MusicQualitySlot.allCases) { slot in
                    MusicSlotQualityPicker(slot: slot, selection: Binding(get: { music.preferences[slot] },
                                                                         set: { music.preferences[slot] = $0 }), inMenu: true)
                        .pickerStyle(.menu)
                }
            }
        } label: {
            // A label and a second line, as Skip intro / outro: a menu shows the line under the title.
            Label(L10n.text("Audio Quality"), systemImage: music.changingQuality ? "hourglass" : "waveform")
            Text(format.map { $0.codec == .unknown ? L10n.text("Quality to be confirmed") : $0.label } ?? L10n.text("Quality to be confirmed"))
        }
        .accessibilityIdentifier("music.quality")
    }
}

/// Sound… in Now Playing's menu.
struct MusicSoundMenuButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(L10n.text("Sound…"), menuIcon: "slider.vertical.3")
            Text(MusicSoundController.shared.summary)
        }
        .accessibilityIdentifier("music.sound")
    }
}
#endif

#if os(tvOS)
/// Quality and Sound in Now Playing's transport bar on Apple TV.
@MainActor enum MusicTVSoundMenus {
    static func quality(_ music: MusicPlaybackSession) -> UIMenu {
        let format = music.selection?.probe.format
        let current = MusicQualityChoice.of(format)
        let song = MusicQualityChoice.allCases.map { choice in
            UIAction(title: choice.title, attributes: music.changingQuality ? .disabled : [], state: choice == current ? .on : .off) { _ in
                if choice != current { music.playQuality(choice.preference) }
            } as UIMenuElement
        }
        let defaults = MusicQualityPreference.allCases.map { preference in
            UIAction(title: preference.name, state: music.preferences.quality == preference ? .on : .off) { _ in
                music.preferences.quality = preference
            } as UIMenuElement
        }
        let label = format.map { $0.codec == .unknown ? L10n.text("Quality to be confirmed") : $0.label } ?? L10n.text("Quality to be confirmed")
        return UIMenu(title: L10n.text("Audio Quality"), subtitle: music.changingQuality ? L10n.text("Finding the best channel…") : label,
                      image: UIImage(systemName: "waveform"), children: [
                        UIMenu(title: L10n.text("This Song"), options: .displayInline, children: song),
                        UIMenu(title: L10n.text("Default Audio Quality"), subtitle: music.preferences.quality.name, children: defaults),
                      ])
    }

    static func sound() -> UIMenu {
        let sound = MusicSoundController.shared
        let settings = sound.settings
        let off = UIAction(title: L10n.text("Off"), state: settings.equalizer ? .off : .on) { _ in sound.settings.equalizer = false }
        let presets = (MusicSoundPreset.presets + sound.customPresets).map { preset in
            UIAction(title: MusicSoundController.title(preset), state: settings.equalizer && settings.preset == preset.id ? .on : .off) { _ in
                sound.choose(preset)
            } as UIMenuElement
        }
        let equalizer = UIMenu(title: L10n.text("Equalizer"), subtitle: settings.equalizer ? sound.presetName : L10n.text("Off"),
                               children: [off] + presets)
        let levelling = UIAction(title: L10n.text("Volume Leveling"), state: settings.levelling ? .on : .off) { _ in
            sound.settings.levelling.toggle()
        }
        let crossfade = UIAction(title: L10n.text("Crossfade"), state: settings.crossfade ? .on : .off) { _ in
            sound.settings.crossfade.toggle()
        }
        return UIMenu(title: L10n.text("Sound"), subtitle: sound.summary, image: UIImage(systemName: "slider.vertical.3"),
                      children: [equalizer, levelling, crossfade])
    }
}
#endif
