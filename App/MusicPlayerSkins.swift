import SwiftUI
import TVCore
#if os(macOS)
import AppKit
import AVFoundation
#elseif os(iOS)
import AVFoundation
import AVKit
import CoreImage
#endif

/// How Now Playing looks (Settings › Music Settings › Player Style, and the song's menu): on the Mac when it covers the
/// window, on the iPhone and iPad as the Now Playing screen, on Apple TV behind the player's controls.
enum MusicPlayerSkin: String, CaseIterable, Identifiable, Sendable {
    /// The cover beside the lyrics or Up Next, on a backdrop blurred from the cover.
    case standard
    /// A thick glass slab over the cover: the song and Up Next on clear glass, the time and controls on a dark panel.
    case glass
    /// Light and soft: a large time, a dial around the cover and the song as a waveform, in black, grey and red.
    case studio
    /// A record player in 3D, with the queue as a shelf of sleeves beside it (MusicTurntableNowPlaying; MusicTurntableTV on
    /// Apple TV).
    case turntable

    static let key = "music.playerSkin"
    var id: String { rawValue }

    var name: String {
        switch self {
        case .standard: L10n.text("Standard")
        case .glass: L10n.text("Glass")
        // Its own key: "Studio" alone is a film's studio in the other languages (出品公司).
        case .studio: L10n.text("Studio (Player Style)")
        case .turntable: L10n.text("Turntable")
        }
    }

    /// Glass and Studio are Pro's (MusicSkinAccess); Standard and Turntable are free for everyone.
    var proOnly: Bool { self == .glass || self == .studio }

    /// The styles offered: all of them where Pro can be had; the free ones alone in App Store builds, which have no Pro
    /// (as the Pro app icons).
    @MainActor static var offered: [MusicPlayerSkin] {
        guard AccountStore.shared.proAvailable else { return allCases.filter { !$0.proOnly } }
        return allCases
    }

    /// The style shown for a saved choice: one not offered shows as Standard.
    @MainActor static func shown(_ saved: MusicPlayerSkin) -> MusicPlayerSkin { offered.contains(saved) ? saved : .standard }
}

/// Glass and Studio are for Pro members. Anyone else gets three free tries of each: each time Now Playing opens in
/// one of them uses one of its tries (switching back to a style already shown in this opening doesn't use another).
/// After that, Now Playing shows Standard, says why once, and the choice goes back to Standard so it doesn't say so
/// every time.
@MainActor @Observable final class MusicSkinAccess {
    static let shared = MusicSkinAccess()
    static let freeTries = 3
    private static func usedKey(_ skin: MusicPlayerSkin) -> String { "music.playerSkin.freeTriesUsed.\(skin.rawValue)" }

    /// What Now Playing shows while it's open.
    private(set) var showing = MusicPlayerSkin.standard
    #if os(iOS)
    /// The style at presentation time. Changing style inside Now Playing must not replace its presentation (#5167).
    private(set) var openingSkin = MusicPlayerSkin.standard
    #endif
    /// A try refused, for the toast (MusicSkinRefusalToast), and the style it was for.
    private(set) var refusal: UUID?
    private(set) var refused = MusicPlayerSkin.glass
    /// Free tries used so far per style, kept in UserDefaults.
    private(set) var used: [MusicPlayerSkin: Int] = Dictionary(uniqueKeysWithValues: MusicPlayerSkin.allCases.filter(\.proOnly).map {
        ($0, UserDefaults.standard.integer(forKey: MusicSkinAccess.usedKey($0)))
    })
    func triesLeft(_ skin: MusicPlayerSkin) -> Int { max(0, Self.freeTries - (used[skin] ?? 0)) }

    /// Under the styles in the Player Style menus, for anyone without Pro: the tries left of each, or that they're used up.
    var note: String {
        let styles = MusicPlayerSkin.offered.filter(\.proOnly)
        // One style per line. As a single comma-joined line the "Free tries left: Glass 3, Studio 3" tail was cut
        // off in the Player Style menu at normal text sizes (#5183, #5186); only the smallest font showed it all.
        let left = styles.map { L10n.text("%@ %d", $0.name, triesLeft($0)) }.joined(separator: "\n")
        let any = styles.contains { triesLeft($0) > 0 }
        return L10n.text("Glass and Studio are for Pro members.") + "\n"
            + (any ? L10n.text("Free tries left: %@", left) : L10n.text("Your free tries are used up."))
    }
    /// A locked style picked in the Music page's Player Style menu, for the notice there (MusicSkinRefusalToast with
    /// `picks`): the menu shows only a lock, so picking says what the lock means (#5373).
    private(set) var pick: UUID?
    private(set) var picked = MusicPlayerSkin.glass
    /// The notice's second line: the tries left of the style picked, or that they're used up.
    func triesNote(_ skin: MusicPlayerSkin) -> String {
        triesLeft(skin) > 0 ? L10n.text("Free tries left: %@", L10n.text("%@ %d", skin.name, triesLeft(skin)))
            : L10n.text("Your free tries of %@ are used up.", skin.name)
    }
    func notePick(_ skin: MusicPlayerSkin) {
        guard skin.proOnly, MusicPlayerSkin.offered.contains(skin), !AccountStore.shared.isPro else { pick = nil; return }
        picked = skin
        pick = UUID()
        AccessibilityNotification.Announcement(L10n.text("Glass and Studio are for Pro members.") + " " + triesNote(skin)).post()
    }
    func clearPick(_ id: UUID) { if pick == id { pick = nil } }
    @ObservationIgnored private var open = false
    /// The styles this opening already used a try on: switching back to one is free until Now Playing closes.
    @ObservationIgnored private var triedThisOpening: Set<MusicPlayerSkin> = []

    private var chosen: MusicPlayerSkin {
        MusicPlayerSkin(rawValue: UserDefaults.standard.string(forKey: MusicPlayerSkin.key) ?? "") ?? .standard
    }

    /// Now Playing opened (MusicPlaybackSession.presentsPlayer).
    func opened() {
        open = true
        triedThisOpening = []
        showing = admit(chosen)
        #if os(iOS)
        openingSkin = showing
        #endif
    }

    func closed() { open = false }

    /// The choice changed: in Music Settings, the song's menu or the transport bar.
    func chose(_ skin: MusicPlayerSkin) {
        guard open else { return }
        showing = admit(skin)
    }

    func clear(_ id: UUID) { if refusal == id { refusal = nil } }

