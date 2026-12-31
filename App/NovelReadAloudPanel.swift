import SwiftUI
import TVCore

/// The reader's Read Aloud panel, above its chapter slider: play and pause, a sentence back or on, the speed, the voice
/// and a sleep timer; and, while Kokoro isn't on the device, what downloading it takes.
struct NovelReadAloudPanel: View {
    let model: NovelReaderModel
    let text: Color
    /// Starts reading from the page on screen.
    let start: () -> Void
    /// Closes the book and reads on (#10124).
    let keepListening: () -> Void
    @State private var reading = NovelReadAloud.shared
    @State private var kokoro = KokoroModel.shared
    @State private var store = NovelStore.shared
    #if !os(tvOS)
    @State private var picksVoice = false
    #endif

    var body: some View {
        VStack(spacing: 14) {
            if reading.voice.isKokoro, !kokoro.isReady {
                modelCard.transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
            HStack(spacing: 10) {
                status
                Spacer(minLength: 8)
                voiceMenu
                sleepMenu
            }
            transport
            if active {
                capsuleButton(L10n.text("Close Book and Keep Listening"), systemImage: "headphones", action: keepListening)
                    #if !os(tvOS)
                    .buttonStyle(.plain)
                    #endif
                    .accessibilityIdentifier("novel.readAloud.keep")
                    .transition(.opacity)
            }
            rates
            #if !os(tvOS)
            fineRate
            #endif
            if let failure = reading.failure {
                Text(failure).font(.caption).opacity(0.75).multilineTextAlignment(.center)
            } else if active, reading.kokoroFailed {
                Text(L10n.text("The voice model couldn't run, so the system voice is reading. If memory is short, closing other apps and starting again may help."))
                    .font(.caption).opacity(0.75).multilineTextAlignment(.center)
                    .accessibilityIdentifier("novel.readAloud.standIn")
            }
            #if !os(tvOS)
            // #8915: the switch #7426 promised was only the Text panel's Press and Hold picker, deep in its
            // scroll and named for every action, so readers looking for a Press and Hold to Read Aloud switch
            // found none. It sits here, where the hint said the press reads, under that name; off, the press
            // stops and this panel still starts Read Aloud.
            HStack(spacing: 12) {
                Text(L10n.text("Press and Hold to Read Aloud"))
                    .font(.footnote).opacity(0.85).lineLimit(1)
                Spacer(minLength: 0)
                Toggle(L10n.text("Press and Hold to Read Aloud"), isOn: $store.longPressReadsAloud)
                    .labelsHidden().settingsSwitch()
                    .accessibilityIdentifier("novel.readAloud.longPress")
            }
            .padding(.trailing, 4)
            #endif
        }
        .animation(.smooth, value: kokoro.isReady)
        .animation(.smooth, value: active)
        .task { await kokoro.loadSize() }
        // This book's own voice and speed (#6825).
        .onAppear { reading.showSettings(for: model.book.id) }
    }

    private var active: Bool { reading.isReading(model) }

    @ViewBuilder private var status: some View {
        HStack(spacing: 8) {
            if active, reading.phase == .starting || reading.phase == .buffering {
                ProgressView().appControlSize(.small)
            } else {
                Image(systemName: active && reading.phase == .playing ? "waveform" : "headphones")
                    .symbolEffect(.variableColor.iterative, isActive: active && reading.phase == .playing)
            }
            Text(statusText).font(.footnote.weight(.medium)).lineLimit(1)
        }
        .opacity(0.85)
    }

    private var statusText: String { reading.statusText(active: active) }
}

extension NovelReadAloud {
    /// The panel's first line: what reading aloud is doing, or about to do.
    func statusText(active: Bool) -> String {
        let reading = self
        guard active else { return reading.waitsForModel ? L10n.text("Starts after the download") : L10n.text("Read Aloud") }
        switch reading.phase {
        case .starting, .buffering: return L10n.text("Preparing the voice…")
        case .paused: return L10n.text("Paused")
        default:
            if let deadline = reading.sleepDeadline {
                return L10n.text("Stops at %@", deadline.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale)))
            }
            return reading.sleepTimer == .endOfChapter ? L10n.text("Stops at the chapter's end") : L10n.text("Reading")
        }
    }
}

