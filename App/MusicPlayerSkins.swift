import SwiftUI
import TVCore
#if os(macOS)
import AppKit
import AVFoundation
#endif

/// How Now Playing looks when it covers the Mac window (Settings › Music Settings › Player Style, and the song's menu).
enum MusicPlayerSkin: String, CaseIterable, Identifiable, Sendable {
    /// The cover beside the lyrics or Up Next, on a backdrop blurred from the cover.
    case standard
    /// A thick glass slab over the cover: the song and Up Next on clear glass, the time and controls on a dark panel.
    case glass
    /// Light and soft: a large time, a dial around the cover and the song as a waveform, in black, grey and red.
    case studio

    static let key = "music.playerSkin"
    var id: String { rawValue }

    var name: String {
        switch self {
        case .standard: L10n.text("Standard")
        case .glass: L10n.text("Glass")
        case .studio: L10n.text("Studio")
        }
    }
}

#if os(macOS)
/// The skins' shared reading of the session.
@MainActor
enum MusicSkinParts {
    /// The songs after this one, with their places in the queue.
    static func upcoming(_ music: MusicPlaybackSession) -> [(offset: Int, element: MusicTrack)] {
        music.queue.map { queue in Array(queue.tracks.enumerated()).filter { $0.offset > queue.index } } ?? []
    }

    static func fraction(_ music: MusicPlaybackSession) -> Double {
        let total = music.duration ?? 0
        return total > 0 ? min(1, max(0, (music.seekingTo ?? music.position) / total)) : 0
    }

    /// "FLAC · 24-bit · 96 kHz", "AAC · 320 kbps": what is actually read, once the channel is known.
    static func format(_ music: MusicPlaybackSession) -> String? {
        guard let format = music.selection?.probe.format else { return nil }
        var parts = [format.codec.name]
        if format.isLossless, let depth = format.bitDepth { parts.append("\(depth)-bit") }
        if !format.isLossless, let rate = format.bitrate { parts.append("\(rate) kbps") }
        if let sample = format.sampleRate, sample > 0 {
            let khz = Double(sample) / 1000
            parts.append(khz.rounded() == khz ? "\(Int(khz)) kHz" : String(format: "%.1f kHz", khz))
        }
        return parts.joined(separator: " · ")
    }
}

/// Music Settings › Player Style, with the glass's tint for each theme while Glass is picked.
struct MusicPlayerStyleSection: View {
    @StoredSetting(MusicPlayerSkin.key) private var skin = MusicPlayerSkin.standard
    @StoredSetting(LiquidGlass.lightTintKey) private var lightTint = 1.0
    @StoredSetting(LiquidGlass.darkTintKey) private var darkTint = 1.0

    var body: some View {
        Section {
            Picker(L10n.text("Player Style"), selection: $skin.animation(.smooth)) {
                ForEach(MusicPlayerSkin.allCases) { Text($0.name).tag($0) }
            }
            .accessibilityIdentifier("music.playerSkin")
            if skin == .glass {
                tint(L10n.text("Glass Tint in Light Mode"), value: $lightTint)
                tint(L10n.text("Glass Tint in Dark Mode"), value: $darkTint)
            }
        } footer: {
            Text(skin == .glass
                 ? L10n.text("How strongly the glass is tinted. Less shows more of the cover; more keeps the text easier to read.")
                 : L10n.text("How Now Playing looks when it fills the window. It's also in the song's More menu."))
        }
    }

    private func tint(_ title: String, value: Binding<Double>) -> some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(value: value, in: LiquidGlass.tintRange, step: 0.05).frame(maxWidth: 200)
                Text("\(Int((value.wrappedValue * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
            }
        }
    }
}

/// The lyrics as a skin shows them: a few lines around the one being sung, which is lit (with its translation under it
/// when Show Translation is on), the others dimmed; click a line to go to it. Lyrics without times show from the top,
/// unlit. While they load, and when there are none, one quiet line says so.
struct MusicSkinLyrics: View {
    @Environment(Store.self) private var store
    @AppStorage("musicShowsTranslation") private var showsTranslation = true
    /// Lines shown, counting the current one, and how many of them come before it.
    var lines = 4
    var before = 1
    var size: CGFloat = 15
    var currentSize: CGFloat = 19
    var lit: Color
    var dim: Color
    var empty: String? = nil

