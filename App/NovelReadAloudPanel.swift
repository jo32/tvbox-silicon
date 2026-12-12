import SwiftUI
import TVCore

/// The reader's Read Aloud panel, above its chapter slider: play and pause, a sentence back or on, the speed, the voice
/// and a sleep timer; and, while Kokoro isn't on the device, what downloading it takes.
struct NovelReadAloudPanel: View {
    let model: NovelReaderModel
    let text: Color
    /// Starts reading from the page on screen.
    let start: () -> Void
    @State private var reading = NovelReadAloud.shared
    @State private var kokoro = KokoroModel.shared
    /// What the downloaded voice takes, for the voice menu's Remove.
    @State private var voiceBytes: Int64 = 0

    /// The card shows while a part of the voice is missing, unless only the background part is and the reader said
    /// Not Now this time (reading works without it).
    private var showsModelCard: Bool {
        reading.voice.isKokoro && !kokoro.isReady && !(kokoro.lacksBackgroundPart && reading.backgroundPartDeferred && kokoro.state == .missing)
    }

    var body: some View {
        VStack(spacing: 14) {
            if showsModelCard {
                modelCard.transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
            HStack(spacing: 10) {
                status
                Spacer(minLength: 8)
                voiceMenu
                sleepMenu
            }
            transport
            rates
            if let failure = reading.failure {
                Text(failure).font(.caption).opacity(0.75).multilineTextAlignment(.center)
            }
            #if !os(tvOS)
            Text(L10n.text("Press and hold a sentence to read from there."))
                .font(.caption2).opacity(0.5).multilineTextAlignment(.center)
            #endif
        }
        .animation(.smooth, value: kokoro.isReady)
        .task { await kokoro.loadSize() }
        .task(id: kokoro.state) { voiceBytes = await Task.detached(priority: .utility) { KokoroModel.size() }.value }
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

    private var statusText: String {
        guard active else { return reading.waitsForModel ? L10n.text("Starts after the download") : L10n.text("Read Aloud") }
        switch reading.phase {
        case .starting, .buffering: return L10n.text("Preparing the voice…")
        case .paused: return L10n.text("Paused")
        default:
            if let deadline = reading.sleepDeadline {
                return L10n.text("Stops at %@", deadline.formatted(date: .omitted, time: .shortened))
            }
            return reading.sleepTimer == .endOfChapter ? L10n.text("Stops at the chapter's end") : L10n.text("Reading")
        }
    }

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
                        Label(L10n.text("Stop Reading Aloud"), systemImage: "stop.fill")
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

    static func rateLabel(_ rate: Double) -> String {
        rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    private var voiceMenu: some View {
        Menu {
            Picker(L10n.text("Voice"), selection: Binding(get: { reading.voice }, set: { reading.voice = $0 })) {
                if Kokoro.isAvailable {
                    Section(L10n.text("Women")) { ForEach(NovelVoice.kokoroWomen) { Text($0.title).tag($0) } }
                    Section(L10n.text("Men")) { ForEach(NovelVoice.kokoroMen) { Text($0.title).tag($0) } }
                    Section(L10n.text("English")) { ForEach(NovelVoice.kokoroEnglish) { Text($0.title).tag($0) } }
                }
                Text(NovelVoice.system.title).tag(NovelVoice.system)
            }
            // Both parts of the voice (iPhone and iPad keep a second one for the background) go together.
            if Kokoro.isAvailable, voiceBytes > 0, !isDownloading {
                Divider()
                Button(role: .destructive) {
                    if reading.isActive, reading.voice.isKokoro { reading.stop() }
                    kokoro.remove()
                    voiceBytes = 0
                } label: {
                    Label(L10n.text("Remove Natural Voice (%@)", Self.bytes(voiceBytes)), systemImage: "trash")
                }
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

    private var sleepMenu: some View {
        Menu {
            Picker(L10n.text("Sleep Timer"), selection: Binding(get: { reading.sleepTimer }, set: { reading.setSleepTimer($0) })) {
                Text(L10n.text("Off")).tag(NovelSleepTimer?.none)
                ForEach([15, 30, 45, 60, 90], id: \.self) { Text(NovelSleepTimer.minutes($0).title).tag(Optional(NovelSleepTimer.minutes($0))) }
                Text(NovelSleepTimer.endOfChapter.title).tag(Optional(NovelSleepTimer.endOfChapter))
            }
        } label: {
            Image(systemName: reading.sleepTimer == nil ? "moon.zzz" : "moon.zzz.fill").font(.footnote)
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
                    Button(L10n.text("Cancel")) {
                        if kokoro.lacksBackgroundPart { reading.backgroundPartDeferred = true }
                        kokoro.cancel(); reading.cancelPending()
                    }.font(.caption.weight(.semibold))
                }
            case .failed(let message):
                Text(message).font(.caption).opacity(0.75).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    capsuleButton(L10n.text("Try Again"), systemImage: "arrow.clockwise") { kokoro.download() }
                    Spacer(minLength: 0)
                    secondaryButton
                }
            default:
                if kokoro.lacksBackgroundPart {
                    Text(L10n.text("Download one more part (%@) so Kokoro keeps reading while the screen is locked.", modelSize))
                        .font(.caption).opacity(0.75).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(L10n.text("Kokoro reads in a natural voice, right on this device. It downloads once (%@).", modelSize))
                        .font(.caption).opacity(0.75).fixedSize(horizontal: false, vertical: true)
                    if KokoroModel.keepsBackgroundModel {
                        Text(L10n.text("Part of it keeps reading while the screen is locked."))
                            .font(.caption).opacity(0.6).fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 12) {
                    capsuleButton(L10n.text("Download Voice"), systemImage: "arrow.down.circle.fill") { kokoro.download() }
                        .accessibilityIdentifier("novel.readAloud.download")
                    Spacer(minLength: 0)
                    secondaryButton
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

    /// Use System Voice; Not Now when only the background part is missing (Kokoro reads without it).
    @ViewBuilder private var secondaryButton: some View {
        if kokoro.lacksBackgroundPart {
            Button(L10n.text("Not Now")) { withAnimation(.smooth) { reading.backgroundPartDeferred = true } }.font(.caption).opacity(0.8)
        } else {
            Button(L10n.text("Use System Voice")) { reading.voice = .system }.font(.caption).opacity(0.8)
        }
    }

    private var isDownloading: Bool { if case .downloading = kokoro.state { true } else { false } }

    /// The missing parts' size: the catalog's, else about what it was when this was written.
    private var modelSize: String {
        if let size = kokoro.downloadSize { return Self.bytes(size) }
        if kokoro.lacksBackgroundPart || !Kokoro.usesGPU { return "388 MB" }
        return KokoroModel.keepsBackgroundModel ? "614 MB" : "226 MB"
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