    private func admit(_ choice: MusicPlayerSkin) -> MusicPlayerSkin {
        let skin = MusicPlayerSkin.shown(choice)
        guard skin.proOnly, !AccountStore.shared.isPro, !triedThisOpening.contains(skin) else { return skin }
        #if DEBUG
        // A Mac QA run shares the real app's preferences (CFFIXED_USER_HOME doesn't move them): it uses no tries and
        // never sets the choice back.
        if UserDefaults.standard.bool(forKey: "qaIsolatedData") { return skin }
        #endif
        let count = used[skin] ?? 0
        if count < Self.freeTries {
            used[skin] = count + 1
            UserDefaults.standard.set(count + 1, forKey: Self.usedKey(skin))
            triedThisOpening.insert(skin)
            return skin
        }
        refused = skin
        refusal = UUID()
        AccessibilityNotification.Announcement(
            L10n.text("Glass and Studio are for Pro members.") + " " + L10n.text("Your free tries of %@ are used up.", skin.name)).post()
        UserDefaults.standard.set(MusicPlayerSkin.standard.rawValue, forKey: MusicPlayerSkin.key)
        return .standard
    }
}

/// Player Style as its own button beside Music Settings on the Music page: a menu of the styles. Only where there is
/// more than one style to pick (`MusicPlayerSkin.offered`).
struct MusicPlayerStyleButton: View {
    @StoredSetting(MusicPlayerSkin.key) private var skin = MusicPlayerSkin.standard

    var body: some View {
        Menu {
            // A lock on the styles Pro brings, instead of the paragraph under the menu: the paragraph made the menu
            // tall for one line of it (#5373). Picking a locked style says what the lock means, in a notice over the
            // page (MusicSkinAccess.notePick); the settings page keeps the whole note.
            Picker(L10n.text("Player Style"), selection: Binding(get: { skin }, set: { skin = $0; MusicSkinAccess.shared.notePick($0) })) {
                MusicPlayerStyleChoices()
            }
            .pickerStyle(.inline)
        } label: {
            #if os(tvOS)
            Label(L10n.text("Player Style"), systemImage: "paintpalette")
            #else
            Image(systemName: "paintpalette")
            #endif
        }
        #if os(macOS)
        .menuIndicator(.hidden)
        #endif
        #if !os(tvOS)
        .help(L10n.text("Player Style"))
        #endif
        .accessibilityLabel(L10n.text("Player Style"))
        .accessibilityIdentifier("music.playerStyle")
    }
}

/// The styles as the rows of a Player Style menu: a lock on the ones Pro brings, for anyone without Pro (#5373).
struct MusicPlayerStyleChoices: View {
    var body: some View {
        let locked = !AccountStore.shared.isPro && MusicPlayerSkin.offered.contains(where: \.proOnly)
        ForEach(MusicPlayerSkin.offered) { style in
            if !locked {
                Text(style.name).tag(style)
            } else if style.proOnly {
                Label(style.name, menuIcon: "lock.fill").tag(style)
            } else {
                #if os(iOS)
                // iOS 26 menus draw a row's picture before its name and start a row without one further left: an
                // empty picture keeps the free styles' names in line with the locked ones'.
                Label { Text(style.name) } icon: { Image(uiImage: Self.blank) }.tag(style)
                #else
                Text(style.name).tag(style)
                #endif
            }
        }
    }

    #if os(iOS)
    private static let blank = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in }
    #endif
}

/// Over Now Playing, for a few seconds after a free try was refused: the styles but Standard are for Pro members.
/// With `picks`, over the Music page instead, after a locked style was picked in its Player Style menu: the same
/// line, and the tries left of that style.
struct MusicSkinRefusalToast: ViewModifier {
    var picks = false
    @State private var access = MusicSkinAccess.shared

    #if os(tvOS)
    private static let icon: CGFloat = 40, title: CGFloat = 28, hint: CGFloat = 24, height: CGFloat = 76, spacing: CGFloat = 14, inset: CGFloat = 70
    #elseif os(macOS)
    private static let icon: CGFloat = 24, title: CGFloat = 14, hint: CGFloat = 12, height: CGFloat = 44, spacing: CGFloat = 9, inset: CGFloat = 64
    #else
    private static let icon: CGFloat = 24, title: CGFloat = 15, hint: CGFloat = 13, height: CGFloat = 52, spacing: CGFloat = 10, inset: CGFloat = 8
    #endif
    /// From the top of the Music page, under its bar.
    #if os(tvOS)
    private static let pageInset: CGFloat = 40
    #else
    private static let pageInset: CGFloat = 8
    #endif

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            ZStack {
                if let id = picks ? access.pick : access.refusal {
                    label
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .task(id: id) {
                            try? await Task.sleep(for: .seconds(3.5))
                            guard !Task.isCancelled else { return }
                            withAnimation(.smooth(duration: 0.3)) { if picks { access.clearPick(id) } else { access.clear(id) } }
                        }
                }
            }
            .padding(.top, picks ? Self.pageInset : Self.inset)
            .padding(.horizontal, 16)
            .animation(.smooth(duration: 0.35), value: picks ? access.pick : access.refusal)
            .allowsHitTesting(false)
        }
    }

    private var label: some View {
        HStack(spacing: Self.spacing) {
            Image(systemName: "lock.fill")
                .font(.system(size: Self.icon * 0.45, weight: .bold))
                .frame(width: Self.icon, height: Self.icon)
                .background(Circle().fill(Color(red: 0.62, green: 0.4, blue: 0.95)))
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.text("Glass and Studio are for Pro members.")).font(.system(size: Self.title, weight: .semibold))
                Text(picks ? access.triesNote(access.picked) : L10n.text("Your free tries of %@ are used up.", access.refused.name))
                    .font(.system(size: Self.hint)).foregroundStyle(.white.opacity(0.7))
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        }
        .foregroundStyle(.white)
        .padding(.leading, Self.height * 0.2).padding(.trailing, Self.height * 0.45)
        .frame(height: Self.height)
        .background(Capsule().fill(Color.black.opacity(0.55)))
        .glassSurface(.regular, in: Capsule())
        .environment(\.colorScheme, .dark)
    }
}

#if os(macOS) || os(iOS) || os(tvOS)
/// The skins' shared reading of the session.
@MainActor
enum MusicSkinParts {
    /// "Artist — Album".
    static func byline(_ track: MusicTrack?) -> String {
        [track?.displayArtistLine, track?.displayAlbum].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
    }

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

    /// Some services ask to be named while their audio plays.
    static func credit(_ music: MusicPlaybackSession) -> String? {
        guard music.failure == nil, let provider = music.selection?.candidate.provider else { return nil }
        return CloudMusic.current?.channel(provider)?.credit
    }

    /// The cover large enough to fill the screen: the source's at the largest size its CDN serves (QQ's stop at 800
    /// pixels), then Apple Music's copy of the album, which comes at any size, once loaded.
    static func fullCover(_ track: MusicTrack?, side: Int, show: @MainActor (CGImage) -> Void) async {
        guard let url = track?.artwork else { return }
        if let image = await PosterPalette.image(MusicCovers.upscaled(url, side: side) ?? url, pixels: side), !Task.isCancelled {
            show(image)
        }
        guard let track, let copy = AppleMusicCatalog.artwork(await AppleMusicCatalog.shared.cover(for: track), side: side * 3 / 2),
              let sharp = await PosterPalette.image(copy, pixels: side * 3 / 2), !Task.isCancelled else { return }
        show(sharp)
    }
}

