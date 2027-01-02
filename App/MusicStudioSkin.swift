#if os(macOS) || os(iOS) || os(tvOS)
import SwiftUI
import TVCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif
#if os(iOS)
import AVFoundation
import AVKit
#endif

#if os(macOS)
/// The Studio skin: soft, in black, greys and one red, following the appearance. A dial around the cover (drag it to move through the song) over
/// round Previous, Play and Next; beside it the time, large, the song as a waveform with a red NOW line, Shuffle and Repeat as two
/// cards with red switches, and the volume on a ruler. Laid out at one size and scaled to the window.
struct MusicStudioNowPlaying<Menu: View>: View {
    @Environment(Store.self) private var store
    let menu: Menu
    @State private var showsQueue = false

    private static var design: CGSize { CGSize(width: 1020, height: deck + gap + lower) }
    /// The turntable's side, and the left column's width.
    private static var deck: CGFloat { 440 }
    private static var right: CGFloat { design.width - deck - 64 }
    /// The bottom row's height: the transport over the volume.
    private static var lower: CGFloat { 150 }
    private static var gap: CGFloat { 18 }

    var body: some View {
        let music = store.music
        GeometryReader { proxy in
            let scale = min(1.25, (proxy.size.width - 80) / Self.design.width, (proxy.size.height - 120) / Self.design.height)
            // Two rows, each level across: the turntable beside the song, its time and waveform (as tall as the turntable); the
            // transport and the volume beside Shuffle and Repeat (as tall as those two).
            VStack(spacing: Self.gap) {
                HStack(alignment: .top, spacing: 64) {
                    StudioTurntable(side: Self.deck, volume: Self.volume(music))
                    info(music).frame(width: Self.right, height: Self.deck)
                }
                HStack(alignment: .top, spacing: 64) {
                    VStack(spacing: 14) {
                        transport(music)
                        StudioVolume(level: Self.volume(music))
                    }
                    .frame(width: Self.deck, height: Self.lower)
                    modes(music).frame(width: Self.right, height: Self.lower)
                }
            }
            .frame(width: Self.design.width, height: Self.design.height)
            .scaleEffect(max(0.6, scale))
            .frame(width: proxy.size.width, height: proxy.size.height)
            .offset(y: 12)
        }
        .foregroundStyle(Studio.ink)
        .tint(Studio.red)
        .background { backdrop }
    }

    private var backdrop: some View { StudioBackdrop() }

    /// The Mac's volume is the player's own, under the system's.
    private static func volume(_ music: MusicPlaybackSession) -> Binding<Double> {
        Binding(get: { music.volume }, set: { music.volume = $0 })
    }

    // MARK: The right column

    private func info(_ music: MusicPlaybackSession) -> some View {
        let upcoming = MusicSkinParts.upcoming(music)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    MusicTrackLink(.album, track: music.track) {
                        Text(music.track?.title ?? "").font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    }
                    MusicBylineLinks(track: music.track)
                        .font(.system(size: 13)).foregroundStyle(Studio.grey)
                }
                Spacer(minLength: 16)
                MusicLikeCurrentButton(size: 14, frame: 36, on: Studio.red, off: Studio.ink) { StudioKnob(diameter: 36) }
                Button { showsQueue.toggle() } label: {
                    Image(systemName: "list.bullet").font(.system(size: 14, weight: .semibold))
                        .frame(width: 36, height: 36).background { StudioKnob(diameter: 36) }.contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("Up Next"))
                .accessibilityLabel(L10n.text("Up Next"))
                .popover(isPresented: $showsQueue, arrowEdge: .bottom) { StudioQueue().environment(store) }
                menu.frame(width: 36, height: 36).background { StudioKnob(diameter: 36) }
            }
            // Over the status line's end, so a timer starting or ending never moves the page.
            StudioInfoTime(size: 100).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottomTrailing) { StudioSleepBadge(item: music.sleepItem) }
            // The waveform takes what height the row has left, so its foot is level with the turntable's.
            StudioWaveform().frame(maxHeight: .infinity).padding(.top, 14)
        }
    }

    /// Shuffle, with the next song, and Repeat: the bottom row, beside the transport.
    private func modes(_ music: MusicPlaybackSession) -> some View {
        let upcoming = MusicSkinParts.upcoming(music)
        return HStack(spacing: 12) {
                modeCard(symbol: music.playOrder.symbol, title: music.playOrder.label, on: music.playOrder != .inOrder,
                         big: upcoming.first?.element.title ?? L10n.text("Nothing Up Next"),
                         foot: upcoming.first.map { [$0.element.artistLine, $0.element.duration.map(MusicTime.text)].compactMap { $0 }.joined(separator: " · ") } ?? "",
                         enabled: music.changesPlayOrder, open: { showsQueue = true }) { music.cyclePlayOrder() }
                modeCard(symbol: "repeat", title: L10n.text("Repeat"), on: music.activeListRepeat,
                         big: L10n.text(music.activeListRepeat ? "Repeat All" : "Repeat Off"), foot: MusicCount.songs(music.queue?.tracks.count ?? 0),
                         enabled: music.offersRepeat) { music.toggleListRepeat() }
        }
    }

    /// A card like an alarm's: a pill naming the mode and its red switch, then what it means now.
    private func modeCard(symbol: String, title: String, on: Bool, big: String, foot: String, enabled: Bool,
                          open: (() -> Void)? = nil, toggle: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(title, systemImage: symbol)
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Studio.pillLabel)
                    .padding(.horizontal, 9).frame(height: 24)
                    .background { Capsule().fill(Studio.pill).overlay { Capsule().strokeBorder(Studio.pillStroke, lineWidth: 0.5) } }
                Spacer()
                StudioSwitch(on: on, action: toggle).disabled(!enabled).accessibilityLabel(title)
            }
            Spacer(minLength: 0)
            let words = VStack(alignment: .leading, spacing: 0) {
                Text(big).font(.system(size: 24, weight: .semibold)).tracking(-0.6).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.top, 14)
                Label(foot, systemImage: "music.note").font(.system(size: 12)).foregroundStyle(Studio.grey).lineLimit(1)
                    .padding(.top, 4)
            }
            // The next song's card opens Up Next.
            if let open {
                Button(action: open) { words.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .help(L10n.text("Up Next"))
            } else {
                words
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { StudioCard(radius: 22) }
    }

    // MARK: Under the dial

    private func transport(_ music: MusicPlaybackSession) -> some View {
        HStack(spacing: 10) {
            StudioRoundButton(symbol: "backward.fill", label: "Previous") { music.previous() }
            MusicSkinPlayButton(diameter: 64, fill: Studio.ink, ink: Studio.playGlyph)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 5)
            StudioRoundButton(symbol: "forward.fill", label: "Next") { music.next() }.disabled(!music.canAdvance)
        }
        .padding(8)
        .background { Capsule().fill(Studio.surface).shadow(color: .black.opacity(0.08), radius: 14, y: 8).shadow(color: Studio.highlight, radius: 6, x: -3, y: -3) }
    }
}