    var body: some View {
        let music = store.music
        if let lyrics = music.lyrics, !lyrics.lines.isEmpty {
            let all = lyrics.lines
            let current = lyrics.synced ? music.currentLyric : nil
            let start = min(max(0, (current ?? 0) - (current == nil ? 0 : before)), max(0, all.count - lines))
            let shown = Array(start..<min(all.count, start + lines))
            VStack(alignment: .leading, spacing: size * 0.6) {
                ForEach(shown, id: \.self) { index in
                    line(all[index], now: index == current, synced: lyrics.synced, music: music)
                        // The line leaving fades out quickly, so it never shows over the one taking its place.
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 12)),
                                                removal: .opacity.animation(.easeOut(duration: 0.12))))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.smooth(duration: 0.4), value: current)
        } else if let note = music.lyricsLoading || music.busy ? L10n.text("Loading…") : empty {
            Text(note).font(.system(size: size)).foregroundStyle(dim).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func line(_ line: MusicLyricLine, now: Bool, synced: Bool, music: MusicPlaybackSession) -> some View {
        let text = line.text.trimmingCharacters(in: .whitespaces)
        return VStack(alignment: .leading, spacing: 3) {
            Text(text.isEmpty ? "♪" : text)
                .font(.system(size: now ? currentSize : size, weight: now ? .semibold : .regular))
                .foregroundStyle(now ? lit : dim)
                .lineLimit(2)
            if now, showsTranslation, let translation = line.translation, !translation.isEmpty {
                Text(translation).font(.system(size: size * 0.9)).foregroundStyle(dim).lineLimit(1)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect)
        .onTapGesture { if synced { music.seek(toLyric: line) } }
    }
}

/// Play or pause in a filled circle, with a spinner while a channel is found and Retry after a failure.
struct MusicSkinPlayButton: View {
    @Environment(Store.self) private var store
    @Environment(\.self) private var environment
    var diameter: CGFloat = 58
    var fill: Color
    var ink: Color

    var body: some View {
        let music = store.music
        let failed = music.failure != nil
        Button {
            if failed { music.retry() } else { music.toggle() }
        } label: {
            ZStack {
                Circle().fill(fill)
                if music.busy && !music.isPlaying && !failed {
                    // The Mac's spinner ignores a tint and follows light or dark, so on Studio's black button (a light skin)
                    // it was drawn dark and vanished. The app's breathing dots take the ink; Classic keeps a spinner, in the
                    // look that shows on this fill.
                    if LoadingStyle.isClassic {
                        let resolved = ink.resolve(in: environment)
                        ProgressView().appControlSize(.small)
                            .environment(\.colorScheme, resolved.red + resolved.green + resolved.blue > 1.5 ? .dark : .light)
                    } else {
                        BreathingDots(size: diameter * 0.36, color: ink)
                    }
                } else {
                    Image(systemName: failed ? "arrow.clockwise" : music.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: diameter * 0.36, weight: .bold))
                        .foregroundStyle(ink)
                        .offset(x: !failed && !music.isPlaying ? diameter * 0.03 : 0)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L10n.text(failed ? "Retry" : music.isPlaying ? "Pause" : "Play"))
        .accessibilityLabel(L10n.text(failed ? "Retry" : music.isPlaying ? "Pause" : "Play"))
    }
}

/// The Glass skin: the song's cover fills the window and a thick glass slab floats over it. The left of the slab is clear glass
/// with the song, what is read and Up Next; the right is a dark panel with the time in red, the bar, the controls,
/// the volume and the line being sung.
struct MusicGlassNowPlaying<Menu: View>: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    let menu: Menu
    @State private var cover: CGImage?
    @State private var reading: LiquidGlassReading?
    @State private var look = LiquidGlassLook.unread(dark: false, lastInk: nil)
    @State private var hoveredRow: Int?
    /// Where the pointer is over the slab, and the clicks' ripples still spreading (in the slab's coordinates).
    @State private var pointer: CGPoint?
    @State private var ripples: [(point: CGPoint, start: Date)] = []
    @State private var clicks: Any?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StoredSetting(LiquidGlass.lightTintKey) private var lightTint = 1.0
    @StoredSetting(LiquidGlass.darkTintKey) private var darkTint = 1.0
    @AppStorage(LiquidGlass.lastInkKey) private var lastInk = ""

    static var red: Color { Color(red: 0.96, green: 0.26, blue: 0.19) }

    var body: some View {
        let music = store.music
        GeometryReader { proxy in
            let canvas = proxy.size
            let card = Self.card(in: canvas)
            let tint = scheme == .dark ? darkTint : lightTint
            ZStack(alignment: .topLeading) {
                scene.frame(width: canvas.width, height: canvas.height)
                // Paused once the player closes: a clock still running kept the closing slide from ever finishing, and the
                // hidden player drawing (Glass froze the mini player after Close).
                TimelineView(.animation(paused: ripples.isEmpty || !music.presentsPlayer)) { context in
                    let waves = live(at: context.date)
                    HStack(spacing: 0) {
                        songPane(music, height: card.height).frame(width: card.width * 0.53)
                        controlPane(music)
                    }
                    .frame(width: card.width, height: card.height)
                    .liquidGlass(look, scene: scene, canvas: canvas, frame: card, radius: 34, tint: tint,
                                 ripples: waves.flatMap { [Float($0.point.x), Float($0.point.y), Float($0.age)] })
                    .overlay { rings(waves).clipShape(RoundedRectangle(cornerRadius: 34, style: .circular)).allowsHitTesting(false) }
                }
                .frame(width: card.width, height: card.height)
                .onContinuousHover { phase in
                    if case .active(let point) = phase { pointer = point } else { pointer = nil }
                }
                .offset(x: card.minX, y: card.minY)
            }
            .frame(width: canvas.width, height: canvas.height)
            .task(id: ReadKey(cover: cover.map(ObjectIdentifier.init), canvas: canvas, dark: scheme == .dark, tint: tint)) {
                read(canvas: canvas, card: card, tint: tint)
            }
        }
        .ignoresSafeArea()
        // A click on the slab ripples it like water. Read from the window's events, so the buttons keep their clicks.
        .onAppear {
            clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                if let point = pointer, !reduceMotion, store.music.presentsPlayer {
                    let now = Date()
                    ripples = Array(ripples.filter { now.timeIntervalSince($0.start) < LiquidGlass.rippleLife }.suffix(3)) + [(point: point, start: now)]
                }
                return event
            }
        }
        .onDisappear {
            if let clicks { NSEvent.removeMonitor(clicks) }
            clicks = nil
        }
        #if DEBUG
        // `-qaGlassRipples 1` ripples the slab every 0.7 s, low on its left, for screenshots.
        .task {
            guard UserDefaults.standard.bool(forKey: "qaGlassRipples") else { return }
            while !Task.isCancelled, store.music.presentsPlayer {
                try? await Task.sleep(for: .seconds(0.7))
                guard store.music.presentsPlayer else { break }
                ripples = Array(ripples.suffix(2)) + [(point: CGPoint(x: 260, y: 400), start: Date())]
            }
        }
        #endif
        .onChange(of: store.music.presentsPlayer) { _, shown in if !shown { ripples.removeAll() } }
        .task(id: ripples.last?.start) {
            // Stop the clock once the last ripple has faded.
            try? await Task.sleep(for: .seconds(LiquidGlass.rippleLife + 0.1))
            let now = Date()
            ripples.removeAll { now.timeIntervalSince($0.start) >= LiquidGlass.rippleLife }
        }
        .task(id: music.track?.artwork) {
            guard let url = music.track?.artwork else { cover = nil; return }
            let track = music.track
            // The cover fills the window, so as MusicLargeArtwork does: the source's at the largest size its CDN serves
            // (QQ's stop at 800 pixels), then Apple Music's copy of the album, which comes at any size, once loaded.
            if let image = await PosterPalette.image(MusicCovers.upscaled(url, side: 1600) ?? url, pixels: 1600), !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.5)) { cover = image }
            }
            guard let track, let copy = AppleMusicCatalog.artwork(await AppleMusicCatalog.shared.cover(for: track), side: 2400),
                  let sharp = await PosterPalette.image(copy, pixels: 2400), !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.5)) { cover = sharp }
        }
    }

    /// The ripples still spreading, with their age.
    private func live(at date: Date) -> [(point: CGPoint, age: Double)] {
        ripples.map { ($0.point, date.timeIntervalSince($0.start)) }.filter { $0.age >= 0 && $0.age < LiquidGlass.rippleLife }
    }

    /// The ripples' bright edges, drawn over the whole slab, the dark panel too, where the bend itself can't be seen.
    private func rings(_ waves: [(point: CGPoint, age: Double)]) -> some View {
        Canvas { context, _ in
            for wave in waves {
                let fade = pow(1 - wave.age / LiquidGlass.rippleLife, 2)
                let radius = CGFloat(wave.age) * LiquidGlass.rippleSpeed
                let ring = Path(ellipseIn: CGRect(x: wave.point.x - radius, y: wave.point.y - radius, width: radius * 2, height: radius * 2))
                context.stroke(ring, with: .color(.white.opacity(0.05 * fade)), lineWidth: 18)
                context.stroke(ring, with: .color(.white.opacity(0.14 * fade)), lineWidth: 1)
            }
        }
        .blur(radius: 1.5)
    }

    private struct ReadKey: Equatable {
        let cover: ObjectIdentifier?
        let canvas: CGSize
        let dark: Bool
        let tint: Double
    }

    /// The slab, centred a little low (the window's title bar is above it), at most 980 × 540.
    static func card(in canvas: CGSize) -> CGRect {
        let width = min(980, max(620, canvas.width - 140))
        let height = min(540, max(430, canvas.height - 160))
        return CGRect(x: ((canvas.width - width) / 2).rounded(), y: ((canvas.height - height) / 2 + 18).rounded(), width: width, height: height)
    }

    /// The scene, drawn the same way behind the slab and inside it. Without a cover yet, a dark gradient.
    @ViewBuilder private var scene: some View {
        if let cover {
            Image(decorative: cover, scale: 1)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .clipped()
        } else {
            LinearGradient(colors: [Color(white: 0.28), Color(white: 0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    /// Reads the scene under the slab and picks the ink and density; the ink is remembered for the next time.
    private func read(canvas: CGSize, card: CGRect, tint: Double) {
        let dark = scheme == .dark
        let current = LiquidGlassInk(rawValue: lastInk)
        reading = cover.flatMap { LiquidGlassSampler.read($0, canvas: canvas, surface: card) }
        let next = LiquidGlassLook.read(reading, dark: dark, current: dark ? nil : current, tint: tint)
        withAnimation(.smooth(duration: 0.45)) { look = next }
        if !dark { lastInk = next.tokens.ink.rawValue }
    }

    // MARK: The clear glass

    private func songPane(_ music: MusicPlaybackSession, height: CGFloat) -> some View {
        let ink = look.tokens.ink
        let roomy = height > 500
        let upcoming = MusicSkinParts.upcoming(music)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("Now Playing")).textCase(.uppercase)
                    .font(.system(size: 11, weight: .semibold)).tracking(1.6)
                    .glassInk(ink, secondary: true)
                Spacer()
                menu.glassInk(ink).offset(y: -6)
            }
            Text(music.track?.title ?? "")
                .font(.system(size: 34, weight: .bold))
                .lineLimit(roomy ? 2 : 1).minimumScaleFactor(0.7)
                .glassInk(ink)
                .padding(.top, 6)
            Text(music.track?.artistLine ?? "")
                .font(.system(size: 19))
                .lineLimit(1)
                .glassInk(ink, secondary: true)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 10) {
                if let album = music.track?.album, !album.isEmpty, album != music.track?.title { infoRow("opticaldisc", album, ink: ink) }
                if let format = MusicSkinParts.format(music) { infoRow("waveform", format, ink: ink) }
                if let failure = music.failure { infoRow("exclamationmark.triangle", failure, ink: ink) }
                else if music.phase == .resolving { infoRow("antenna.radiowaves.left.and.right", L10n.text("Finding the best channel…"), ink: ink) }
                if let credit = MusicMacNowPlaying.credit(music) { infoRow("info.circle", credit, ink: ink) }
            }
            .padding(.top, 20)
            Text(L10n.text("Up Next"))
                .font(.system(size: 18, weight: .semibold))
                .glassInk(ink)
                .padding(.top, roomy ? 28 : 20)
                .padding(.bottom, 6)
            if upcoming.isEmpty {
                Text(L10n.text("Nothing Up Next")).font(.system(size: 15)).glassInk(ink, secondary: true).padding(.top, 6)
                Spacer(minLength: 0)
            } else {
                // Every song still to come, scrolling in the room left, fading out at the slab's foot.
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(upcoming, id: \.offset) { index, track in upNextRow(index, track, ink: ink, music: music) }
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 20)
                }
                .scrollIndicators(.never)
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
                    }
                }
                // Wider than the column by the hover plate's overhang and a little more (the mask too), so neither the scroll
                // view nor the fade cuts off its rounded ends; the songs' text stays in line with the heading.
                .padding(.horizontal, -14)
                .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 36).padding(.top, 34).padding(.bottom, 24)
    }

    private func infoRow(_ symbol: String, _ text: String, ink: LiquidGlassInk) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 18).glassInk(ink, secondary: true)
            Text(text).font(.system(size: 15)).lineLimit(1).glassInk(ink)
        }
    }

    /// A song after this one; the pointer lights it as a lighter layer of the glass, a click plays it.
    private func upNextRow(_ index: Int, _ track: MusicTrack, ink: LiquidGlassInk, music: MusicPlaybackSession) -> some View {
        var lit = hoveredRow == index
        #if DEBUG
        // `-qaGlassHoverRow <n>`: Up Next's nth song shows the hover plate, for screenshots.
        if hoveredRow == nil, UserDefaults.standard.object(forKey: "qaGlassHoverRow") != nil {
            lit = index == (music.queue?.index ?? 0) + UserDefaults.standard.integer(forKey: "qaGlassHoverRow")
        }
        #endif
        return Button { music.jump(to: index) } label: {
            HStack(spacing: 12) {
                Image(systemName: "music.note").font(.system(size: 13, weight: .medium)).frame(width: 18).glassInk(ink, secondary: true)
                Text(track.title).font(.system(size: 15, weight: .medium)).lineLimit(1).glassInk(ink)
                Spacer(minLength: 8)
                if let duration = track.duration {
                    Text(MusicTime.text(duration)).font(.system(size: 14)).monospacedDigit().glassInk(ink, secondary: true)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background {
                // Inset from the rows above and below, its ends past the text.
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.white.opacity(lit ? (ink == .dark ? 0.42 : 0.12) : 0))
                    .padding(.vertical, 2)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(ink.secondary.color).opacity(lit ? 0 : 0.22).frame(height: 0.5).padding(.horizontal, 10)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hoveredRow = $0 ? index : hoveredRow == index ? nil : hoveredRow }
        .animation(.easeOut(duration: 0.15), value: lit)
        .accessibilityLabel(track.title)
    }

    // MARK: The dark panel

    private func controlPane(_ music: MusicPlaybackSession) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(MusicTime.text(music.seekingTo ?? music.position))
                .font(.system(size: 52, weight: .bold)).monospacedDigit()
                .foregroundStyle(Self.red)
                .contentTransition(.numericText())
            MusicScrubber().padding(.top, 10)
            transport(music).padding(.top, 14)
            Rectangle().fill(.white.opacity(0.14)).frame(height: 0.5).padding(.top, 22)
            volume(music).padding(.top, 20)
            // The rest of the panel: the lyrics, fading out at the foot rather than cut.
            MusicSkinLyrics(lines: 5, before: 1, size: 14, currentSize: 18, lit: .white, dim: .white.opacity(0.42),
                            empty: L10n.text("No Lyrics"))
                .padding(.top, 22)
                .frame(maxHeight: .infinity, alignment: .top)
                .clipped()
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.75), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        }
        .padding(.horizontal, 34).padding(.top, 40).padding(.bottom, 26)
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            // Near-black, easing in from the clear glass over its first 70 points, with the loading animation's dots across
            // it in the cover's colours, easing in a little later.
            let shape = UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: 34, topTrailingRadius: 34,
                                               style: .circular)
            ZStack {
                shape.fill(Color.black.opacity(0.93))
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2)], startPoint: .leading, endPoint: .trailing)
                    }
                GlassDotField(playing: music.isPlaying && music.presentsPlayer, cover: cover)
                    .opacity(0.45)
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0.08), .init(color: .black, location: 0.4)], startPoint: .leading, endPoint: .trailing)
                    }
                    .clipShape(shape)
            }
            .padding(.leading, -40)
        }
    }

    private func transport(_ music: MusicPlaybackSession) -> some View {
        HStack(spacing: 0) {
            MusicMacButton(symbol: "shuffle", label: "Shuffle", size: 13, on: music.shuffled, frame: 32) { music.toggleShuffle() }
            Spacer(minLength: 0)
            MusicMacButton(symbol: "backward.fill", label: "Previous", size: 20, prominent: true, frame: 44) { music.previous() }
            Spacer(minLength: 0)
            MusicSkinPlayButton(diameter: 58, fill: .white, ink: .black)
            Spacer(minLength: 0)
            MusicMacButton(symbol: "forward.fill", label: "Next", size: 20, prominent: true, frame: 44) { music.next() }.disabled(!music.canAdvance)
            Spacer(minLength: 0)
            MusicMacButton(symbol: music.activeRepeat.symbol, label: music.activeRepeat.label, size: 13, on: music.activeRepeat != .off, frame: 32) { music.cycleRepeat() }
                .disabled(!music.offersRepeat)
        }
    }

    private func volume(_ music: MusicPlaybackSession) -> some View {
        @Bindable var music = music
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: MusicMacVolume.symbol(music.volume)).font(.system(size: 15)).foregroundStyle(.secondary)
                .frame(width: 22).padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                Text("\(L10n.text("Volume")) \(Int((music.volume * 100).rounded()))%")
                    .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                Slider(value: $music.volume, in: 0...1).appControlSize(.small)
                    .accessibilityLabel(L10n.text("Volume"))
            }
        }
    }

}
/// The loading animation's dots (HeroDotGrid and its fBm, at the heroes' breathing pace) behind the dark panel: they drift
/// while the song plays and hold still while it's paused. Each dot shows the cover under it, blurred, livelier and lifted
/// so a dark cover still shows; white before a cover arrives.
private struct GlassDotField: View {
    let playing: Bool
    let cover: CGImage?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clock = Date()

    var body: some View {
        GeometryReader { proxy in
            let grid = HeroDotGrid(box: proxy.size, pitch: 11, noiseScale: 110)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !playing || reduceMotion)) { context in
                let time = reduceMotion ? 0 : Float(context.date.timeIntervalSince(clock) * HeroCoverLook.breathing)
                paint(proxy.size).mask {
                    Rectangle()
                        .colorEffect(grid.dots(grid.values(time: time), pixel: Float(1 / max(displayScale, 1)), foot: false, dotSize: 0.3, glow: 0.3))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func paint(_ size: CGSize) -> some View {
        if let cover {
            Image(decorative: cover, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size.width, height: size.height)
                .blur(radius: 18, opaque: true)
                .saturation(1.5)
                .overlay(Color.white.opacity(0.3))
                .clipped()
                .drawingGroup()
                .transition(.opacity)
        } else {
            Color.white
        }
    }
}
#endif
