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
                    PosterImage(url: shown, symbol: symbol, pixels: side, trimsBorders: true).id(shown).transition(.opacity)
                } else {
                    PosterImage(url: shown, symbol: symbol, pixels: side, trimsBorders: true)
                }
            }
            .animation(fades ? .easeInOut(duration: 0.35) : nil, value: shown)
            .frame(width: size, height: size)
            .posterClip(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .zoomCover(cornerRadius: corner)
    }

    private var corner: CGFloat { cornerRadius ?? size.map { max(4, $0 * 0.12) } ?? 12 }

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
    /// In a reader the strip stays a strip: Now Playing is presented from the root, under the
    /// reader's own cover, so a tap there must not ask for it (#3465).
    var opensPlayer = true
    /// How far the cover and title follow a sideways swipe, which changes the song.
    @State private var swipe: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var detailsID = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @GestureState private var touching = false
    @State private var dragOrigin: DragOrigin?
    @State private var dragInvalidated = false
    @State private var motion: SwipeMotion?
    /// The song the strip still shows while it leaves.
    @State private var lastTrack: MusicTrack?

    private struct DragOrigin {
        let queue: MusicQueue
        let profile: String
    }

    /// Keep a value snapshot of the departing label while the next song actually starts. The animation never
    /// schedules a playback command; its completions may only change this view, and only for the same motion.
    private struct SongLabel {
        let track: MusicTrack
        let failure: String?
    }

    private struct SwipeMotion {
        let id = UUID()
        let queue: MusicQueue
        let profile: String
        let exit: CGFloat
        var outgoing: SongLabel?
    }

    var body: some View {
        let music = store.music
        HStack(spacing: inline ? 10 : 12) {
            ZStack {
                let outgoing = motion?.outgoing
                songLabel(track: outgoing?.track ?? music.track ?? lastTrack, failure: outgoing != nil ? outgoing?.failure : music.failure,
                          notice: outgoing != nil ? nil : music.notice)
                    .offset(x: swipe)
                    .opacity(swipe == 0 ? 1 : max(0, 1 - abs(swipe) / max(contentWidth, 120)))
                    .accessibilityHidden(outgoing != nil)
                    .id(detailsID)
                    .transition(.asymmetric(insertion: .offset(x: -(motion?.exit ?? 0)).combined(with: .opacity),
                                            removal: .identity))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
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
                    button("xmark", label: "Stop") { music.stopFromBar() }.font(.body).foregroundStyle(.secondary)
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
        .modifier(NowPlayingZoomSource(active: opensPlayer))
        .onTapGesture { if opensPlayer { music.presentsPlayer = true } }
        // A swipe across the strip changes the song, as in Music (#1569): left for the next, right for the one before.
        // The × and the menu close it.
        .simultaneousGesture(DragGesture(minimumDistance: 16)
            .updating($touching) { _, touching, _ in touching = true }
            .onChanged { drag in
                guard motion == nil else { dragInvalidated = true; return }
                guard !dragInvalidated else { return }
                if dragOrigin == nil, let queue = music.queue { dragOrigin = DragOrigin(queue: queue, profile: store.profile.id) }
                guard let origin = dragOrigin, origin.queue == music.queue, origin.profile == store.profile.id else { return }
                if reduceMotion || voiceOver { return }
                swipe = CGFloat(MusicSwipeTransition.dragOffset(dx: Double(drag.translation.width),
                    dy: Double(drag.translation.height), canNext: music.canAdvance, hasPrevious: origin.queue.hasPrevious))
            }
            .onEnded { drag in
                let origin = dragOrigin
                let valid = !dragInvalidated
                dragOrigin = nil; dragInvalidated = false
                guard motion == nil else { return }
                guard valid, let origin, origin.queue == music.queue, origin.profile == store.profile.id,
                      let track = origin.queue.current,
                      let direction = MusicSwipeTransition.direction(dx: Double(drag.translation.width),
                          dy: Double(drag.translation.height), canNext: music.canAdvance, hasPrevious: origin.queue.hasPrevious)
                else { returnSwipe(); return }
                let old = SongLabel(track: track, failure: music.failure)
                // Keep the existing swipe semantics: Next can repeat the list; Previous on a swipe goes back
                // exactly one item, not the transport button's restart/wrap behavior. Update the queue now.
                switch direction {
                case .next: music.next()
                case .previous: music.jump(to: origin.queue.index - 1)
                }
                guard let queue = music.queue, queue.index != origin.queue.index,
                      !reduceMotion, !voiceOver, contentWidth > 0 else { returnSwipe(); return }
                slide(from: old, to: queue, direction: direction)
            })
        .onChange(of: touching) { _, active in
            if !active {
                dragOrigin = nil; dragInvalidated = false
                if motion == nil, swipe != 0 { returnSwipe() }
            }
        }
        .onChange(of: music.queue) { _, queue in
            if let motion, motion.queue != queue { cancelSwipe() }
            if let origin = dragOrigin, origin.queue != queue { cancelSwipe() }
        }
        .onChange(of: music.track, initial: true) { _, track in if let track { lastTrack = track } }
        .onChange(of: store.profile.id) { _, _ in cancelSwipe() }
        .onChange(of: inline) { _, _ in cancelSwipe() }
        .onChange(of: reduceMotion) { _, _ in cancelSwipe() }
        .onChange(of: voiceOver) { _, _ in cancelSwipe() }
        .onDisappear { cancelSwipe() }
        // A preview of its own: lifted for the menu, the strip left its glass behind (the system draws that around the
        // tab bar's accessory), and its cover and title floated over the list, apart from an empty capsule (#7514).
        .contextMenu {
            Button(role: .destructive) { music.stopFromBar() } label: { Label(L10n.text("Stop"), menuIcon: "xmark") }
        } preview: {
            HStack(spacing: 12) {
                MusicArtwork(url: music.track?.artwork, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(music.track?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(music.track?.artistLine ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(width: 220, alignment: .leading)
            }
            .padding(12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityActions {
            if opensPlayer { Button(L10n.text("Now Playing")) { music.presentsPlayer = true } }
        }
        .accessibilityAction(named: L10n.text("Stop")) { music.stop() }
        .accessibilityAction(named: L10n.text("Next")) { music.next() }
        .accessibilityAction(named: L10n.text("Previous")) { music.previous() }
        #if DEBUG
        // `-qaNowPlaying artwork|lyrics|queue` opens Now Playing on that panel, for screenshots.
        .task { if UserDefaults.standard.string(forKey: "qaNowPlaying") != nil { music.presentsPlayer = true } }
        #endif
    }

    private func songLabel(track: MusicTrack?, failure: String?, notice: String?) -> some View {
        HStack(spacing: inline ? 10 : 12) {
            let cover = MusicArtwork(url: track?.artwork, size: inline ? 28 : 34, fades: true)
            // The cover that flies to and from Continue Playing is the page's own strip's, not a reader's.
            if opensPlayer { cover.musicCoverPlace(.bar) } else { cover }
            VStack(alignment: .leading, spacing: 1) {
                Text(track?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                if let failure {
                    Text(failure).font(.caption).foregroundStyle(Brand.amber).lineLimit(1)
                } else if let notice, !inline {
                    // A tap's confirmation while the song plays on (#10479): in the artist's place for
                    // its few seconds, as the Mac's player bar shows it. The inline strip has no second line.
                    Text(notice).font(.caption).foregroundStyle(Brand.amber).lineLimit(1)
                } else if !inline {
                    Text(track?.artistLine ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func returnSwipe() {
        withAnimation(reduceMotion || voiceOver ? nil : .spring(duration: 0.3)) { swipe = 0 }
    }

    private func slide(from old: SongLabel, to queue: MusicQueue, direction: MusicSwipeTransition.Direction) {
        let exit = CGFloat(direction.exitOffset(width: Double(contentWidth), drag: Double(swipe)))
        let current = SwipeMotion(queue: queue, profile: store.profile.id, exit: exit, outgoing: old)
        motion = current
        withAnimation(.easeOut(duration: 0.18)) { swipe = exit } completion: {
            guard motion?.id == current.id, store.music.queue == current.queue, store.profile.id == current.profile else { return }
            // The old label is now outside the clip. Insert a fresh label from the opposite edge, not a
            // new song traveling back from the old song's dragged position (#2117).
            withAnimation(.easeOut(duration: 0.24)) {
                motion?.outgoing = nil
                detailsID = UUID()
                swipe = 0
            } completion: {
                guard motion?.id == current.id else { return }
                motion = nil
            }
        }
    }

    private func cancelSwipe() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            motion = nil
            swipe = 0
            detailsID = UUID()
            dragOrigin = nil
            dragInvalidated = touching
        }
    }

    private func button(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 36, height: 36).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text(label))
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
                    // `Color.primary` takes the scheme; `.primary` is a level of the style the system hands the accessory.
                    .foregroundStyle(Color.primary)
                    // A page that paints itself dark in light mode: the tab bar's glass turned white there, and the song
                    // stayed black (#10121).
                    .environment(\.colorScheme, FloatingBarLook.shared.page ?? colorScheme)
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
    @Environment(Store.self) private var store
    @State private var strip = ListeningStrip.music
    var body: some View {
        Group {
            if strip == .book { NovelListeningBar(inline: placement == .inline) } else { MusicMiniPlayer(inline: placement == .inline) }
        }
            // Kept while the slot closes, so the strip that leaves is the one that was there.
            .onChange(of: ListeningStrip.shown(store), initial: true) { _, now in if let now { strip = now } }
            #if DEBUG
            .onChange(of: placement == .inline, initial: true) { _, inline in QAFrameGaps.note(inline ? "placement inline" : "placement expanded") }
            #endif
    }
}
#endif