#endif

/// The Studio skin's colours.
/// Studio's ground, for Now Playing's wait while it opens (`MusicNowPlayingWait`).
enum MusicStudioLook {
    static let ground: Color = Studio.ground
}

private enum Studio {
    static var red: Color { Color(red: 0.93, green: 0.2, blue: 0.2) }
    /// Studio follows the appearance (#6331): the same soft greys, inverted in the dark.
    static let ink: Color = adaptive(light: 0.07, dark: 0.93)
    static let grey: Color = adaptive(light: 0.55, dark: 0.62)
    static let ground: Color = adaptive(light: (0.925, 0.925, 0.94), dark: (0.09, 0.09, 0.10))
    static let cardTop: Color = adaptive(light: 0.995, dark: 0.17)
    static let cardBottom: Color = adaptive(light: 0.965, dark: 0.13)
    static let knobTop: Color = adaptive(light: 1, dark: 0.34)
    static let knobBottom: Color = adaptive(light: 0.93, dark: 0.24)
    static let surface: Color = adaptive(light: 0.975, dark: 0.18)
    static let pill: Color = adaptive(light: 0.95, dark: 0.22)
    static let pillStroke: Color = adaptive(light: 0.82, dark: 0.32)
    static let pillLabel: Color = adaptive(light: 0.4, dark: 0.68)
    static let track: Color = adaptive(light: 0.84, dark: 0.30)
    static let dots: Color = adaptive(light: 0.8, dark: 0.32)
    static let faint: Color = adaptive(light: 0.5, dark: 0.62)
    static let highlight: Color = adaptive(light: 1, dark: 0.28)
    static let volumeInner: Color = adaptive(light: 0.9, dark: 0.24)
    static let volumeIcon: Color = adaptive(light: 0.3, dark: 0.75)
    static let tick: Color = adaptive(light: 0.55, dark: 0.55)
    static let tickShort: Color = adaptive(light: 0.72, dark: 0.44)
    static let playGlyph: Color = adaptive(light: 1, dark: 0.09)
    static let glow: Color = adaptive(light: (1, 1, 1), dark: (0.22, 0.22, 0.26))
    static let tint: Color = adaptive(light: (0.86, 0.86, 0.92), dark: (0.10, 0.10, 0.14))

    private static func adaptive(light: Double, dark: Double) -> Color {
        adaptive(light: (light, light, light), dark: (dark, dark, dark))
    }

    private static func adaptive(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
#if os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(red: CGFloat(rgb.0), green: CGFloat(rgb.1), blue: CGFloat(rgb.2), alpha: 1)
        })
#else
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(rgb.0), green: CGFloat(rgb.1), blue: CGFloat(rgb.2), alpha: 1)
        })
#endif
    }

    static func speaker(_ level: Double) -> String {
        level <= 0 ? "speaker.slash.fill" : level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

/// The ground, lit from the top left.
private struct StudioBackdrop: View {
    var body: some View {
        ZStack {
            Studio.ground
            RadialGradient(colors: [Studio.glow.opacity(0.85), Studio.glow.opacity(0)], center: .init(x: 0.3, y: 0.15), startRadius: 0, endRadius: 900)
            RadialGradient(colors: [Studio.tint.opacity(0.7), .clear], center: .init(x: 0.85, y: 0.95), startRadius: 0, endRadius: 700)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// The time large, minutes in black and the seconds in grey, as a clock face shows the hour and minutes.
private struct StudioTime: View {
    let seconds: Double
    var size: CGFloat = 100
    var body: some View {
        let total = Int(max(0, seconds.isFinite ? seconds : 0).rounded(.down))
        (Text("\(total / 60)").foregroundStyle(Studio.ink)
            + Text(String(format: ":%02d", total % 60)).foregroundStyle(Studio.grey))
            .font(.system(size: size, weight: .semibold)).monospacedDigit().tracking(-size * 0.045)
            .lineLimit(1)
            .contentTransition(.numericText())
            .accessibilityLabel(MusicTime.text(seconds))
    }
}

/// A raised white card.
private struct StudioCard: View {
    let radius: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(LinearGradient(colors: [Studio.cardTop, Studio.cardBottom], startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(0.07), radius: 16, y: 8)
            .shadow(color: Studio.highlight.opacity(0.9), radius: 4, x: -2, y: -2)
    }
}

/// A raised round knob.
private struct StudioKnob: View {
    let diameter: CGFloat
    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Studio.knobTop, Studio.knobBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: diameter, height: diameter)
            .shadow(color: .black.opacity(0.12), radius: 6, x: 2, y: 4)
            .shadow(color: Studio.highlight, radius: 4, x: -2, y: -2)
    }
}

private struct StudioRoundButton: View {
    let symbol: String
    let label: String
    var diameter: CGFloat = 54
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: diameter / 3, weight: .semibold))
                .foregroundStyle(Studio.ink)
                .opacity(enabled ? (hovering ? 1 : 0.8) : 0.3)
                .frame(width: diameter, height: diameter)
                .background { StudioKnob(diameter: diameter) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        #if !os(tvOS)
        .onHover { hovering = $0 }
        #endif
        .help(L10n.text(label))
        .accessibilityLabel(L10n.text(label))
    }
}