extension NovelReadAloudPanel {

    private var transport: some View {
        HStack(spacing: 22) {
            Button { reading.skip(-1) } label: { Image(systemName: "backward.fill") }
                .buttonStyle(NovelRoundButtonStyle(size: 44))
                .disabled(!active)
                .accessibilityLabel(L10n.text("Previous Sentence"))
            Button {
                if active { reading.togglePause() } else { start() }
            } label: {
                Image(systemName: active && reading.phase != .paused ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(NovelRoundButtonStyle(size: 58))
            .disabled(reading.waitsForModel)
            // One button plays and pauses; holding it stops (as do closing the book and the sleep timer).
            .contextMenu {
                if active {
                    Button(role: .destructive) { reading.stop() } label: {
                        Label(L10n.text("Stop Reading Aloud"), menuIcon: "stop.fill")
                    }
                }
            }
            .accessibilityLabel(active && reading.phase != .paused ? L10n.text("Pause") : L10n.text("Read Aloud"))
            .accessibilityIdentifier("novel.readAloud.play")
            .accessibilityAction(named: L10n.text("Stop Reading Aloud")) { if active { reading.stop() } }
            Button { reading.skip(1) } label: { Image(systemName: "forward.fill") }
                .buttonStyle(NovelRoundButtonStyle(size: 44))
                .disabled(!active)
                .accessibilityLabel(L10n.text("Next Sentence"))
        }
    }

    private var rates: some View {
        HStack(spacing: 6) {
            ForEach(NovelReadAloud.rates, id: \.self) { rate in
                let chosen = abs(reading.rate - rate) < 0.01
                Button { reading.rate = rate } label: {
                    Text(Self.rateLabel(rate))
                        .font(.footnote.monospacedDigit().weight(chosen ? .semibold : .regular))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        #if !os(tvOS)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(text.opacity(chosen ? 0.14 : 0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(text.opacity(chosen ? 0.55 : 0), lineWidth: 1.2)
                        }
                        #else
                        .frame(maxWidth: .infinity)
                        #endif
                }
                #if os(tvOS)
                .glassPill(lift: 1.04, selected: chosen)
                #else
                .buttonStyle(.plain)
                #endif
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("Speed"))
    }

    #if !os(tvOS)
    /// The speed in use, a twentieth slower or faster at a time (#9864): the buttons above go by quarters.
    private var fineRate: some View {
        HStack(spacing: 14) {
            fineStep(-1, symbol: "minus", label: L10n.text("Decrease"))
            Text(Self.rateLabel(reading.rate)).font(.footnote.monospacedDigit().weight(.semibold))
                .frame(minWidth: 52)
                .accessibilityLabel(L10n.text("Speed"))
                .accessibilityValue(Self.rateLabel(reading.rate))
                .accessibilityIdentifier("novel.readAloud.rate")
            fineStep(1, symbol: "plus", label: L10n.text("Increase"))
        }
    }

    private func fineStep(_ steps: Int, symbol: String, label: String) -> some View {
        let next = NovelReadAloudSpeed.stepped(reading.rate, by: steps)
        return Button { reading.rate = next } label: { Image(systemName: symbol) }
            .buttonStyle(NovelRoundButtonStyle(size: 32))
            .buttonRepeatBehavior(.enabled)
            .disabled(abs(next - reading.rate) < 0.001)
            .accessibilityLabel(label)
    }
    #endif

    static func rateLabel(_ rate: Double) -> String {
        rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    #if !os(tvOS)
    /// The voice, chosen from a list where each voice can be heard first (#6424).
    private var voiceMenu: some View {
        Button { picksVoice = true } label: {
            Label(reading.voice.title, systemImage: "person.wave.2").font(.footnote).lineLimit(1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("Voice"))
        .accessibilityValue(reading.voice.title)
        .accessibilityIdentifier("novel.readAloud.voice")
        .sheet(isPresented: $picksVoice) { NovelVoicePicker() }
        #if DEBUG
        // `-qaNovelVoices 1` opens the voice list; `-qaNovelVoiceSample <voice id>` then plays that voice's sample.
        .task { if UserDefaults.standard.bool(forKey: "qaNovelVoices") { picksVoice = true } }
        #endif
    }
    #else
    private var voiceMenu: some View {
        Menu {
            Picker(L10n.text("Voice"), selection: Binding(get: { reading.voice }, set: { reading.voice = $0 })) {
                if Kokoro.isAvailable {
                    Section(L10n.text("Women")) { ForEach(NovelVoice.kokoroWomen) { Text($0.title).tag($0) } }
                    Section(L10n.text("Men")) { ForEach(NovelVoice.kokoroMen) { Text($0.title).tag($0) } }
                    Section(L10n.text("English")) { ForEach(NovelVoice.kokoroEnglish) { Text($0.title).tag($0) } }
                }
                Text(NovelVoice.system.title).tag(NovelVoice.system)
                Section(L10n.text("System Voices")) { ForEach(NovelVoice.systemVoices) { Text($0.title).tag($0) } }
                // Configured on iPhone/Mac (Settings isn't available on Apple TV); the choice still works if set there.
                if NovelAISpeechSettings.stored != nil { Text(NovelVoice.ai.title).tag(NovelVoice.ai) }
            }
        } label: {
            Label(reading.voice.title, systemImage: "person.wave.2").font(.footnote).lineLimit(1)
        }
        .menuStyle(.button)
        #if !os(tvOS)
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(L10n.text("Voice"))
    }
    #endif

    private var sleepMenu: some View {
        Menu {
            Picker(L10n.text("Sleep Timer"), selection: Binding(get: { reading.sleepTimer == .afterChapters(1) ? .endOfChapter : reading.sleepTimer }, set: { reading.setSleepTimer($0) })) {
                Text(L10n.text("Off")).tag(NovelSleepTimer?.none)
                ForEach(SleepTimer.durations, id: \.self) { Text(NovelSleepTimer.minutes($0).title).tag(Optional(NovelSleepTimer.minutes($0))) }
                Text(NovelSleepTimer.endOfChapter.title).tag(Optional(NovelSleepTimer.endOfChapter))
                ForEach(SleepTimer.itemCounts, id: \.self) { Text(NovelSleepTimer.afterChapters($0).title).tag(Optional(NovelSleepTimer.afterChapters($0))) }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: reading.sleepTimer == nil ? "moon.zzz" : "moon.zzz.fill")
                if let timer = reading.sleepTimer {
                    Text(timer.title).lineLimit(1)
                }
            }
            .font(.footnote)
        }
        .menuStyle(.button)
        #if !os(tvOS)
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(L10n.text("Sleep Timer"))
    }

    /// What Kokoro is and what it takes, with its download: a ring round the voice's icon fills as it comes in, with a
    /// bar, the bytes, the speed and the time left below it.
    private var modelCard: some View {
        let progress: Double? = if case .downloading(let done) = kokoro.state { done } else { nil }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(text.opacity(0.08))
                    Circle().stroke(text.opacity(0.12), lineWidth: 3).opacity(progress == nil ? 0 : 1)
                    Circle().trim(from: 0, to: progress ?? 0)
                        .stroke(text.opacity(0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: progress == nil ? "waveform" : "arrow.down")
                        .font(.system(size: 17, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.pulse, isActive: progress != nil)
                }
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text("Natural Voice")).font(.subheadline.weight(.semibold))
                    Text(modelSubtitle).font(.caption).opacity(0.65).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let progress {
                    Text(progress.formatted(.percent.precision(.fractionLength(0))))
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .transaction { $0.animation = nil }
                }
            }
            switch kokoro.state {
            case .downloading(let done):
                progressBar(done)
                HStack(spacing: 12) {
                    Text(downloadDetail).font(.caption.monospacedDigit()).opacity(0.65).lineLimit(1).minimumScaleFactor(0.8)
                        .transaction { $0.animation = nil }
                    Spacer(minLength: 0)
                    Button(L10n.text("Cancel")) { kokoro.cancel(); reading.cancelPending() }.font(.caption.weight(.semibold))
                }
            case .failed(let message):
                Text(message).font(.caption).opacity(0.75).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    capsuleButton(L10n.text("Try Again"), systemImage: "arrow.clockwise") { kokoro.download() }
                    Spacer(minLength: 0)
                    Button(L10n.text("Use System Voice")) { reading.voice = .system }.font(.caption).opacity(0.8)
                }
            default:
                Text(L10n.text("Kokoro reads in a natural voice, right on this device. It downloads once (%@).", modelSize))
                    .font(.caption).opacity(0.75).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    capsuleButton(L10n.text("Download Voice"), systemImage: "arrow.down.circle.fill") { kokoro.download() }
                        .accessibilityIdentifier("novel.readAloud.download")
                    Spacer(minLength: 0)
                    Button(L10n.text("Use System Voice")) { reading.voice = .system }.font(.caption).opacity(0.8)
                }
            }
        }
        #if !os(tvOS)
        .buttonStyle(.plain)
        #endif
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(text.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .animation(.smooth(duration: 0.35), value: progress)
        .animation(.smooth, value: kokoro.state)
    }

