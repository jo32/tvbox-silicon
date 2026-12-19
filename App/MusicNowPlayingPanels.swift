#if !os(tvOS)
import SwiftUI
import TVCore

/// Lyrics on the Now Playing screen, as Music shows them: large and bold, the line being sung
/// bright and held a third of the way down, the rest faded. Tapping a line plays from it. Without
/// lyrics the panel says so in the same space, so nothing around it moves.
struct MusicNowPlayingLyrics: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var fontScale: CGFloat { MusicLyricsLook.shared.scale }
    @State private var scrolled: Int?
    /// The panel's height, for the room under the last line (below).
    @State private var panelHeight: CGFloat = 0
    var showsTranslation = true
    #if os(macOS)
    // A window's worth of room: larger lines.
    private var size: CGFloat { CGFloat(32 * fontScale) }
    private var translationSize: CGFloat { CGFloat(18 * fontScale) }
    private let spacing: CGFloat = 30
    #else
    private var size: CGFloat { CGFloat(28 * fontScale) }
    private var translationSize: CGFloat { CGFloat(17 * fontScale) }
    private let spacing: CGFloat = 24
    #endif

    var body: some View {
        let music = store.music
        if let lyrics = music.lyrics {
            let activeIndices = music.currentLyricIndices
            let primaryAgent = MusicLyricAlignment.primaryAgent(in: lyrics)
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: spacing * max(1, fontScale) * MusicLyricsLook.shared.lineSpacing) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                        let faded = lyrics.synced && !activeIndices.contains(index)
                        let wordTimed = lyrics.synced && line.words?.isEmpty == false
                        let alignment = MusicLyricAlignment.shown(for: line, primaryAgent: primaryAgent)
                        MusicLyricRow(line: line, fontSize: size, auxiliarySize: translationSize, active: !faded,
                                      synced: lyrics.synced, color: .white, music: music,
                                      alignment: alignment, showsTranslation: showsTranslation,
                                      translationOpacity: (1, 0.32), followsPlayer: true)
                        .scaleEffect(wordTimed && faded && !reduceMotion ? 0.97 : 1, anchor: alignment.anchor)
                        .animation(reduceMotion ? nil : (wordTimed ? .spring(response: 0.55, dampingFraction: 0.86) : .easeOut(duration: 0.3)), value: faded)
                        .contentShape(.rect)
                        .onTapGesture { if lyrics.synced { music.seek(toLyric: line) } }
                        .id(index)
                    }
                    Text(L10n.text("Lyrics from %@", lyrics.sourceName ?? lyrics.platform.name)).font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                }
                .scrollTargetLayout()
                .padding(.vertical, 28)
            }
            .scrollPosition(id: $scrolled, anchor: UnitPoint(x: 0.5, y: 0.3))
            // Room under the last line, so it (and its translation under it) can scroll up to the
            // anchor instead of stopping at the panel's foot, cut by the fade (#6581). At a large
            // text size the fixed 28 pt left the last lines unreachable there (#6737).
            .contentMargins(.bottom, panelHeight * 0.7, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
            // The lines fade in and out at the panel's edges instead of being cut.
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.07),
                                         .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            // Once the lines are laid out: set as the panel appeared, the position was dropped, and
            // reopening the player left the lyrics at the top until the next line.
            .task { try? await Task.sleep(for: .milliseconds(60)); scrolled = music.currentLyric }
            .onChange(of: music.currentLyric) { _, index in
                guard let index else { return }
                let wordTimed = lyrics.lines.indices.contains(index) && lyrics.lines[index].words?.isEmpty == false
                withAnimation(reduceMotion ? nil : (wordTimed ? .spring(response: 0.65, dampingFraction: 0.9) : .smooth(duration: 0.5))) { scrolled = index }
            }
        } else if music.lyricsLoading || music.busy {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            if music.lyricsInstrumental {
                // A song with no words says so, rather than that its lyrics weren't found (#7417).
                EmptyResults(symbol: "music.note", title: L10n.text("Instrumental Music"), message: L10n.text("This song has no vocals, so there are no lyrics."), fills: true)
            } else {
                EmptyResults(symbol: "quote.bubble", title: L10n.text("No Lyrics"), message: L10n.text("None of the catalogs has lyrics for this song."), fills: true)
            }
        }
    }
}