/// A red switch, as on an alarm.
private struct StudioSwitch: View {
    let on: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Capsule()
                .fill(on ? Studio.red : Studio.track)
                .frame(width: 44, height: 26)
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle().fill(.white).padding(3).shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                }
                .opacity(enabled ? 1 : 0.4)
                .animation(.spring(response: 0.3, dampingFraction: 0.75), value: on)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The song as a wave of dots, in the dot look of the app's loading and heroes (HeroDotGrid): a band through the middle as
/// tall as the song is loud now (read from the player's audio, MusicAudioLevels), rippling along while it plays and a flat
/// line of dots while paused. The dots left of where the song is are dark and the rest light, so the wave is the song's
/// progress too. Click or drag across it to move through the song.
/// The Studio clock and its status line on their own, so the quarter-second position ticks redraw
/// only them, not the whole skin with its top buttons and song menu (#6000).
private struct StudioInfoTime: View {
    @Environment(Store.self) private var store
    var size: CGFloat
    var topPadding: CGFloat = 4
    var body: some View {
        let music = store.music
        let elapsed = music.seekingTo ?? music.position
        let upcoming = MusicSkinParts.upcoming(music)
        VStack(alignment: .leading, spacing: 0) {
            StudioTime(seconds: elapsed, size: size).padding(.top, topPadding)
            Group {
                if let failure = music.failure {
                    Text(failure).foregroundStyle(Studio.red)
                } else if music.phase == .resolving {
                    Text(L10n.text("Finding the best channel…"))
                } else if let total = music.duration, total > 0 {
                    Text(L10n.text(upcoming.isEmpty ? "Ends in %@" : "Next song in %@", MusicTime.text(max(0, total - elapsed))))
                } else {
                    Text(" ")
                }
            }
            .font(.system(size: 14, weight: .medium)).monospacedDigit().foregroundStyle(Studio.grey).lineLimit(1)
        }
    }
}
/// The Sleep Timer's time left, ticking, as the standard player's `SleepTimerBadge` in Studio's own greys (#9523); nothing
/// while no timer runs. A tap opens the same choices, but on Apple TV it only shows: the timer is set in the transport bar.
private struct StudioSleepBadge: View {
    var item: SleepTimerItem
    private var timer: SleepTimer { .shared }

    var body: some View {
        if timer.isOn {
            #if os(tvOS)
            label.accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.text("Sleep Timer"))
                .accessibilityValue(timer.status(item: item))
            #else
            Menu {
                SleepTimerMenu(item: item)
                Button(L10n.text("Turn Off Sleep Timer"), menuIcon: "xmark") { timer.cancel() }
            } label: {
                label
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Sleep Timer"))
            .accessibilityValue(timer.status(item: item))
            .accessibilityIdentifier("sleepTimer.studioBadge")
            #endif
        }
    }

    private var label: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Label(timer.countdown(item: item, at: context.date), systemImage: "moon.zzz.fill")
                .font(.system(size: 11, weight: .semibold)).monospacedDigit().lineLimit(1)
        }
        .foregroundStyle(Studio.ink)
        .padding(.horizontal, 9).frame(height: 24)
        .background { Capsule().fill(Studio.pill).overlay { Capsule().strokeBorder(Studio.pillStroke, lineWidth: 0.5) } }
        .contentShape(Capsule())
    }
}

#if os(iOS)
private struct StudioPhoneTime: View {
    @Environment(Store.self) private var store
    var body: some View {
        let music = store.music
        let elapsed = music.seekingTo ?? music.position
        let upcoming = MusicSkinParts.upcoming(music)
        HStack(alignment: .lastTextBaseline, spacing: 12) {
            StudioTime(seconds: elapsed, size: 58)
            Spacer(minLength: 0)
            Group {
                if let failure = music.failure {
                    Text(failure).foregroundStyle(Studio.red)
                } else if music.phase == .resolving {
                    Text(L10n.text("Finding the best channel…"))
                } else if let total = music.duration, total > 0 {
                    Text(L10n.text(upcoming.isEmpty ? "Ends in %@" : "Next song in %@", MusicTime.text(max(0, total - elapsed))))
                }
            }
            .font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(Studio.grey)
            .multilineTextAlignment(.trailing).lineLimit(2)
        }
    }
}
#endif

private struct StudioWaveform: View {
    /// The timeline stops while the app is off screen (`ScenePhase.hidesApp`).
    @Environment(\.scenePhase) private var scenePhase
    @Environment(Store.self) private var store
    @Environment(\.displayScale) private var displayScale
    /// The lyrics' lines over the wave, the room they take, and the line being sung's size.
    var lyricLines = 3
    var lyricsHeight: CGFloat = 92
    var currentSize: CGFloat = 19
    var minWave: CGFloat = 76
    var inset: CGFloat = 18
    /// The time and what's left under the wave; left out where the layout shows them large already.
    var showsTimes = true
    /// While dragging: the time in the song under the pointer.
    @State private var dragging: Double?
    private static let pitch: Float = 7

