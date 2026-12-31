import SwiftUI
import TVCore

// A book read aloud after its reader was closed (#10124): the bar that pauses it, stops it and opens the book again. It
// takes the music strip's place, since one of the two sounds at a time.

/// What the strip at the foot of the pages is about.
enum ListeningStrip: Equatable {
    case music, book

    @MainActor static func shown(_ store: Store) -> ListeningStrip? {
        let playing = store.playing != nil
        if NovelReadAloud.shared.kept != nil, !playing { return .book }
        return store.music.showsStrip(videoPlaying: playing) ? .music : nil
    }
}

#if !os(tvOS)
struct NovelListeningBar: View {
    /// Beside a minimized tab bar.
    var inline = false
    /// Off in a reader, which covers the pages the book would open over.
    var opensBook = true
    @State private var reading = NovelReadAloud.shared
    @Environment(\.openRoute) private var openRoute
    /// The book the bar still shows while it leaves.
    @State private var last: Shown?

    private struct Shown: Equatable { let book: NovelBook; let chapter: String }
    private var shown: Shown? {
        reading.kept.map { Shown(book: $0.book, chapter: $0.title(of: reading.current?.chapter ?? $0.currentChapter)) }
    }

    var body: some View {
        let item = shown ?? last
        HStack(spacing: inline ? 10 : 12) {
            Button(action: open) {
                HStack(spacing: inline ? 10 : 12) {
                    if let book = item?.book {
                        NovelCover(book: book, atOnce: true)
                            .frame(width: inline ? 20 : 27, height: inline ? 30 : 40)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .modifier(ListeningBarCover(active: opensBook))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ContentText.display(item?.book.name ?? "")).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if !inline { Text(item?.chapter ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(opensBook)
            .accessibilityHint(opensBook ? L10n.text("Opens the book") : "")
            .accessibilityIdentifier("novel.listening.open")
            Group {
                if reading.phase == .starting || reading.phase == .buffering {
                    ProgressView().appControlSize(.small).frame(width: 36, height: 36)
                } else {
                    button(reading.phase == .paused ? "play.fill" : "pause.fill", reading.phase == .paused ? "Read Aloud" : "Pause", id: "pause") { reading.togglePause() }
                        .contentTransition(.symbolEffect(.replace))
                }
                if !inline {
                    button("xmark", "Stop Reading Aloud", id: "stop") { reading.stop() }.font(.body).foregroundStyle(.secondary)
                }
            }
            .font(.title3)
        }
        .padding(.leading, 14).padding(.trailing, inline ? 4 : 8)
        .frame(maxHeight: .infinity)
        .contextMenu {
            Button(role: .destructive) { reading.stop() } label: { Label(L10n.text("Stop Reading Aloud"), menuIcon: "stop.fill") }
        }
        .onChange(of: shown, initial: true) { _, now in if let now { last = now } }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: L10n.text("Stop Reading Aloud")) { reading.stop() }
    }

    private func open() {
        guard let next = reading.keptReading else { return }
        #if os(macOS)
        openRoute?(Route(cover: reading.barCover) { AnyView(NovelReaderView(reading: next)) })
        #else
        reading.reopening = next
        #endif
    }

    private func button(_ symbol: String, _ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 36, height: 36).contentShape(.rect) }
            .buttonStyle(.plain)
            .help(L10n.text(label))
            .accessibilityLabel(L10n.text(label))
            .accessibilityIdentifier("novel.listening." + id)
    }
}

/// The bar's cover, which the reader grows out of again.
private struct ListeningBarCover: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active { content.zoomCover(cornerRadius: 4).environment(\.coverZoom, NovelReadAloud.shared.barCover) } else { content }
    }
}
#else
/// Apple TV: the book being read aloud at the top of Novels, with its pause and stop beside it.
struct NovelListeningRow: View {
    @State private var reading = NovelReadAloud.shared
    var body: some View {
        if let kept = reading.kept {
            HStack(spacing: 20) {
                Button { reading.reopening = reading.keptReading } label: {
                    Label(ContentText.display(kept.book.name) + " · " + kept.title(of: reading.current?.chapter ?? kept.currentChapter), systemImage: "headphones")
                        .lineLimit(1)
                }
                .glassPill()
                .accessibilityIdentifier("novel.listening.open")
                Button { reading.togglePause() } label: {
                    Label(reading.phase == .paused ? L10n.text("Resume") : L10n.text("Pause"), systemImage: reading.phase == .paused ? "play.fill" : "pause.fill")
                }
                .glassPill()
                .accessibilityIdentifier("novel.listening.pause")
                Button { reading.stop() } label: { Label(L10n.text("Stop Reading Aloud"), systemImage: "stop.fill") }
                    .glassPill()
                    .accessibilityIdentifier("novel.listening.stop")
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
        }
    }
}
#endif

/// What the whole app does for a book read aloud outside its reader: opens it again, and gives way to other sound.
struct NovelListeningHost: ViewModifier {
    @Environment(Store.self) private var store
    let covers: Namespace.ID
    @State private var reading = NovelReadAloud.shared
    func body(content: Content) -> some View {
        @Bindable var reading = reading
        content
            // One sound at a time. The reading stops rather than pausing, as the music does for a video (#289): its place
            // is saved, and the strip belongs to what plays now.
            .onChange(of: reading.kept != nil) { _, kept in if kept, store.music.phase == .playing { store.music.pause() } }
            .onChange(of: store.music.phase == .playing) { _, playing in if playing, reading.kept != nil { reading.stop() } }
            .onChange(of: store.playing != nil) { _, playing in if playing, reading.kept != nil { reading.stop() } }
            .onChange(of: store.profile.id) { if reading.kept != nil { reading.stop() } }
            // Said here: the panel that would is closed with its book.
            .onChange(of: reading.keptFailure) { _, failure in
                guard let failure else { return }
                store.notice = failure
                reading.keptFailure = nil
            }
            #if !os(macOS)
            .background {
                // A view of its own: a second cover on the same view took the other's place.
                Color.clear.fullScreenCover(item: $reading.reopening) {
                    NovelReaderView(reading: $0).interactiveDismissDisabled().grows(from: reading.barCover).environment(\.coverZoomSpace, covers)
                }
            }
            #endif
    }
}
