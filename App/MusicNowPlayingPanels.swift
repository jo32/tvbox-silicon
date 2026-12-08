#if !os(tvOS)
import SwiftUI
import TVCore

/// Lyrics on the Now Playing screen, as Music shows them: large and bold, the line being sung
/// bright and held a third of the way down, the rest faded. Tapping a line plays from it. Without
/// lyrics the panel says so in the same space, so nothing around it moves.
struct MusicNowPlayingLyrics: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MusicLyricsStyle.fontSizeKey) private var fontScale = MusicLyricsStyle.standardScale
    @State private var scrolled: Int?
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
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: spacing) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                        let faded = lyrics.synced && index != music.currentLyric
                        let wordTimed = lyrics.synced && line.words?.isEmpty == false
                        VStack(alignment: .leading, spacing: 4) {
                            MusicLyricText(line: line, fontSize: size, active: !faded, synced: lyrics.synced, color: .white, music: music)
                            if showsTranslation, let translation = line.translation {
                                Text(translation).font(.system(size: translationSize, weight: .semibold))
                                    .foregroundStyle(.white.opacity(faded ? 0.32 : 1))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .scaleEffect(wordTimed && faded && !reduceMotion ? 0.97 : 1, anchor: .leading)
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
            EmptyResults(symbol: "quote.bubble", title: L10n.text("No Lyrics"), message: L10n.text("None of the catalogs has lyrics for this song."), fills: true)
        }
    }
}

/// The songs after this one in what is playing; tapping one plays it. A book's chapters open as the book's
/// contents instead — the whole queue, the chapters already heard included, so a listener can turn back to one (#5448).
struct MusicUpNext: View {
    @Environment(Store.self) private var store

    var body: some View {
        let music = store.music
        let queue = music.queue
        let isBook = music.isAudiobook
        let upcoming = queue.map { queue in
            Array(queue.tracks.enumerated()).filter { isBook ? true : $0.offset > queue.index }
        } ?? []
        VStack(alignment: .leading, spacing: 0) {
            header(music, isBook: isBook, upcoming: upcoming.count, total: queue?.tracks.count ?? 0)
            if upcoming.isEmpty {
                EmptyResults(symbol: "list.bullet", title: L10n.text(isBook ? "No Chapters" : "Nothing Up Next"),
                             message: L10n.text(isBook ? "Play a book, and its chapters play here." : "Play a song from search results, an album or a playlist, and the songs after it play next."), fills: true)
            } else {
                list(upcoming, music: music, isBook: isBook, current: queue?.index)
            }
        }
    }

    /// "Up Next" with its count and Shuffle and Repeat beside it, as in Music (#1281). Repeat One applies even to a single song;
    /// an audiobook's chapters don't repeat (#3907).
    private func header(_ music: MusicPlaybackSession, isBook: Bool, upcoming: Int, total: Int) -> some View {
    HStack(spacing: 10) {
        Text(L10n.text(isBook ? "Chapters" : "Up Next")).font(.headline)
        // How many songs are still to come, so a long queue reads at a glance (#1898); a book counts all of its chapters.
        let count = isBook ? total : upcoming
        if count > 0 { Text("\(count)").font(.headline).monospacedDigit().foregroundStyle(.secondary) }
        Spacer()
        mode("shuffle", label: L10n.text("Shuffle"), on: music.shuffled) { music.toggleShuffle() }
            .disabled((music.queue?.tracks.count ?? 0) < 2)
        mode(music.activeRepeat.symbol, label: music.activeRepeat.label, on: music.activeRepeat != .off) { music.cycleRepeat() }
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

private func list(_ upcoming: [(offset: Int, element: MusicTrack)], music: MusicPlaybackSession, isBook: Bool, current: Int?) -> some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(upcoming, id: \.offset) { index, track in
                    let here = index == current
                    Button { if !here { music.jump(to: index) } } label: {
                        HStack(spacing: 12) {
                            MusicArtwork(url: track.artwork, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title).font(.body.weight(.medium)).lineLimit(1)
                                Text(track.artistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if let duration = track.duration {
                                Text(MusicTime.text(duration)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                            }
                            // The chapter playing now, so a long book reads at a glance.
                            if here { Image(systemName: "play.circle.fill").font(.subheadline).foregroundStyle(.tint) }
                        }
                        .padding(.vertical, 6)
                        .contentShape(.rect)
                        .opacity(here ? 0.55 : 1)
                    }
                    .buttonStyle(.plain)
                    // Long-press (right-click on the Mac) takes a song that plays later back out of the queue (#3329);
                    // a book's chapters are the book, not a queue to trim.
                    if !isBook {
                        .contextMenu {
                            Button(role: .destructive) {
                                music.removeFromUpNext(at: index)
                            } label: {
                                Label(L10n.text("Remove"), systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 12)
        }
    }
}
#endif