    var body: some View {
        let music = store.music
        let total = music.duration ?? 0
        let shown = dragging ?? (music.seekingTo ?? music.position)
        VStack(alignment: .leading, spacing: 0) {
            // The lyrics over the wave: the line being sung large, the ones before and after in grey.
            // Apple TV can turn off lyrics entirely. Don't mount a word clock under a zero-height window.
            if lyricLines > 0, lyricsHeight > 0 {
                MusicSkinLyrics(lines: lyricLines, before: 1, size: 13, currentSize: currentSize, lit: Studio.ink, dim: Studio.grey,
                                empty: music.track?.displayAlbum ?? L10n.text("No Lyrics"), timedSkin: .studio)
                    .frame(height: lyricsHeight, alignment: .top)
                    .clipped()
            }
            GeometryReader { proxy in
                let size = proxy.size
                let grid = HeroDotGrid(box: size, pitch: Self.pitch, noiseScale: 70)
                let pixel = Float(1 / max(displayScale, 1))
                // Every clock in the player stops once it closes, or the closing slide never finishes (see MusicGlassNowPlaying).
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !music.isPlaying || !music.presentsPlayer || scenePhase.hidesApp)) { context in
                    let now = Self.time(music)
                    let heard = music.isPlaying ? MusicAudioLevels.shared.recent(endingAt: now, count: 3, span: 0.06)?.max() : nil
                    // A stream the player's audio can't be read from still moves, at a middling height.
                    let loud = music.isPlaying ? Float(heard ?? 0.55) : 0
                    let time = Float(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600))
                    let progress = total > 0 ? CGFloat(min(1, max(0, (dragging ?? now) / total))) : 0
                    let dots = Group {
                        if DotShaders.supported {
                            Rectangle()
                                .colorEffect(grid.dots(Self.wave(grid, time: time, loud: loud), pixel: pixel, foot: false, dotSize: 0.4, glow: 0.4))
                        } else {
                            // A plain bar where the shaders cannot run (#5551); the played part still fills in ink.
                            Rectangle()
                        }
                    }
                    ZStack(alignment: .leading) {
                        dots.colorMultiply(Studio.dots)
                        dots.colorMultiply(Studio.ink)
                            .mask(alignment: .leading) { Rectangle().frame(width: size.width * progress) }
                    }
                    .frame(width: size.width, height: size.height)
                }
                .contentShape(.rect)
                #if !os(tvOS)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard total > 0 else { return }
                        dragging = total * Double(min(1, max(0, value.location.x / max(1, size.width))))
                    }
                    .onEnded { _ in
                        if let dragging { music.seek(to: dragging) }
                        dragging = nil
                    })
                #endif
            }
            .frame(minHeight: minWave, maxHeight: .infinity)
            .padding(.top, 2)
            if showsTimes {
                HStack {
                    Text(MusicTime.text(shown))
                    Spacer()
                    Text("-" + MusicTime.text(max(0, total - shown)) + " / " + (total > 0 ? MusicTime.text(total) : "--:--"))
                }
                .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Studio.faint)
                .padding(.top, 6)
            }
        }
        .padding(inset)
        .background { StudioCard(radius: 26) }
        .onAppear { MusicAudioLevels.shared.begin(music.player) }
        .onDisappear { MusicAudioLevels.shared.end() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.text("Now Playing"))
    }

    /// The player's own clock, smoother than `position`.
    private static func time(_ music: MusicPlaybackSession) -> Double {
        let seconds = music.player.currentTime().seconds
        return seconds.isFinite ? seconds : music.position
    }

    /// Each dot's level: lit within a band about the middle row whose half-height, column by column, is the loudness shaped
    /// by a travelling ripple and the heroes' fBm, tapering toward the ends, brightest in the middle; the middle row always,
    /// so a paused song is a line of dots.
    private static func wave(_ grid: HeroDotGrid, time t: Float, loud: Float) -> [Float] {
        var levels = [Float](repeating: 0, count: grid.cols * grid.rows)
        let middle = Float(grid.rows - 1) / 2
        for col in 0..<grid.cols {
            let x = grid.cols > 1 ? Float(col) / Float(grid.cols - 1) : 0.5
            let taper = powf(sinf(.pi * x), 0.6)
            let noise = HeroNoise.fbm(x * 4, t * 0.6, 0.5)
            let ripple = 0.5 + 0.5 * sinf(x * 18 - t * 4)
            let reach = max(0.5, loud * taper * (0.2 + 0.6 * noise + 0.5 * ripple) * (middle + 0.5) * 1.45)
            for row in 0..<grid.rows {
                let off = abs(Float(row) - middle)
                // A soft edge one dot wide.
                let inside = min(1, max(0, reach - off + 0.5))
                levels[row * grid.cols + col] = inside * (0.6 + 0.4 * (1 - off / max(middle, 1)))
            }
        }
        return levels
    }
}

/// Up Next in the Studio player's light look: the whole queue, the song playing in red and the ones played greyed,
/// scrolled to the song playing. Click a song to play it.
private struct StudioQueue: View {
    @Environment(Store.self) private var store
    @State private var hovered: Int?