#if !os(tvOS)
/// Music Settings › Player Style, with the glass's tint for each theme while Glass is picked.
struct MusicPlayerStyleSection: View {
    @StoredSetting(MusicPlayerSkin.key) private var skin = MusicPlayerSkin.standard
    @StoredSetting(LiquidGlass.lightTintKey) private var lightTint = 1.0
    @StoredSetting(LiquidGlass.darkTintKey) private var darkTint = 1.0

    var body: some View {
        Section {
            Picker(L10n.text("Player Style"), selection: $skin.animation(.smooth)) {
                // The same rows as the Player Style menus, with a lock on the styles Pro brings: here they looked
                // like any other style, so a Pro skin could be picked without a sign and only Now Playing said why
                // (#7411).
                MusicPlayerStyleChoices()
            }
            .accessibilityIdentifier("music.playerSkin")
            if skin == .glass {
                tint(L10n.text("Glass Tint in Light Mode"), value: $lightTint)
                tint(L10n.text("Glass Tint in Dark Mode"), value: $darkTint)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if skin == .glass {
                    Text(L10n.text("How strongly the glass is tinted. Less shows more of the cover; more keeps the text easier to read."))
                } else {
                    #if os(macOS)
                    Text(L10n.text("How Now Playing looks when it fills the window. It's also in the song's More menu."))
                    #else
                    Text(L10n.text("How Now Playing looks. It's also in the song's More menu."))
                    #endif
                }
                if !AccountStore.shared.isPro { Text(MusicSkinAccess.shared.note) }
            }
            .formNote()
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

#endif

/// The lyrics as a skin shows them: a few lines around the one being sung, which is lit (with its translation under it
/// when Show Translation is on), the others dimmed; click a line to go to it. Lyrics without times show from the top,
/// unlit. While they load, and when there are none, one quiet line says so.
struct MusicSkinLyrics: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("musicShowsTranslation") private var showsTranslation = true
    @AppStorage(MusicLyricRomanization.key) private var showsRomanization = false
    /// Lines shown, counting the current one, and how many of them come before it.
    var lines = 4
    var before = 1
    var size: CGFloat = 15
    var currentSize: CGFloat = 19
    var lit: Color
    var dim: Color
    var empty: String? = nil
    /// Opt in only for the skin that wants word timing in its compact lyric window (#9234).
    var timedSkin: MusicPlayerSkin? = nil

    var body: some View {
        let music = store.music
        // The listener's face, size, spacing and colours (#4604); each is the style's own by default.
        let look = MusicLyricsLook.shared
        if let lyrics = music.lyrics, !lyrics.lines.isEmpty {
            let all = lyrics.lines
            let current = lyrics.synced ? music.currentLyric : nil
            let activeIndices = music.currentLyricIndices
            let primaryAgent = MusicLyricAlignment.primaryAgent(in: lyrics)
            // With Show Next Line on (#4848), two lines are the one being sung and the next, not the one before.
            let shown = Array(MusicLyrics.window(current: current, count: lines, total: all.count, before: before,
                                                 showsNext: look.showsNextLine))
            VStack(alignment: .leading, spacing: size * look.scale * 0.6 * look.lineSpacing) {
                ForEach(shown, id: \.self) { index in
                    line(all[index], now: activeIndices.contains(index), synced: lyrics.synced, music: music,
                         alignment: MusicLyricAlignment.shown(for: all[index], primaryAgent: primaryAgent))
                        // The line leaving fades out quickly, so it never shows over the one taking its place.
                        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 12)),
                                                                                        removal: .opacity.animation(.easeOut(duration: 0.12))))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: current)
        } else if let note = music.lyricsLoading || music.busy ? L10n.text("Loading…") : music.lyricsInstrumental && empty != nil ? L10n.text("Instrumental Music") : empty {
            Text(note).font(.system(size: size)).foregroundStyle(look.upcoming(dim)).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func line(_ line: MusicLyricLine, now: Bool, synced: Bool, music: MusicPlaybackSession,
                      alignment: MusicLyricAlignment) -> some View {
        let text = line.text.trimmingCharacters(in: .whitespaces)
        let look = MusicLyricsLook.shared
        let scale: CGFloat = (line.isBackground == true ? 0.72 : 1) * look.scale
        let dim = look.upcoming(dim)
        return VStack(alignment: alignment.horizontal, spacing: 3) {
            if let timedSkin, now, synced, let words = line.words,
               words.contains(where: { $0.time.isFinite && $0.endTime.isFinite && $0.endTime > $0.time }) {
                // Use the shared media-clock renderer, not inferred timings from plain LRC.
                MusicLyricText(line: line, fontSize: currentSize * scale, active: true, synced: true,
                               color: look.sung(lit), music: music, alignment: alignment,
                               followsPlayer: true, dim: dim, highlight: look.highlight,
                               requiredSkin: timedSkin, maximumRows: 2)
                    .id(line)
            } else {
                Text(text.isEmpty ? "♪" : text)
                    .font(look.font(size: (now ? currentSize : size) * scale, weight: now ? .semibold : .regular))
                    .foregroundStyle(now ? look.sung(lit) : dim)
                    .lineLimit(2)
            }
            if now, showsRomanization, let romanization = line.romanization, !romanization.isEmpty {
                Text(romanization).font(look.font(size: size * 0.9 * scale, weight: .regular)).foregroundStyle(dim).lineLimit(1)
            }
            if now, showsTranslation, let translation = line.translation, !translation.isEmpty {
                Text(translation).font(look.font(size: size * 0.9 * scale, weight: .regular)).foregroundStyle(dim).lineLimit(1)
            }
        }
        .multilineTextAlignment(alignment.text)
        .frame(maxWidth: .infinity, alignment: alignment.frame)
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

#endif

#if os(macOS)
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
            if music.track?.artwork == nil { cover = nil }
            // The cover fills the window, so as MusicLargeArtwork does.
            await MusicSkinParts.fullCover(music.track, side: 1600) { image in withAnimation(.easeInOut(duration: 0.5)) { cover = image } }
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
        // The whole queue, as the standard player's Up Next (#7859).
        let rows = music.queue?.upNextRows() ?? []
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("Now Playing")).textCase(.uppercase)
                    .font(.system(size: 11, weight: .semibold)).tracking(1.6)
                    .glassInk(ink, secondary: true)
                Spacer()
                menu.glassInk(ink).offset(y: -6)
            }
            MusicTrackLink(.album, track: music.track) {
                Text(music.track?.title ?? "")
                    .font(.system(size: 34, weight: .bold))
                    .lineLimit(roomy ? 2 : 1).minimumScaleFactor(0.7)
                    .glassInk(ink)
            }
            .padding(.top, 6)
            MusicTrackLink(.artist, track: music.track) { Text(music.track?.artistLine ?? "").lineLimit(1) }
                .font(.system(size: 19))
                .glassInk(ink, secondary: true)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 10) {
                if let album = music.track?.album, !album.isEmpty, album != music.track?.title { infoRow("opticaldisc", ContentText.display(album), ink: ink) }
                if let format = MusicSkinParts.format(music) { infoRow("waveform", format, ink: ink) }
                if let failure = music.failure { infoRow("exclamationmark.triangle", failure, ink: ink) }
                else if music.phase == .resolving { infoRow("antenna.radiowaves.left.and.right", L10n.text("Finding the best channel…"), ink: ink) }
                if let credit = MusicSkinParts.credit(music) { infoRow("info.circle", credit, ink: ink) }
            }
            .padding(.top, 20)
            Text(L10n.text("Up Next"))
                .font(.system(size: 18, weight: .semibold))
                .glassInk(ink)
                .padding(.top, roomy ? 28 : 20)
                .padding(.bottom, 6)
            if rows.isEmpty {
                Text(L10n.text("Nothing Up Next")).font(.system(size: 15)).glassInk(ink, secondary: true).padding(.top, 6)
                Spacer(minLength: 0)
            } else {
                // Every song of the queue, the played ones above, scrolling in the room left, fading out at the slab's foot.
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { row in upNextRow(row, ink: ink, music: music).id(row.position) }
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
                    // The song playing at the top, the songs after it below, as the list read before it kept the played ones:
                    // when the song changes, and as the player opens (a moment late, once the rows are laid out).
                    .onChange(of: music.queue?.index) { _, index in
                        if let index { proxy.scrollTo(index, anchor: .top) }
                    }
                    .task {
                        guard let index = music.queue?.index, index > 0 else { return }
                        try? await Task.sleep(for: .milliseconds(60))
                        proxy.scrollTo(index, anchor: .top)
                    }
                }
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

    /// A song of the queue; the pointer lights it as a lighter layer of the glass, a click plays it. One already played
    /// is dimmed and the one playing shows a speaker, as in the standard player's Up Next (#7859).
    private func upNextRow(_ row: MusicQueueRow, ink: LiquidGlassInk, music: MusicPlaybackSession) -> some View {
        let index = row.position, track = row.track
        var lit = hoveredRow == index
        #if DEBUG
        // `-qaGlassHoverRow <n>`: Up Next's nth song shows the hover plate, for screenshots.
        if hoveredRow == nil, UserDefaults.standard.object(forKey: "qaGlassHoverRow") != nil {
            lit = index == (music.queue?.index ?? 0) + UserDefaults.standard.integer(forKey: "qaGlassHoverRow")
        }
        #endif
        return Button { music.jump(to: index) } label: {
            HStack(spacing: 12) {
                Image(systemName: row.state == .current ? "speaker.wave.2.fill" : "music.note")
                    .font(.system(size: 13, weight: .medium)).frame(width: 18).glassInk(ink, secondary: true)
                Text(track.displayTitle).font(.system(size: 15, weight: .medium)).lineLimit(1).glassInk(ink)
                Spacer(minLength: 8)
                if let duration = track.duration {
                    Text(MusicTime.text(duration)).font(.system(size: 14)).monospacedDigit().glassInk(ink, secondary: true)
                }
            }
            .opacity(row.state == .heard ? 0.55 : 1)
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
            HStack(alignment: .center) {
                MusicGlassElapsedTime(size: 52)
                Spacer(minLength: 12)
                // Like, across from the clock: the song's one-tap keep (#5519).
                MusicLikeCurrentButton(size: 17, frame: 38, on: Self.red, off: .white.opacity(0.8)) { Circle().fill(.white.opacity(0.1)) }
            }
            MusicScrubber().padding(.top, 10)
            transport(music).padding(.top, 14)
            Rectangle().fill(.white.opacity(0.14)).frame(height: 0.5).padding(.top, 22)
            volume(music).padding(.top, 20)
            // The rest of the panel: the lyrics, fading out at the foot rather than cut.
            MusicSkinLyrics(lines: 5, before: 1, size: 14, currentSize: 18, lit: .white, dim: .white.opacity(0.42),
                            empty: L10n.text("No Lyrics"))
                .padding(.top, 22)
                // Only the room left: a long, wrapped or translated line never pushes the controls above it.
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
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
            MusicMacButton(symbol: music.playOrder.symbol, label: music.playOrder.label, size: 13, on: music.playOrder != .inOrder, frame: 32) { music.cyclePlayOrder() }
            Spacer(minLength: 0)
            MusicMacButton(symbol: "backward.fill", label: "Previous", size: 20, prominent: true, frame: 44) { music.previous() }
            Spacer(minLength: 0)
            MusicSkinPlayButton(diameter: 58, fill: .white, ink: .black)
            Spacer(minLength: 0)
            MusicMacButton(symbol: "forward.fill", label: "Next", size: 20, prominent: true, frame: 44) { music.next() }.disabled(!music.canAdvance)
            Spacer(minLength: 0)
            MusicMacButton(symbol: "repeat", label: L10n.text(music.activeListRepeat ? "Repeat All" : "Repeat Off"), size: 13, on: music.activeListRepeat, frame: 32) { music.toggleListRepeat() }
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
#endif

#if !os(tvOS)
/// The Glass clock on its own, so the quarter-second position ticks redraw only it, not the whole
/// skin with its top buttons and song menu (#6000).
private struct MusicGlassElapsedTime: View {
    @Environment(Store.self) private var store
    var size: CGFloat
    var body: some View {
        Text(MusicTime.text(store.music.seekingTo ?? store.music.position))
            .font(.system(size: size, weight: .bold)).monospacedDigit()
            .foregroundStyle(Color(red: 0.96, green: 0.26, blue: 0.19))
            .contentTransition(.numericText())
    }
}
#endif

#if os(macOS) || os(iOS) || os(tvOS)
/// The loading animation's dots (HeroDotGrid and its fBm, at the heroes' breathing pace) behind the dark panel: they drift
/// while the song plays and hold still while it's paused. Each dot shows the cover under it, blurred, livelier and lifted
/// so a dark cover still shows; white before a cover arrives.
private struct GlassDotField: View {
    /// The timeline stops while the app is off screen (`ScenePhase.hidesApp`).
    @Environment(\.scenePhase) private var scenePhase
    let playing: Bool
    let cover: CGImage?
    /// The dots' spacing and the noise's scale, in points: larger on a TV, seen from across the room.
    var pitch: Float = 11
    var noiseScale: Float = 110
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clock = Date()

    var body: some View {
        GeometryReader { proxy in
            let grid = HeroDotGrid(box: proxy.size, pitch: pitch, noiseScale: noiseScale)
            // Only the dots move: the blurred cover is drawn once, outside the clock (inside it, it was blurred again each frame).
            // Where the shaders cannot run (#5551) the cover shows through a plain dim mask instead of the dots.
            paint(proxy.size).mask {
                if DotShaders.supported {
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: !playing || reduceMotion || scenePhase.hidesApp)) { context in
                        let time = reduceMotion ? 0 : Float(context.date.timeIntervalSince(clock) * HeroCoverLook.breathing)
                        Rectangle()
                            .colorEffect(grid.dots(grid.values(time: time), pixel: Float(1 / max(displayScale, 1)), foot: false, dotSize: 0.3, glow: 0.3))
                    }
                } else {
                    Rectangle().fill(.white.opacity(0.35))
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

#if os(iOS)
/// The Glass skin on the iPhone and iPad, upright: the song's cover at the top of the screen over a blurred copy of itself,
/// and a thick glass slab over the lower part. The top of the slab is clear glass with the song, what is read and what comes
/// next; the bottom is a dark panel with the time in red, the bar, the controls, the system volume and the line being sung.
/// A tap on the slab ripples it like water, as a click does on the Mac.
struct MusicGlassPhone<Menu: View>: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    let menu: Menu
    /// Closes Now Playing where it covers the screen; nil in a sheet, which is swiped away.
    let close: (() -> Void)?
    @State private var cover: CGImage?
    /// The scene drawn from the cover for this screen (GlassPhoneScene).
    @State private var drawn: CGImage?
    @State private var look = LiquidGlassLook.unread(dark: false, lastInk: nil)
    @State private var ripples: [(point: CGPoint, start: Date)] = []
    @State private var showsQueue = false
    /// Where the lyrics start in the dark panel: the dots fade out above them, so the words stand on plain dark.
    @State private var lyricsTop = CGFloat.infinity
    @State private var system = MusicVolumeSlider.SystemSlider()
    @State private var level = Double(AVAudioSession.sharedInstance().outputVolume)
    @StoredSetting(LiquidGlass.lightTintKey) private var lightTint = 1.0
    @StoredSetting(LiquidGlass.darkTintKey) private var darkTint = 1.0
    @AppStorage(LiquidGlass.lastInkKey) private var lastInk = ""

    private static var radius: CGFloat { 34 }

    var body: some View {
        let music = store.music
        GeometryReader { outer in
            let insets = outer.safeAreaInsets
            GeometryReader { proxy in
                let canvas = proxy.size
                let card = Self.card(in: canvas, insets: insets)
                let tint = scheme == .dark ? darkTint : lightTint
                ZStack(alignment: .topLeading) {
                    scene(canvas).frame(width: canvas.width, height: canvas.height)
                    // Paused once the player closes, and while nothing ripples.
                    TimelineView(.animation(paused: ripples.isEmpty || !music.presentsPlayer)) { context in
                        let waves = live(at: context.date)
                        VStack(spacing: 0) {
                            songPane(music, roomy: card.height > 560).frame(height: card.height * 0.38)
                            controlPane(music)
                        }
                        .frame(width: card.width, height: card.height)
                        .liquidGlass(look, scene: scene(canvas), canvas: canvas, frame: card, radius: Self.radius, tint: tint,
                                     ripples: waves.flatMap { [Float($0.point.x), Float($0.point.y), Float($0.age)] })
                        .overlay { rings(waves).clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .circular)).allowsHitTesting(false) }
                    }
                    .frame(width: card.width, height: card.height)
                    // Alongside the buttons' own taps, so they still work.
                    .simultaneousGesture(SpatialTapGesture().onEnded { ripple(at: $0.location) })
                    .offset(x: card.minX, y: card.minY)
                    topBar.padding(.horizontal, 16).padding(.top, insets.top + 6)
                }
                .frame(width: canvas.width, height: canvas.height)
                .task(id: SceneKey(cover: cover.map(ObjectIdentifier.init), canvas: canvas)) {
                    guard let cover else { drawn = nil; return }
                    let scale = displayScale
                    let image = await Task.detached(priority: .userInitiated) { GlassPhoneScene.draw(cover, size: canvas, scale: scale) }.value
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.5)) { drawn = image }
                }
                .task(id: ReadKey(cover: drawn.map(ObjectIdentifier.init), canvas: canvas, dark: scheme == .dark, tint: tint)) {
                    read(canvas: canvas, card: card, tint: tint)
                }
            }
            .ignoresSafeArea()
        }
        // The system's volume, read and set through a hidden volume view, as the standard player's slider does.
        .background { MusicVolumeSlider.HiddenVolumeView(system: system).frame(width: 1, height: 1).opacity(0.01) }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume)) { level = Double($0) }
        // Black under the scene too, so the sheet's corners stay black on iOS 17, where the ground below
        // is not set (#6432, #6375).
        .background { Color.black.ignoresSafeArea() }
        .nowPlayingSheetGround { Color.black }
        .sheet(isPresented: $showsQueue) {
            // Inset as the standard player's Up Next.
            MusicUpNext()
                .padding(.horizontal, 28).padding(.top, 28)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
                .environment(store)
        }
        .onChange(of: store.music.presentsPlayer) { _, shown in if !shown { ripples.removeAll() } }
        .task(id: ripples.last?.start) {
            // Stop the clock once the last ripple has faded.
            try? await Task.sleep(for: .seconds(LiquidGlass.rippleLife + 0.1))
            let now = Date()
            ripples.removeAll { now.timeIntervalSince($0.start) >= LiquidGlass.rippleLife }
        }
        .task(id: music.track?.artwork) {
            await MusicSkinParts.fullCover(music.track, side: 1200) { image in withAnimation(.easeInOut(duration: 0.5)) { cover = image } }
        }
    }

    private func ripple(at point: CGPoint) {
        guard !reduceMotion, store.music.presentsPlayer else { return }
        let now = Date()
        ripples = Array(ripples.filter { now.timeIntervalSince($0.start) < LiquidGlass.rippleLife }.suffix(3)) + [(point: point, start: now)]
    }

    private func live(at date: Date) -> [(point: CGPoint, age: Double)] {
        ripples.map { ($0.point, date.timeIntervalSince($0.start)) }.filter { $0.age >= 0 && $0.age < LiquidGlass.rippleLife }
    }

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

    private struct SceneKey: Equatable {
        let cover: ObjectIdentifier?
        let canvas: CGSize
    }

    private struct ReadKey: Equatable {
        let cover: ObjectIdentifier?
        let canvas: CGSize
        let dark: Bool
        let tint: Double
    }

    /// The slab: the screen's width less a margin (at most 560 wide), down to just above the home indicator, as tall as
    /// leaves the top of the cover in view.
    static func card(in canvas: CGSize, insets: EdgeInsets) -> CGRect {
        let width = min(560, canvas.width - 24)
        let bottom = canvas.height - max(insets.bottom, 12) - 2
        let height = min(620, max(420, canvas.height - insets.top - 230))
        return CGRect(x: ((canvas.width - width) / 2).rounded(), y: (bottom - height).rounded(), width: width, height: height)
    }

    /// The scene, drawn the same way behind the slab and inside it: one picture (GlassPhoneScene), or a dark gradient before
    /// the cover arrives.
    @ViewBuilder private func scene(_ canvas: CGSize) -> some View {
        if let drawn {
            Image(decorative: drawn, scale: 1)
                .resizable()
                .frame(width: canvas.width, height: canvas.height)
        } else {
            LinearGradient(colors: [Color(white: 0.28), Color(white: 0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private func read(canvas: CGSize, card: CGRect, tint: Double) {
        let dark = scheme == .dark
        let current = LiquidGlassInk(rawValue: lastInk)
        let reading = drawn.flatMap { LiquidGlassSampler.read($0, canvas: canvas, surface: card) }
        let next = LiquidGlassLook.read(reading, dark: dark, current: dark ? nil : current, tint: tint)
        withAnimation(.smooth(duration: 0.45)) { look = next }
        if !dark { lastInk = next.tokens.ink.rawValue }
    }

    /// Close on the left, AirPlay on the right, over the cover.
    private var topBar: some View {
        HStack {
            if let close {
                Button(action: close) {
                    Image(systemName: "chevron.down").font(.system(size: 16, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .glassSurface(.regular, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Close"))
            }
            Spacer()
            GlassRoutePicker().frame(width: 40, height: 40).glassSurface(.regular, in: Circle())
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    // MARK: The clear glass

    private func songPane(_ music: MusicPlaybackSession, roomy: Bool) -> some View {
        let ink = look.tokens.ink
        let next = MusicSkinParts.upcoming(music).first
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("Now Playing")).textCase(.uppercase)
                    .font(.system(size: 11, weight: .semibold)).tracking(1.6)
                    .glassInk(ink, secondary: true)
                Spacer()
                menu.glassInk(ink).frame(width: 34, height: 34).contentShape(.rect).offset(y: -8)
            }
            MusicTrackLink(.album, track: music.track) {
                Text(music.track?.title ?? "")
                    .font(.system(size: 26, weight: .bold))
                    .lineLimit(roomy ? 2 : 1).minimumScaleFactor(0.7)
                    .glassInk(ink)
            }
            MusicTrackLink(.artist, track: music.track) { Text(music.track?.artistLine ?? "").lineLimit(1) }
                .font(.system(size: 16))
                .glassInk(ink, secondary: true)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 7) {
                if let failure = music.failure { infoRow("exclamationmark.triangle", failure, ink: ink) }
                else if music.phase == .resolving { infoRow("antenna.radiowaves.left.and.right", L10n.text("Finding the best channel…"), ink: ink) }
                else if let album = music.track?.album, !album.isEmpty, album != music.track?.title { infoRow("opticaldisc", ContentText.display(album), ink: ink) }
                if let format = MusicSkinParts.format(music) { infoRow("waveform", format, ink: ink) }
                if roomy, let credit = MusicSkinParts.credit(music) { infoRow("info.circle", credit, ink: ink) }
            }
            .padding(.top, 12)
            Spacer(minLength: 8)
            // What comes next; a tap shows all of Up Next.
            Button { showsQueue = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "list.bullet").font(.system(size: 13, weight: .semibold)).frame(width: 18).glassInk(ink, secondary: true)
                    Text(L10n.text("Up Next")).font(.system(size: 14, weight: .semibold)).glassInk(ink)
                    Text(next?.element.title ?? L10n.text("Nothing Up Next")).font(.system(size: 14)).lineLimit(1).glassInk(ink, secondary: true)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).glassInk(ink, secondary: true)
                }
                .frame(height: 30)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 12)
    }

    private func infoRow(_ symbol: String, _ text: String, ink: LiquidGlassInk) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 18).glassInk(ink, secondary: true)
            Text(text).font(.system(size: 14)).lineLimit(1).glassInk(ink)
        }
    }

    // MARK: The dark panel

    private func controlPane(_ music: MusicPlaybackSession) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                MusicGlassElapsedTime(size: 40)
                Spacer(minLength: 12)
                MusicLikeCurrentButton(size: 17, frame: 38, on: Self.red, off: .white.opacity(0.8)) { Circle().fill(.white.opacity(0.1)) }
            }
            MusicScrubber().padding(.top, 4)
            transport(music).padding(.top, 8)
            volume.padding(.top, 14)
            // The rest of the panel: the lyrics, fading out at the foot rather than cut.
            // Brighter than the Mac's, with a soft shade under the words: on a phone the dots sit right behind them.
            MusicSkinLyrics(lines: 4, before: 1, size: 15, currentSize: 18, lit: .white, dim: .white.opacity(0.68),
                            empty: L10n.text("No Lyrics"))
                .shadow(color: .black.opacity(0.7), radius: 4)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.paneSpace)).minY } action: { lyricsTop = $0 }
                .padding(.top, 16)
                // Only the room left: a long, wrapped or translated line never pushes the controls above it.
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.7), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        }
        .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 10)
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(.named(Self.paneSpace))
        .background {
            // Near-black, easing in from the clear glass above, with the loading animation's dots across it in the cover's
            // colours, down to just above the lyrics.
            let shape = UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: Self.radius, bottomTrailingRadius: Self.radius,
                                               topTrailingRadius: 0, style: .circular)
            ZStack {
                // A long ease, so over a light cover the clear glass never ends in a line.
                shape.fill(Color.black.opacity(0.93))
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.5), location: 0.16),
                                               .init(color: .black, location: 0.32)], startPoint: .top, endPoint: .bottom)
                    }
                GlassDotField(playing: music.isPlaying && music.presentsPlayer, cover: cover)
                    .opacity(0.45)
                    .mask {
                        GeometryReader { field in
                            // The field starts 60 points above the panel.
                            let height = max(1, field.size.height)
                            let gone = min(1, max(0.37, (lyricsTop + 60 - 6) / height))
                            let full = max(0.35, gone - 44 / height)
                            LinearGradient(stops: [.init(color: .clear, location: 0.12), .init(color: .black, location: 0.35),
                                                   .init(color: .black, location: full), .init(color: .clear, location: gone)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                    }
                    .clipShape(shape)
            }
            .padding(.top, -60)
            // Drawing only: it reaches 60 points up into the clear glass, over Up Next, and took its taps (#4969, #5055).
            .allowsHitTesting(false)
        }
    }

    static var red: Color { Color(red: 0.96, green: 0.26, blue: 0.19) }
    private static var paneSpace: String { "glassPhonePane" }

    private func transport(_ music: MusicPlaybackSession) -> some View {
        HStack(spacing: 0) {
            round(music.playOrder.symbol, label: music.playOrder.label, size: 15, on: music.playOrder != .inOrder, frame: 38) { music.cyclePlayOrder() }
                .disabled(!music.changesPlayOrder)
            Spacer(minLength: 0)
            round("backward.fill", label: "Previous", size: 24, frame: 50) { music.previous() }
            Spacer(minLength: 0)
            MusicSkinPlayButton(diameter: 64, fill: .white, ink: .black)
            Spacer(minLength: 0)
            round("forward.fill", label: "Next", size: 24, frame: 50) { music.next() }.disabled(!music.canAdvance)
            Spacer(minLength: 0)
            round("repeat", label: L10n.text(music.activeListRepeat ? "Repeat All" : "Repeat Off"), size: 15, on: music.activeListRepeat, frame: 38) { music.toggleListRepeat() }
                .disabled(!music.offersRepeat)
        }
    }

    private func round(_ symbol: String, label: String, size: CGFloat, on: Bool = false, frame: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: frame, height: frame)
                .background(Color.white.opacity(on ? 0.16 : 0), in: Circle())
                .contentShape(Circle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text(label))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The system volume, as the side buttons set it.
    private var volume: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
            Slider(value: Binding(get: { level }, set: { level = $0; system.set($0) }), in: 0...1)
                .accessibilityLabel(L10n.text("Volume"))
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
        }
    }
}