    private var modelSize: String {
        kokoro.downloadSize.map(Self.bytes) ?? (Kokoro.usesGPU ? "226 MB" : "388 MB")
    }

    /// "0 KB", not "Zero KB".
    private static func bytes(_ count: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: count)
    }

    /// "Kokoro v1.1"; while downloading, the time left ("Downloading…" until the speed is known).
    private var modelSubtitle: String {
        guard case .downloading = kokoro.state else { return "Kokoro v1.1" }
        guard let total = kokoro.downloadSize, let speed = kokoro.bytesPerSecond, speed > 1 else { return L10n.text("Downloading…") }
        let left = Double(max(0, total - kokoro.downloadedBytes)) / speed
        return left < 60 ? L10n.text("Less than a minute left") : L10n.text("About %lld min left", Int64((left / 60).rounded(.up)))
    }

    /// "82 MB of 226 MB · 12 MB/s".
    private var downloadDetail: String {
        let bytes = Self.bytes
        guard let total = kokoro.downloadSize, total > 0 else { return "" }
        var parts = [L10n.text("%@ of %@", bytes(kokoro.downloadedBytes), bytes(total))]
        if let speed = kokoro.bytesPerSecond, speed > 1 { parts.append(L10n.text("%@/s", bytes(Int64(speed)))) }
        return parts.joined(separator: " · ")
    }

    private func progressBar(_ value: Double) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(text.opacity(0.1))
                Capsule().fill(text.opacity(0.8)).frame(width: max(6, proxy.size.width * value))
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel(L10n.text("Downloading…"))
        .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
    }

    private func capsuleButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(minHeight: 34)
                .background(text.opacity(0.12), in: Capsule())
                .contentShape(Capsule())
        }
    }
}