    var body: some View {
        let music = store.music
        let tracks = music.queue?.tracks ?? []
        let current = music.queue?.index ?? 0
        let left = max(0, tracks.count - current - 1)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(L10n.text("Up Next")).font(.system(size: 15, weight: .semibold))
                if left > 0 { Text("\(left)").font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(Studio.grey) }
                Spacer()
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 8)
            if tracks.isEmpty {
                Text(L10n.text("Nothing Up Next")).font(.system(size: 13)).foregroundStyle(Studio.grey)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                                row(track, index: index, current: current, music: music).id(index)
                            }
                        }
                        .padding(.horizontal, 8).padding(.bottom, 10)
                    }
                    .onAppear { proxy.scrollTo(current, anchor: .top) }
                }
            }
        }
        .frame(width: 360, height: 460)
        .foregroundStyle(Studio.ink)
        .presentationBackground(Studio.surface)
        #if os(iOS)
        .presentationCompactAdaptation(.popover)
        #endif
    }

    private func row(_ track: MusicTrack, index: Int, current: Int, music: MusicPlaybackSession) -> some View {
        let now = index == current
        return Button { music.jump(to: index) } label: {
            HStack(spacing: 12) {
                Group {
                    if now {
                        Image(systemName: music.isPlaying ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(Studio.red)
                    } else {
                        Text("\(index + 1)").monospacedDigit().foregroundStyle(Studio.grey)
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.displayTitle).font(.system(size: 14, weight: now ? .semibold : .regular))
                        .foregroundStyle(now ? Studio.red : Studio.ink).lineLimit(1)
                    Text(track.displayArtistLine).font(.system(size: 12)).foregroundStyle(Studio.grey).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let duration = track.duration {
                    Text(MusicTime.text(duration)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Studio.grey)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 48)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovered == index ? Color.black.opacity(0.05) : .clear)
            }
            .opacity(index < current ? 0.5 : 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        #if !os(tvOS)
        .onHover { inside in
            if inside { hovered = index } else if hovered == index { hovered = nil }
        }
        #endif
    }
}

/// The volume on a ruler: ticks, a red marker where it is set, the percentage; drag along it. The speaker mutes and unmutes.
private struct StudioVolume: View {
    @Binding var level: Double
    @State private var before: Double?

    var body: some View {
        HStack(spacing: 10) {
            Button {
                if level > 0 { before = level; level = 0 } else { level = before ?? 0.6 }
            } label: {
                Image(systemName: Studio.speaker(level)).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Studio.volumeIcon)
                    .frame(width: 40, height: 40)
                    .background { StudioKnob(diameter: 40) }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.text(level > 0 ? "Mute" : "Unmute"))
            .accessibilityLabel(L10n.text(level > 0 ? "Mute" : "Unmute"))
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Canvas { context, size in
                        let count = 48
                        for index in 0...count {
                            let x = 10 + (size.width - 20) * CGFloat(index) / CGFloat(count)
                            let long = index % 6 == 0
                            let length: CGFloat = long ? 9 : 5
                            for top in [true, false] {
                                let y = top ? 6 : size.height - 6 - length
                                context.fill(Path(CGRect(x: x - 0.5, y: y, width: 1, height: length)), with: .color(long ? Studio.tick : Studio.tickShort))
                            }
                        }
                    }
                    let x = 10 + (width - 20) * level
                    Rectangle().fill(Studio.red).frame(width: 2, height: 26).offset(x: x - 1)
                    Text("\(Int((level * 100).rounded()))%")
                        .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                        .fixedSize()
                        .offset(x: level > 0.8 ? x - 44 : x + 8)
                }
                .frame(height: 40)
                .background { Capsule().fill(Studio.volumeInner).shadow(color: Studio.highlight, radius: 1, y: 1) }
                .contentShape(.rect)
                #if !os(tvOS)
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    level = min(1, max(0, (value.location.x - 10) / max(1, width - 20)))
                })
                #endif
            }
            .frame(height: 40)
            .accessibilityElement()
            .accessibilityLabel(L10n.text("Volume"))
            .accessibilityValue("\(Int((level * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in
                level = min(1, max(0, level + (direction == .increment ? 0.1 : -0.1)))
            }
        }
        .padding(6)
        .background { Capsule().fill(Studio.surface).shadow(color: .black.opacity(0.07), radius: 12, y: 6) }
    }
}

/// The turntable, as the Figma community "Vinyl player component" draws it: a white square body with seams and a
/// knob, the song's cover as the record, grain, its rings and red label, the spindle, and a white tonearm on its base. The
/// parts with Figma's shadows are its SVG export's layers rendered at 3x (Design/vinyl/split.py), placed in its own units.
/// The cover turns slowly while the song plays, once every 12 s (at a real 33⅓ a whole cover spun too fast to look at),
/// and the arm turns about its base from the outer groove to the inner one through the song. Drag across it to move
/// through the song.
private struct StudioTurntable: View {
    /// The timeline stops while the app is off screen (`ScenePhase.hidesApp`).
    @Environment(\.scenePhase) private var scenePhase
    @Environment(Store.self) private var store
    let side: CGFloat
    /// What the knob turns: the player's own volume on the Mac, the system's on the iPhone.
    @Binding var volume: Double
    /// Apple TV leaves the volume to the TV: no ticks or turning there.
    var showsKnob = true
    @State private var dragging: Double?

    // The design's units: the body, the box every rendered layer fills (the body and its shadows), the record, the arm's base
    // and the needle where the design draws the arm.
    private static let body = CGRect(x: 282.829, y: 307.869, width: 563.263, height: 563.263)
    private static let canvas = CGRect(x: 278.376, y: 301.19, width: 574.394, height: 578.847)
    private static let centre = CGPoint(x: 564.461, y: 589.5)
    private static let radius: CGFloat = 147.483
    private static let pivot = CGPoint(x: 761.145, y: 393.65)
    private static let needle = CGPoint(x: 597.536, y: 658.028)
    private static let noise = CGRect(x: 411.281, y: 425.704, width: 306.832, height: 306.832)
    /// The knob's centre; its ticks run from straight up (silent) a quarter turn to the right (full), every 15°.
    private static let knob = CGPoint(x: 374.607, y: 793.102)
    /// The needle's way across the record (from its centre): the outer groove when the song starts, the inner one, just
    /// outside the label, when it ends; and its rest, off the record.
    private static let outer: CGFloat = 138, inner: CGFloat = 48, rest: CGFloat = 180
    /// Degrees a second the record turns.
    private static let spin = 30.0