/// The iPhone's Glass scene as one picture: the cover blurred to fill the screen, and the cover itself across the top fading
/// into it. Drawn once per cover and screen size: the slab draws its scene again inside its lens, where a live blur and
/// mask on that copy didn't come through (the cover ended in a hard line over black).
enum GlassPhoneScene {
    nonisolated(unsafe) private static let context = CIContext(options: [.cacheIntermediates: false])

    nonisolated static func draw(_ cover: CGImage, size: CGSize, scale: CGFloat) -> CGImage? {
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard width > 0, height > 0,
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        // The copy, filling the screen, blurred and a little livelier.
        let source = CIImage(cgImage: cover)
        let fill = max(canvas.width / source.extent.width, canvas.height / source.extent.height)
        let scaled = source.transformed(by: CGAffineTransform(scaleX: fill, y: fill))
        let centred = scaled.transformed(by: CGAffineTransform(translationX: (canvas.width - scaled.extent.width) / 2 - scaled.extent.minX,
                                                               y: (canvas.height - scaled.extent.height) / 2 - scaled.extent.minY))
        let blurred = centred.clampedToExtent()
            .applyingGaussianBlur(sigma: 20 * scale)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.2])
            .cropped(to: canvas)
        if let back = context.createCGImage(blurred, from: canvas) { bitmap.draw(back, in: canvas) }
        // The cover across the top, as wide as the screen (CoreGraphics' y runs up), fading out over its lower 45%.
        let side = canvas.width
        let top = CGRect(x: 0, y: canvas.height - side, width: side, height: side)
        if let mask = fade(height: Int(side)) {
            let coverSize = CGSize(width: cover.width, height: cover.height)
            let cover_fill = max(side / coverSize.width, side / coverSize.height)
            let drawnSize = CGSize(width: coverSize.width * cover_fill, height: coverSize.height * cover_fill)
            bitmap.saveGState()
            bitmap.clip(to: top, mask: mask)
            bitmap.interpolationQuality = .high
            bitmap.draw(cover, in: CGRect(x: top.midX - drawnSize.width / 2, y: top.midY - drawnSize.height / 2,
                                          width: drawnSize.width, height: drawnSize.height))
            bitmap.restoreGState()
        }
        return bitmap.makeImage()
    }

    /// White (shown) down to 55%, easing to black (hidden) at the foot.
    private nonisolated static func fade(height: Int) -> CGImage? {
        guard height > 0,
              let gray = CGContext(data: nil, width: 1, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                                        colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 1), CGColor(gray: 0.5, alpha: 1), CGColor(gray: 0, alpha: 1)] as CFArray,
                                        locations: [0, 0.55, 0.78, 1])
        else { return nil }
        gray.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(height)), end: .zero, options: [])
        return gray.makeImage()
    }
}

