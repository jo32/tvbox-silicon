import SwiftUI
import TVCore

/// A cover, always square with the same rounding for its size, however the image is shaped:
/// rows, the mini player and the Now Playing screen all draw covers through this.
struct MusicArtwork: View {
    let url: URL?
    var size: CGFloat?
    var symbol = "music.note"
    /// For a cover without a fixed size that grows and shrinks in place; 12 pt otherwise.
    var cornerRadius: CGFloat?
    /// The next song's cover fades in over this one, as in Music, rather than cutting to it.
    var fades = false
    @Environment(\.displayScale) private var displayScale
    var body: some View {
        // Covers arrive 300 pixels on a side, which is soft once drawn large: ask the CDN for the
        // side this view actually shows (#3184, #3173), and decode it that large. Covers without a
        // fixed size are the Now Playing poster, about 1200 pixels on a phone; the URL is the same in
        // both its states, so the cover keeps its image while it moves.
        let side = Self.side(size.map { $0 * displayScale })
        let shown = MusicCovers.upscaled(url, side: Int(size.map { $0 * displayScale } ?? CGFloat(side))) ?? url
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if fades {
                    PosterImage(url: shown, symbol: symbol, pixels: side).id(shown).transition(.opacity)
                } else {
                    PosterImage(url: shown, symbol: symbol, pixels: side)
                }
            }
            .animation(fades ? .easeInOut(duration: 0.35) : nil, value: shown)
            .frame(width: size, height: size)
            .posterClip(RoundedRectangle(cornerRadius: cornerRadius ?? size.map { max(4, $0 * 0.12) } ?? 12, style: .continuous))
    }

    /// The side a cover `pixels` across is decoded at: posters' 720, or 1200 for one drawn larger. Two steps, so a
    /// cover that grows with its window isn't decoded again at every size.
    static func side(_ pixels: CGFloat?) -> Int { (pixels ?? 1200) <= 720 ? 720 : 1200 }
}

#if os(iOS)
/// The player as a strip above the tab bar, as in Music: cover, title and artist, play and next.
/// It is always the same height; the lyrics and everything else are on the Now Playing screen,
/// which a tap opens. `inline` is the narrower form beside a minimized tab bar.
struct MusicMiniPlayer: View {
    @Environment(Store.self) private var store
    var inline = false
    /// How far the cover and title follow a sideways swipe, which changes the song.
    @State private var swipe: CGFloat = 0