    private var scale: CGFloat { side / Self.body.width }
    /// A point of the design in this view.
    private func place(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - Self.body.minX) * scale, y: (point.y - Self.body.minY) * scale)
    }

    var body: some View {
        let music = store.music
        let total = music.duration ?? 0
        let fraction = dragging ?? MusicSkinParts.fraction(music)
        let down = dragging != nil || music.isPlaying || (music.busy && music.track != nil)
        let turn = Self.turn(reaching: down ? Self.reach(for: fraction) : Self.rest)
        let diameter = Self.radius * 2 * scale
        ZStack(alignment: .topLeading) {
            layer("VinylBase")
            // Every clock in the player stops once it closes, or the closing slide never finishes (see MusicGlassNowPlaying).
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !music.isPlaying || !music.presentsPlayer || scenePhase.hidesApp)) { _ in
                let seconds = music.player.currentTime().seconds
                MusicLargeArtwork(url: music.track?.artwork, lookup: .song(music.track), size: diameter, cornerRadius: diameter / 2)
                    .clipShape(Circle())
                    .rotationEffect(.degrees((seconds.isFinite ? seconds : 0) * Self.spin))
            }
            .frame(width: diameter, height: diameter)
            #if os(macOS)
            .coverLanding(cornerRadius: diameter / 2)
            #endif
            .offset(x: place(Self.centre).x - diameter / 2, y: place(Self.centre).y - diameter / 2)
            // The grain, over the cover.
            Image("VinylNoise").resizable()
                .frame(width: Self.noise.width * scale, height: Self.noise.height * scale)
                .offset(x: (Self.noise.minX - Self.centre.x + Self.radius) * scale, y: (Self.noise.minY - Self.centre.y + Self.radius) * scale)
                .frame(width: diameter, height: diameter, alignment: .topLeading)
                .clipShape(Circle())
                .opacity(0.35)
                .blendMode(.plusDarker)
                .offset(x: place(Self.centre).x - diameter / 2, y: place(Self.centre).y - diameter / 2)
            layer("VinylOverlay").blendMode(.multiply)
            layer("VinylSpindle")
            layer("VinylArm", placed: false)
                .rotationEffect(.radians(turn), anchor: UnitPoint(x: (Self.pivot.x - Self.canvas.minX) / Self.canvas.width,
                                                                  y: (Self.pivot.y - Self.canvas.minY) / Self.canvas.height))
                .offset(x: (Self.canvas.minX - Self.body.minX) * scale, y: (Self.canvas.minY - Self.body.minY) * scale)
            if showsKnob { volumeKnob() }
            // Where the needle is, in the song, while dragging.
            if let dragging {
                Text(MusicTime.text(dragging * total))
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(Studio.faint)
                    .position(x: side * 0.86, y: side * 0.9)
            }
        }
        .frame(width: side, height: side, alignment: .topLeading)
        .compositingGroup()
        .contentShape(.rect)
        #if !os(tvOS)
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { value in dragging = songFraction(at: value.location) }
            .onEnded { value in
                if total > 0 { music.seek(to: songFraction(at: value.location) * total) }
                dragging = nil
            })
        #endif
        .animation(dragging == nil ? .spring(response: 0.8, dampingFraction: 0.86) : nil, value: turn)
        .help(L10n.text("Drag to Seek"))
        .accessibilityElement()
        .accessibilityLabel(L10n.text("Drag to Seek"))
        .accessibilityValue(MusicTime.text(fraction * total))
    }

    /// The knob is the volume, as the ruler under the transport is: its ticks light up to it, a mark on the cap points at it,
    /// and turning it (drag around it) sets it.
    private func volumeKnob() -> some View {
        let middle = place(Self.knob)
        let level = min(1, max(0, volume))
        let hit = 52 * scale
        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for index in 0...6 {
                    let degrees = Double(index) * 15
                    let lit = index == 0 || degrees <= level * 90 + 0.5
                    // As the design colours them: the last red, the rest grey, and black for those the volume reaches.
                    let color = index == 6 ? Color(red: 0.92, green: 0.36, blue: 0.36) : lit ? Color.black : Color(red: 0.67, green: 0.67, blue: 0.66)
                    let tick = CGRect(x: -1.113 * scale, y: -46.72 * scale, width: 2.226 * scale, height: 6.679 * scale)
                    let turn = CGAffineTransform(translationX: middle.x, y: middle.y).rotated(by: degrees * .pi / 180)
                    context.fill(Path(tick).applying(turn), with: .color(color.opacity(index == 6 && !lit ? 0.55 : 1)))
                }
                // The mark on the cap.
                let angle = level * .pi / 2
                let mark = CGPoint(x: middle.x + 12 * scale * CGFloat(sin(angle)), y: middle.y - 12 * scale * CGFloat(cos(angle)))
                let dot = 3.4 * scale
                context.fill(Path(ellipseIn: CGRect(x: mark.x - dot / 2, y: mark.y - dot / 2, width: dot, height: dot)),
                             with: .color(Color(white: 0.45)))
            }
            .allowsHitTesting(false)
            Color.clear
                .frame(width: hit * 2, height: hit * 2)
                .contentShape(Circle())
                #if !os(tvOS)
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let dx = value.location.x - hit, dy = value.location.y - hit
                    guard hypot(dx, dy) > 5 * scale else { return }
                    let degrees = atan2(Double(dx), Double(-dy)) * 180 / .pi
                    volume = degrees < 0 ? (degrees < -90 ? 1 : 0) : min(1, degrees / 90)
                })
                #endif
                .offset(x: middle.x - hit, y: middle.y - hit)
                .help(L10n.text("Volume"))
                .accessibilityElement()
                .accessibilityLabel(L10n.text("Volume"))
                .accessibilityValue("\(Int((level * 100).rounded()))%")
                .accessibilityAdjustableAction { direction in
                    volume = min(1, max(0, volume + (direction == .increment ? 0.1 : -0.1)))
                }
        }
    }

    /// Each layer's picture is cropped to what it draws (Design/vinyl/fit.py): its box, in shares of the canvas. Full-canvas
    /// layers held ~12 MB each while shown, mostly clear pixels (the spindle was 0.2% of its canvas).
    private static let layers: [String: CGRect] = [
        "VinylBase": CGRect(x: 0, y: 0, width: 1, height: 1),
        "VinylArm": CGRect(x: 0.49419, y: 0.10996, width: 0.40244, height: 0.58780),
        "VinylOverlay": CGRect(x: 0.23810, y: 0.24122, width: 0.52033, height: 0.51583),
        "VinylSpindle": CGRect(x: 0.47271, y: 0.47265, width: 0.05110, height: 0.05066),
    ]

    /// One of the rendered layers, in a frame the size of the design's canvas. The arm's is placed by its caller, after it turns.
    @ViewBuilder private func layer(_ name: String, placed: Bool = true) -> some View {
        let box = Self.layers[name] ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let width = Self.canvas.width * scale, height = Self.canvas.height * scale
        let image = Image(name).resizable().interpolation(.high)
            .frame(width: width * box.width, height: height * box.height)
            .offset(x: width * box.minX, y: height * box.minY)
            .frame(width: width, height: height, alignment: .topLeading)
        if placed {
            image.offset(x: (Self.canvas.minX - Self.body.minX) * scale, y: (Self.canvas.minY - Self.body.minY) * scale)
        } else {
            image
        }
    }

    private static func reach(for fraction: Double) -> CGFloat {
        outer - (outer - inner) * CGFloat(min(1, max(0, fraction)))
    }

    // The needle swings on a circle about the pivot. Against the line from the pivot to the record's centre, the angle that
    // puts it `reach` from that centre follows from the triangle pivot, centre, needle.
    private static var arm: CGFloat { hypot(needle.x - pivot.x, needle.y - pivot.y) }
    private static var span: CGFloat { hypot(centre.x - pivot.x, centre.y - pivot.y) }
    private static var toCentre: Double { atan2(Double(centre.y - pivot.y), Double(centre.x - pivot.x)) }
    private static var drawn: Double { atan2(Double(needle.y - pivot.y), Double(needle.x - pivot.x)) }

    /// The arm's turn from where the design draws it that puts the needle `reach` from the record's centre.
    private static func turn(reaching reach: CGFloat) -> Double {
        let cosine = (arm * arm + span * span - reach * reach) / (2 * arm * span)
        return (toCentre - acos(Double(min(1, max(-1, cosine))))) - drawn
    }

    /// Where in the song the needle would land with the arm turned toward `point` (in this view).
    private func songFraction(at point: CGPoint) -> Double {
        let design = CGPoint(x: point.x / scale + Self.body.minX, y: point.y / scale + Self.body.minY)
        let off = Self.toCentre - atan2(Double(design.y - Self.pivot.y), Double(design.x - Self.pivot.x))
        let reach = sqrt(max(0, Double(Self.arm * Self.arm + Self.span * Self.span) - 2 * Double(Self.arm * Self.span) * cos(off)))
        return min(1, max(0, (Double(Self.outer) - reach) / Double(Self.outer - Self.inner)))
    }
}