/// The system's AirPlay button, white over the cover.
private struct GlassRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = UIColor(red: 0.96, green: 0.26, blue: 0.19, alpha: 1)
        view.prioritizesVideoDevices = false
        return view
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif

#if os(tvOS)
/// The Glass skin on Apple TV, behind AVKit's controls (which the remote works as everywhere): the cover fills the screen
/// and a thick glass slab floats over it, the song, what is read and Up Next on its clear left, the time in red, the bar
/// and the lyrics on its dark right. Nothing on it takes focus.
struct MusicGlassTV: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    /// The transport bar's Lyrics switch.
    let showsLyrics: Bool
    @State private var cover: CGImage?
    @State private var look = LiquidGlassLook.unread(dark: true, lastInk: nil)
    @State private var lyricsTop = CGFloat.infinity
    @StoredSetting(LiquidGlass.lightTintKey) private var lightTint = 1.0
    @StoredSetting(LiquidGlass.darkTintKey) private var darkTint = 1.0
    @AppStorage(LiquidGlass.lastInkKey) private var lastInk = ""

    private static var radius: CGFloat { 48 }
    private static var red: Color { Color(red: 0.96, green: 0.26, blue: 0.19) }
    private static var paneSpace: String { "glassTVPane" }

    var body: some View {
        let music = store.music
        GeometryReader { proxy in
            let canvas = proxy.size
            let card = Self.card(in: canvas)
            let tint = scheme == .dark ? darkTint : lightTint
            ZStack(alignment: .topLeading) {
                scene.frame(width: canvas.width, height: canvas.height)
                HStack(spacing: 0) {
                    songPane(music).frame(width: card.width * 0.5)
                    controlPane(music)
                }
                .frame(width: card.width, height: card.height)
                .liquidGlass(look, scene: scene, canvas: canvas, frame: card, radius: Self.radius, tint: tint)
                .offset(x: card.minX, y: card.minY)
            }
            .frame(width: canvas.width, height: canvas.height)
            .task(id: ReadKey(cover: cover.map(ObjectIdentifier.init), canvas: canvas, dark: scheme == .dark, tint: tint)) {
                read(canvas: canvas, card: card, tint: tint)
            }
        }
        .ignoresSafeArea()
        .task(id: music.track?.artwork) {
            if music.track?.artwork == nil { cover = nil }
            await MusicSkinParts.fullCover(music.track, side: 1600) { image in withAnimation(.easeInOut(duration: 0.5)) { cover = image } }
        }
    }

    private struct ReadKey: Equatable {
        let cover: ObjectIdentifier?
        let canvas: CGSize
        let dark: Bool
        let tint: Double
    }

    /// The slab, inside the title-safe area and a little high: AVKit's transport bar comes up from the foot.
    static func card(in canvas: CGSize) -> CGRect {
        let width = min(1560, canvas.width - 240)
        let height = min(800, canvas.height - 220)
        return CGRect(x: ((canvas.width - width) / 2).rounded(), y: ((canvas.height - height) / 2 - 20).rounded(), width: width, height: height)
    }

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

    private func read(canvas: CGSize, card: CGRect, tint: Double) {
        let dark = scheme == .dark
        let current = LiquidGlassInk(rawValue: lastInk)
        let reading = cover.flatMap { LiquidGlassSampler.read($0, canvas: canvas, surface: card) }
        let next = LiquidGlassLook.read(reading, dark: dark, current: dark ? nil : current, tint: tint)
        withAnimation(.smooth(duration: 0.45)) { look = next }
        if !dark { lastInk = next.tokens.ink.rawValue }
    }

    // MARK: The clear glass

    private func songPane(_ music: MusicPlaybackSession) -> some View {
        let ink = look.tokens.ink
        let upcoming = MusicSkinParts.upcoming(music)
        return VStack(alignment: .leading, spacing: 0) {
            Text(L10n.text("Now Playing")).textCase(.uppercase)
                .font(.system(size: 20, weight: .semibold)).tracking(2.4)
                .glassInk(ink, secondary: true)
            Text(music.track?.title ?? "")
                .font(.system(size: 56, weight: .bold))
                .lineLimit(2).minimumScaleFactor(0.7)
                .glassInk(ink)
                .padding(.top, 10)
            Text(music.track?.artistLine ?? "")
                .font(.system(size: 32))
                .lineLimit(1)
                .glassInk(ink, secondary: true)
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 14) {
                if let album = music.track?.album, !album.isEmpty, album != music.track?.title { infoRow("opticaldisc", ContentText.display(album), ink: ink) }
                if let format = MusicSkinParts.format(music) { infoRow("waveform", format, ink: ink) }
                if let failure = music.failure { infoRow("exclamationmark.triangle", failure, ink: ink) }
                else if music.phase == .resolving { infoRow("antenna.radiowaves.left.and.right", L10n.text("Finding the best channel…"), ink: ink) }
                if let credit = MusicSkinParts.credit(music) { infoRow("info.circle", credit, ink: ink) }
            }
            .padding(.top, 28)
            Text(L10n.text("Up Next"))
                .font(.system(size: 30, weight: .semibold))
                .glassInk(ink)
                .padding(.top, 36)
                .padding(.bottom, 8)
            if upcoming.isEmpty {
                Text(L10n.text("Nothing Up Next")).font(.system(size: 26)).glassInk(ink, secondary: true).padding(.top, 6)
                Spacer(minLength: 0)
            } else {
                // As many as fit, fading out at the slab's foot.
                VStack(spacing: 0) {
                    ForEach(upcoming.prefix(8), id: \.offset) { _, track in upNextRow(track, ink: ink) }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 60)
                    }
                }
            }
        }
        .padding(.horizontal, 60).padding(.top, 56).padding(.bottom, 36)
    }

    private func infoRow(_ symbol: String, _ text: String, ink: LiquidGlassInk) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: 24, weight: .medium)).frame(width: 30).glassInk(ink, secondary: true)
            Text(text).font(.system(size: 26)).lineLimit(1).glassInk(ink)
        }
    }

    private func upNextRow(_ track: MusicTrack, ink: LiquidGlassInk) -> some View {
        HStack(spacing: 16) {
            Image(systemName: "music.note").font(.system(size: 22, weight: .medium)).frame(width: 30).glassInk(ink, secondary: true)
            Text(track.displayTitle).font(.system(size: 26, weight: .medium)).lineLimit(1).glassInk(ink)
            Spacer(minLength: 12)
            if let duration = track.duration {
                Text(MusicTime.text(duration)).font(.system(size: 24)).monospacedDigit().glassInk(ink, secondary: true)
            }
        }
        .frame(height: 62)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ink.secondary.color).opacity(0.22).frame(height: 1)
        }
    }

    // MARK: The dark panel

    private func controlPane(_ music: MusicPlaybackSession) -> some View {
        let elapsed = music.seekingTo ?? music.position
        let total = music.duration ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            Text(MusicTime.text(elapsed))
                .font(.system(size: 96, weight: .bold)).monospacedDigit()
                .foregroundStyle(Self.red)
                .contentTransition(.numericText())
            // The bar as the song goes; AVKit's own takes the remote.
            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white).frame(width: bar.size.width * MusicSkinParts.fraction(music))
                }
            }
            .frame(height: 10)
            .padding(.top, 18)
            HStack {
                Text(MusicTime.text(elapsed))
                Spacer()
                Text("-" + MusicTime.text(max(0, total - elapsed)))
            }
            .font(.system(size: 22, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.6))
            .padding(.top, 10)
            if showsLyrics {
                MusicSkinLyrics(lines: 5, before: 1, size: 28, currentSize: 36, lit: .white, dim: .white.opacity(0.66),
                                empty: L10n.text("No Lyrics"))
                    .shadow(color: .black.opacity(0.7), radius: 6)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.paneSpace)).minY } action: { lyricsTop = $0 }
                    .padding(.top, 40)
                    .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                    .clipped()
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.72), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 60).padding(.top, 60).padding(.bottom, 40)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(.named(Self.paneSpace))
        .background {
            // Near-black, easing in from the clear glass, with the loading animation's dots in the cover's colours down to
            // just above the lyrics.
            let shape = UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0, bottomTrailingRadius: Self.radius,
                                               topTrailingRadius: Self.radius, style: .circular)
            ZStack {
                shape.fill(Color.black.opacity(0.93))
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2)], startPoint: .leading, endPoint: .trailing)
                    }
                GlassDotField(playing: music.isPlaying && music.presentsPlayer, cover: cover, pitch: 16, noiseScale: 160)
                    .opacity(0.45)
                    .mask {
                        GeometryReader { field in
                            let height = max(1, field.size.height)
                            let gone = min(1, max(0.05, (lyricsTop - 10) / height))
                            let full = max(0, gone - 60 / height)
                            LinearGradient(stops: [.init(color: .black, location: full), .init(color: .clear, location: gone)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                    }
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0.08), .init(color: .black, location: 0.4)], startPoint: .leading, endPoint: .trailing)
                    }
                    .clipShape(shape)
            }
            .padding(.leading, -60)
        }
    }
}
#endif