/// The songs after this one in what is playing; tapping one plays it. A listening source's queue is a book's
/// chapters, so its panel shows the chapters already heard too — they could only be scrolled down to, never
/// back up to (#5448). Songs keep the "what plays next" list.
struct MusicUpNext: View {
    @Environment(Store.self) private var store

    var body: some View {
        let music = store.music
        let queue = music.queue
        let upcoming = queue.map { queue in Array(queue.tracks.enumerated()).filter { $0.offset > queue.index } } ?? []
        let rows = music.offersSpeed ? (queue.map { Array($0.tracks.enumerated()) } ?? []) : upcoming
        VStack(alignment: .leading, spacing: 0) {
            header(music, upcoming: upcoming.count)
            if rows.isEmpty {
                EmptyResults(symbol: "list.bullet", title: L10n.text("Nothing Up Next"),
                             message: L10n.text("Play a song from search results, an album or a playlist, and the songs after it play next."), fills: true)
            } else {
                list(rows, music: music)
            }
        }
    }

    /// "Up Next" with its count and Shuffle and Repeat beside it, as in Music (#1281). Repeat One applies even to a single song;
    /// an audiobook's chapters don't repeat (#3907).
    private func header(_ music: MusicPlaybackSession, upcoming: Int) -> some View {
    HStack(spacing: 10) {
        Text(L10n.text("Up Next")).font(.headline)
        // How many songs are still to come, so a long queue reads at a glance (#1898).
        if upcoming > 0 { Text("\(upcoming)").font(.headline).monospacedDigit().foregroundStyle(.secondary) }
        Spacer()
        mode(music.playOrder.symbol, label: music.playOrder.label, on: music.playOrder != .inOrder) { music.cyclePlayOrder() }
            .disabled(!music.changesPlayOrder)
        mode("repeat", label: L10n.text(music.activeListRepeat ? "Repeat All" : "Repeat Off"), on: music.activeListRepeat) { music.toggleListRepeat() }
            .disabled(!music.offersRepeat)
    }
    .padding(.top, 12).padding(.bottom, 6)
}

private func mode(_ symbol: String, label: String, on: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(on ? Color.black : Color.white)
            .frame(width: 46, height: 30)
            .background(Capsule().fill(on ? Color.white.opacity(0.9) : Color.white.opacity(0.14)))
            .contentShape(.capsule)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .accessibilityAddTraits(on ? .isSelected : [])
}

private func list(_ rows: [(offset: Int, element: MusicTrack)], music: MusicPlaybackSession) -> some View {
        ScrollViewReader { proxy in
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(rows, id: \.offset) { index, track in
                    let current = index == music.queue?.index
                    let heard = index < (music.queue?.index ?? 0)
                    Button { music.jump(to: index) } label: {
                        HStack(spacing: 12) {
                            MusicArtwork(url: track.artwork, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.displayTitle).font(.body.weight(.medium)).lineLimit(1)
                                Text(track.displayArtistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if current {
                                Image(systemName: "speaker.wave.2.fill").font(.subheadline).foregroundStyle(.secondary)
                            }
                            if let duration = track.duration {
                                Text(MusicTime.text(duration)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                        .contentShape(.rect)
                        .opacity(heard ? 0.55 : 1)
                    }
                    .buttonStyle(.plain)
                    .id(index)
                    // Long-press (right-click on the Mac) takes a song that plays later back out of the queue (#3329);
                    // a chapter already heard, or playing, is not the queue's to drop.
                    .contextMenu {
                        if index > (music.queue?.index ?? -1) {
                            Button(role: .destructive) {
                                music.removeFromUpNext(at: index)
                            } label: {
                                Label(L10n.text("Remove"), menuIcon: "trash")
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 12)
        }
        // A song chosen further down drops the ones before it from the list, but the scroll stayed where it was:
        // past the end of what was left, so the list looked empty until dragged (#7858). Back to its top.
        .onChange(of: music.queue?.index) { _, index in
            guard !music.offersSpeed, let index else { return }
            proxy.scrollTo(index + 1, anchor: .top)
        }
        // Open on the chapter playing, the heard ones above it: set as the panel appeared, the scroll was
        // dropped before the rows were laid out, as with the lyrics.
        .task {
            guard music.offersSpeed, let index = music.queue?.index, index > 0 else { return }
            try? await Task.sleep(for: .milliseconds(60))
            proxy.scrollTo(index, anchor: .center)
        }
        }
    }
}
#endif