#if os(iOS)
/// The Studio skin on the iPhone and iPad, upright: the song and its buttons over the turntable (whose knob turns the
/// system volume, as the side buttons do), the time, the lyrics over the dot wave, the transport, and Shuffle and Repeat.
/// Laid out at one size and scaled to the screen, as on the Mac.
struct MusicStudioPhone<Menu: View>: View {
    @Environment(Store.self) private var store
    let menu: Menu
    /// Closes Now Playing where it covers the screen; nil in a sheet, which is swiped away.
    let close: (() -> Void)?
    @State private var showsQueue = false
    @State private var system = MusicVolumeSlider.SystemSlider()
    @State private var level = Double(AVAudioSession.sharedInstance().outputVolume)

    private static var design: CGSize { CGSize(width: 390, height: 812) }
    /// The turntable's side.
    private static var deck: CGFloat { 296 }

    var body: some View {
        let music = store.music
        let volume = Binding(get: { level }, set: { level = $0; system.set($0) })
        GeometryReader { proxy in
            let scale = min(1.15, proxy.size.width / Self.design.width, proxy.size.height / Self.design.height)
            VStack(spacing: 0) {
                header(music).contentShape(.rect).pullsNowPlayingDown()
                StudioTurntable(side: Self.deck, volume: volume).padding(.top, 14)
                // Above "Next song in", in the space beside the clock, so the page never moves.
                StudioPhoneTime()
                    .overlay(alignment: .topTrailing) { StudioSleepBadge(item: music.sleepItem) }
                    .padding(.top, 12)
                // The line before and the one being sung, which can take two lines.
                StudioWaveform(lyricLines: 2, lyricsHeight: 70, currentSize: 16, minWave: 40, inset: 14, showsTimes: false)
                    .frame(height: 178)
                    .padding(.top, 8)
                transport(music).padding(.top, 14)
                modes(music).padding(.top, 14)
            }
            .padding(.horizontal, 16)
            .frame(width: Self.design.width, height: Self.design.height, alignment: .top)
            .scaleEffect(scale)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .foregroundStyle(Studio.ink)
        .tint(Studio.red)
        .background { StudioBackdrop() }
        // The system's volume, read and set through a hidden volume view, as the standard player's slider does.
        .background { MusicVolumeSlider.HiddenVolumeView(system: system).frame(width: 1, height: 1).opacity(0.01) }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { level = Double($0) }
        .nowPlayingSheetGround { Studio.ground }
    }

    /// Close, the song, AirPlay, Up Next and the song's menu.
    private func header(_ music: MusicPlaybackSession) -> some View {
        HStack(spacing: 10) {
            if let close { knob("chevron.down", label: "Close", action: close) }
            VStack(alignment: .leading, spacing: 2) {
                MusicTrackLink(.album, track: music.track) {
                    Text(music.track?.title ?? "").font(.system(size: 16, weight: .semibold)).lineLimit(1)
                }
                MusicBylineLinks(track: music.track)
                    .font(.system(size: 12)).foregroundStyle(Studio.grey)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            MusicLikeCurrentButton(size: 14, frame: 36, on: Studio.red, off: Studio.ink) { StudioKnob(diameter: 36) }
            StudioRoutePicker().frame(width: 36, height: 36).background { StudioKnob(diameter: 36) }
            knob("list.bullet", label: "Up Next") { showsQueue = true }
                .popover(isPresented: $showsQueue, arrowEdge: .top) { StudioQueue().environment(store) }
            menu
                .foregroundStyle(Studio.ink)
                .tint(Studio.ink)
                .frame(width: 36, height: 36)
                .background { StudioKnob(diameter: 36) }
        }
        .frame(height: 40)
    }

    private func knob(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(Studio.ink)
                .frame(width: 36, height: 36)
                .background { StudioKnob(diameter: 36) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text(label))
    }



    private func transport(_ music: MusicPlaybackSession) -> some View {
        HStack(spacing: 14) {
            StudioRoundButton(symbol: "backward.fill", label: "Previous", diameter: 56) { music.previous() }
            MusicSkinPlayButton(diameter: 68, fill: Studio.ink, ink: Studio.playGlyph)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 5)
            StudioRoundButton(symbol: "forward.fill", label: "Next", diameter: 56) { music.next() }.disabled(!music.canAdvance)
        }
        .padding(8)
        .background { Capsule().fill(Studio.surface).shadow(color: .black.opacity(0.08), radius: 14, y: 8).shadow(color: Studio.highlight, radius: 6, x: -3, y: -3) }
    }

    /// Shuffle, with the next song, and Repeat, as two small cards with red switches.
    private func modes(_ music: MusicPlaybackSession) -> some View {
        let next = MusicSkinParts.upcoming(music).first?.element
        return HStack(spacing: 10) {
            mode(symbol: music.playOrder.symbol, title: music.playOrder.label, on: music.playOrder != .inOrder, detail: next?.title ?? L10n.text("Nothing Up Next"),
                 enabled: music.changesPlayOrder) { music.cyclePlayOrder() }
            mode(symbol: "repeat", title: L10n.text("Repeat"), on: music.activeListRepeat,
                 detail: L10n.text(music.activeListRepeat ? "Repeat All" : "Repeat Off"), enabled: music.offersRepeat) { music.toggleListRepeat() }
        }
    }

    private func mode(symbol: String, title: String, on: Bool, detail: String, enabled: Bool, toggle: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Label(title, systemImage: symbol)
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Studio.pillLabel).lineLimit(1)
                    .padding(.horizontal, 9).frame(height: 24)
                    .background { Capsule().fill(Studio.pill).overlay { Capsule().strokeBorder(Studio.pillStroke, lineWidth: 0.5) } }
                Spacer(minLength: 0)
                StudioSwitch(on: on, action: toggle).disabled(!enabled).accessibilityLabel(title)
            }
            Text(detail).font(.system(size: 15, weight: .semibold)).lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { StudioCard(radius: 18) }
    }
}