#if !os(tvOS)
/// Every voice, each with a sample to hear before picking it (#6424): the play button reads a sentence in that voice at
/// the chosen speed; picking one reads on in it. Kokoro's voices play their sample once the voice is downloaded.
struct NovelVoicePicker: View {
    @State private var reading = NovelReadAloud.shared
    @State private var kokoro = KokoroModel.shared
    @State private var showsAISettings = false
    @State private var confirmsDelete = false
    @State private var voiceBytes: Int64 = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroller in
                List {
                    if Kokoro.isAvailable {
                        section(L10n.text("Women"), NovelVoice.kokoroWomen)
                        section(L10n.text("Men"), NovelVoice.kokoroMen)
                        section(L10n.text("English"), NovelVoice.kokoroEnglish)
                    }
                    Section {
                        row(.system)
                    } footer: {
                        Text(L10n.text("Play a voice's sample to hear it before you choose it."))
                    }
                    section(L10n.text("System Voices"), NovelVoice.systemVoices)
                    Section {
                        HStack(spacing: 12) {
                            Button { reading.voice = .ai } label: {
                                HStack {
                                    Text(NovelVoice.ai.title).foregroundStyle(Color.primary)
                                    Spacer(minLength: 8)
                                    if reading.voice == .ai {
                                        Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Brand.accent)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(reading.voice == .ai ? .isSelected : [])
                            .accessibilityIdentifier("novel.voice.ai")
                            Button { showsAISettings = true } label: {
                                Image(systemName: "gearshape").font(.body)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(Brand.accent)
                            .accessibilityLabel(L10n.text("AI Voice Settings"))
                            .accessibilityIdentifier("novel.aiSpeech.settings")
                        }
                    } footer: {
                        Text(L10n.text("Read with your own API key through MiMo, Doubao, OpenAI or a compatible service."))
                    }
                    // About 200 to 400 MB that nothing could free (#10143).
                    if kokoro.isReady {
                        Section {
                            Button(role: .destructive) { confirmsDelete = true } label: {
                                HStack {
                                    Label(L10n.text("Delete Downloaded Voices"), menuIcon: "trash")
                                    Spacer(minLength: 8)
                                    if voiceBytes > 0 {
                                        Text(ByteCountFormatter.string(fromByteCount: voiceBytes, countStyle: .file)).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                }
                            }
                            .accessibilityIdentifier("novel.voices.delete")
                            .confirmationDialog(L10n.text("Delete Downloaded Voices?"), isPresented: $confirmsDelete, titleVisibility: .visible) {
                                Button(L10n.text("Delete"), role: .destructive) { withAnimation(ContinuousMotion.rows) { reading.deleteVoices() } }
                                Button(L10n.text("Cancel"), role: .cancel) {}
                            } message: {
                                Text(L10n.text("Reading in one of them stops. You can download them again at any time."))
                            }
                        }
                        .task { voiceBytes = await Task.detached(priority: .utility) { KokoroModel.size() + NovelSpeechCache.size() }.value }
                    }
                }
                .onAppear { scroller.scrollTo(reading.voice.id, anchor: .center) }
            }
            .sheet(isPresented: $showsAISettings) { NovelAISpeechSettingsView() }
            .navigationTitle(L10n.text("Voice"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 360, idealWidth: 400, minHeight: 460, idealHeight: 560)
        #endif
        .onDisappear { reading.stopPreview() }
        #if DEBUG
        .task {
            guard let id = UserDefaults.standard.string(forKey: "qaNovelVoiceSample"), let voice = NovelVoice(id: id) else { return }
            try? await Task.sleep(for: .seconds(1))
            reading.preview(voice)
        }
        #endif
    }

    private func section(_ title: String, _ voices: [NovelVoice]) -> some View {
        Section(title) { ForEach(voices) { row($0) } }
    }

    private func row(_ voice: NovelVoice) -> some View {
        let chosen = reading.voice == voice
        return HStack(spacing: 12) {
            Button { reading.voice = voice } label: {
                HStack {
                    Text(voice.title).foregroundStyle(Color.primary)
                    Spacer(minLength: 8)
                    if chosen { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Brand.accent) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tint(.primary)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            sampleButton(voice)
        }
        .id(voice.id)
    }

    private func sampleButton(_ voice: NovelVoice) -> some View {
        let playing = reading.previewing == voice
        return Button { reading.preview(voice) } label: {
            ZStack {
                if playing, reading.previewLoading {
                    ProgressView().appControlSize(.small)
                } else {
                    MenuIcon.image(playing ? "stop.fill" : "play.fill").font(.body)
                }
            }
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Brand.accent)
        // Not while the system voice stands in because the model couldn't run (#7007): loading it again for a sample
        // would ask for the memory it ran out of.
        .disabled(voice.isKokoro && (!kokoro.isReady || reading.kokoroFailed))
        .accessibilityLabel(L10n.text(playing ? "Stop Sample" : "Play Sample"))
        .accessibilityIdentifier("novel.voiceSample." + voice.id)
    }
}
#endif