    var body: some View {
        let music = store.music
        HStack(spacing: inline ? 10 : 12) {
            HStack(spacing: inline ? 10 : 12) {
                MusicArtwork(url: music.track?.artwork, size: inline ? 28 : 34, fades: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(music.track?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                    if let failure = music.failure {
                        Text(failure).font(.caption).foregroundStyle(Brand.amber).lineLimit(1)
                    } else if !inline {
                        Text(music.track?.artistLine ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .offset(x: swipe)
            .opacity(1 - min(abs(swipe) / 120, 0.7))
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            Group {
                if music.failure != nil {
                    button("arrow.clockwise", label: "Retry") { music.retry() }
                } else if music.busy && !music.isPlaying {
                    ProgressView().frame(width: 36, height: 36)
                } else {
                    button(music.isPlaying ? "pause.fill" : "play.fill", label: music.isPlaying ? "Pause" : "Play") { music.toggle() }
                        .contentTransition(.symbolEffect(.replace))
                }
                if !inline {
                    button("forward.fill", label: "Next") { music.next() }.disabled(!music.canAdvance)
                    // Closes the strip without opening Now Playing first; Continue Playing keeps the song.
                    button("xmark", label: "Stop") { music.stop() }.font(.body).foregroundStyle(.secondary)
                }
            }
            .font(.title3)
        }
        // Beside the minimized tab bar the strip is a 48 pt capsule: 14 pt in, the cover sits clear of the round
        // end, as far from the end as from the top and bottom. At 6 pt it was pressed into the curve (#858), at 10
        // pt still too close for some artwork (#2305).
        .padding(.leading, 14).padding(.trailing, inline ? 4 : 8)
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
        .modifier(NowPlayingZoomSource())
        .onTapGesture { music.presentsPlayer = true }
        // A swipe across the strip changes the song, as in Music (#1569): left for the next, right for the one before.
        // The × and the menu close it.
        .simultaneousGesture(DragGesture(minimumDistance: 16)
            .onChanged { drag in
                let width = drag.translation.width
                guard abs(width) > abs(drag.translation.height) else { return }
                // Past the last song (or before the first) it only gives a little.
                let moves = width < 0 ? music.canAdvance : music.queue?.hasPrevious == true
                swipe = moves ? width : width / 4
            }
            .onEnded { drag in
                let width = drag.translation.width
                if abs(width) > 60, abs(width) > abs(drag.translation.height) * 2 {
                    if width < 0 { if music.canAdvance { music.next() } }
                    else if let index = music.queue?.index, index > 0 { music.jump(to: index - 1) }
                }
                withAnimation(.spring(duration: 0.3)) { swipe = 0 }
            })
        .contextMenu {
            Button(role: .destructive) { music.stop() } label: { Label(L10n.text("Stop"), systemImage: "xmark") }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: L10n.text("Now Playing")) { music.presentsPlayer = true }
        .accessibilityAction(named: L10n.text("Stop")) { music.stop() }
        .accessibilityAction(named: L10n.text("Next")) { music.next() }
        .accessibilityAction(named: L10n.text("Previous")) { music.previous() }
        #if DEBUG
        // `-qaNowPlaying artwork|lyrics|queue` opens Now Playing on that panel, for screenshots.
        .task { if UserDefaults.standard.string(forKey: "qaNowPlaying") != nil { music.presentsPlayer = true } }
        #endif
    }

    private func button(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 36, height: 36).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text(label))
    }
}

/// The mini player inside a full-screen reader (novel, manga): the reader is a full-screen cover,
/// so the tab bar's accessory and the pages' inset are both behind it and the music had no controls
/// until the reader closed. It floats at the bottom as on other pages, rising above the reader's
/// own bottom chrome while that shows (`clearance`), and hides with the chrome, so reading itself
/// is never covered: a tap brings the controls and the music strip up together.
struct ReaderMusicStrip: View {
    @Environment(Store.self) private var store
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// How far above the bottom the reader's chrome reaches while it shows.
    var clearance: CGFloat
    var chromeShown: Bool
    var body: some View {
        if chromeShown, store.music.showsStrip(videoPlaying: store.playing != nil) {
            Group {
                if sizeClass == .compact {
                    MusicMiniPlayer().frame(height: 56)
                        .glassSurface(.regular.interactive(), in: Capsule())
                } else {
                    MusicNowPlaying()
                }
            }
            .padding(.horizontal, Layout.gutter)
            .padding(.bottom, clearance)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .transition(.opacity)
        }
    }
}

/// The tab bar's accessory slot (iOS 26.1): the system floats the mini player above the bar and
/// tucks it in beside the bar when scrolling minimizes it, with its own animation. Before 26.1
/// there is no way to hide the slot, so pages show the strip themselves (`musicPlayerInset`).
extension View {
    @ViewBuilder func musicAccessory(enabled: Bool) -> some View {
        modifier(MusicAccessoryModifier(enabled: enabled))
    }
}

/// Make the accessory content follow the app's resolved color scheme (#5883), captured where
/// this modifier is applied rather than read inside the system-hosted accessory.
private struct MusicAccessoryModifier: ViewModifier {
    let enabled: Bool
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: enabled) {
                MusicAccessoryContent()
                    .environment(\.colorScheme, colorScheme)
                    .foregroundStyle(.primary)
            }
        } else {
            content
        }
    }
}

enum MusicAccessory {
    /// The system's accessory holds the mini player: iOS 26.1 on a phone.
    static func used(compact: Bool) -> Bool {
        if #available(iOS 26.1, *) { return compact }
        return false
    }
}

@available(iOS 26.1, *)
private struct MusicAccessoryContent: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    var body: some View {
        MusicMiniPlayer(inline: placement == .inline)
            #if DEBUG
            .onChange(of: placement == .inline, initial: true) { _, inline in QAFrameGaps.note(inline ? "placement inline" : "placement expanded") }
            #endif
    }
}
#endif