/// The system's AirPlay button, in Studio's greys.
private struct StudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.8, alpha: 1) : UIColor(white: 0.3, alpha: 1) }
        view.activeTintColor = UIColor(red: 0.93, green: 0.2, blue: 0.2, alpha: 1)
        view.prioritizesVideoDevices = false
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif

#if os(tvOS)
/// The Studio skin on Apple TV, behind AVKit's controls (which the remote works as everywhere): the turntable beside the
/// song, its time, the lyrics over the dot wave, and Shuffle and Repeat as they're set in the transport bar. Nothing on it
/// takes focus. Laid out at one size and scaled to the screen, as on the Mac.
struct MusicStudioTV: View {
    @Environment(Store.self) private var store
    /// The transport bar's Lyrics switch.
    let showsLyrics: Bool

    private static var design: CGSize { CGSize(width: 1100, height: 620) }
    private static var deck: CGFloat { 470 }
    private static var gap: CGFloat { 60 }
    private static var right: CGFloat { design.width - deck - gap - 100 }

    var body: some View {
        let music = store.music
        GeometryReader { proxy in
            let scale = min(proxy.size.width / Self.design.width, proxy.size.height / Self.design.height)
            HStack(alignment: .center, spacing: Self.gap) {
                StudioTurntable(side: Self.deck, volume: .constant(1), showsKnob: false)
                info(music).frame(width: Self.right)
            }
            // A little above the middle: AVKit's transport bar comes up from the foot.
            .offset(y: -14)
            .frame(width: Self.design.width, height: Self.design.height)
            .scaleEffect(scale)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .foregroundStyle(Studio.ink)
        .tint(Studio.red)
        .background { StudioBackdrop() }
    }

    private func info(_ music: MusicPlaybackSession) -> some View {
        let upcoming = MusicSkinParts.upcoming(music)
        return VStack(alignment: .leading, spacing: 0) {
            Text(music.track?.title ?? "").font(.system(size: 22, weight: .semibold)).lineLimit(1)
            Text(MusicSkinParts.byline(music.track)).font(.system(size: 14)).foregroundStyle(Studio.grey).lineLimit(1).padding(.top, 3)
            StudioInfoTime(size: 96, topPadding: 6).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottomTrailing) { StudioSleepBadge(item: music.sleepItem) }
            StudioWaveform(lyricLines: showsLyrics ? 3 : 0, lyricsHeight: showsLyrics ? 92 : 0, currentSize: 19, minWave: 70, inset: 18, showsTimes: false)
                .frame(height: 210)
                .padding(.top, 14)
            HStack(spacing: 12) {
                modeCard(symbol: music.playOrder.symbol, title: music.playOrder.label, on: music.playOrder != .inOrder,
                         big: upcoming.first?.element.title ?? L10n.text("Nothing Up Next"),
                         foot: upcoming.first?.element.artistLine ?? "")
                modeCard(symbol: "repeat", title: L10n.text("Repeat"), on: music.activeListRepeat,
                         big: L10n.text(music.activeListRepeat ? "Repeat All" : "Repeat Off"), foot: MusicCount.songs(music.queue?.tracks.count ?? 0))
            }
            .frame(height: 92)
            .padding(.top, 14)
        }
    }

    /// As on the Mac, without the tap: Shuffle and Repeat are set in the transport bar.
    private func modeCard(symbol: String, title: String, on: Bool, big: String, foot: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(title, systemImage: symbol)
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Studio.pillLabel)
                    .padding(.horizontal, 9).frame(height: 24)
                    .background { Capsule().fill(Studio.pill).overlay { Capsule().strokeBorder(Studio.pillStroke, lineWidth: 0.5) } }
                Spacer()
                StudioSwitch(on: on) {}
            }
            Spacer(minLength: 0)
            Text(big).font(.system(size: 20, weight: .semibold)).tracking(-0.5).lineLimit(1).minimumScaleFactor(0.7)
            if !foot.isEmpty {
                Label(foot, systemImage: "music.note").font(.system(size: 12)).foregroundStyle(Studio.grey).lineLimit(1).padding(.top, 3)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { StudioCard(radius: 22) }
    }
}
#endif
#endif
