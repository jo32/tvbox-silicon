import SwiftUI
import TVCore

// The pieces of the Podcasts pages (#7406 redesign): show covers on a rail, Up Next cards in each cover's colour, calm
// episode rows with a round play mark, and the notes sheet.

enum PodcastMetrics {
    #if os(tvOS)
    static let tile: CGFloat = 220, rowArt: CGFloat = 76, mark: CGFloat = 56, cardHeight: CGFloat = 300, cardCover: CGFloat = 110
    static let showCover: CGFloat = 300, button: CGFloat = 66, cardTitleLines = 3
    #elseif os(macOS)
    static let tile: CGFloat = 150, rowArt: CGFloat = 48, mark: CGFloat = 30, cardHeight: CGFloat = 220, cardCover: CGFloat = 76
    static let showCover: CGFloat = 200, button: CGFloat = 40, cardWidth: CGFloat = 340, cardTitleLines = 2
    #else
    // 236, not 224: cover 76 + title + spacer + pill 34 overran the 192 inside 224 (#8158).
    static let tile: CGFloat = 132, rowArt: CGFloat = 52, mark: CGFloat = 34, cardHeight: CGFloat = 236, cardCover: CGFloat = 76
    static let showCover: CGFloat = 220, button: CGFloat = 50, cardWidth: CGFloat = 400, cardTitleLines = 2
    #endif
    static let railSpacing: CGFloat = 14
}

// MARK: Cover colours

/// A cover's colour for the Up Next cards and a show page's backdrop: its most colourful patch that covers a fair share
/// of it, darkened until white text reads on it. Worked out once per cover, off the main thread, from the posters' cache,
/// and kept for the session, so no card blurs or measures anything while it scrolls.
@MainActor enum PodcastTint {
    private static var colors: [URL: Color] = [:]
    private static var pending: [URL: Task<Color?, Never>] = [:]
    /// Before the cover's colour is known, and for covers without one.
    static let fallback = Color(red: 0.2, green: 0.21, blue: 0.24)

    static func cached(_ url: URL?) -> Color? { url.flatMap { colors[$0] } }

    static func color(_ url: URL) async -> Color? {
        if let known = colors[url] { return known }
        if let running = pending[url] { return await running.value }
        let task = Task<Color?, Never> { await measure(url).map { Color(red: $0.0, green: $0.1, blue: $0.2) } }
        pending[url] = task
        let color = await task.value
        pending[url] = nil
        if let color { colors[url] = color }
        return color
    }

    /// The cover drawn at 20 × 20 with Core Graphics on the CPU (never Metal: a song can change in the background).
    nonisolated private static func measure(_ url: URL) async -> (Double, Double, Double)? {
        guard let image = await PosterPalette.image(url) else { return nil }
        let side = 20
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        struct Bin { var weight = 0.0, r = 0.0, g = 0.0, b = 0.0 }
        var bins: [Int: Bin] = [:]
        var all = Bin()
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[index]) / 255, g = Double(pixels[index + 1]) / 255, b = Double(pixels[index + 2]) / 255
            all.weight += 1; all.r += r; all.g += g; all.b += b
            let high = max(r, g, b), low = min(r, g, b)
            // Printed white type and black edges say little about the cover's colour.
            guard high > 0.07, low < 0.9 else { continue }
            let weight = 0.25 + (high - low) / high * 1.75
            let key = Int(r * 4.99) * 25 + Int(g * 4.99) * 5 + Int(b * 4.99)
            var bin = bins[key, default: Bin()]
            bin.weight += weight; bin.r += r * weight; bin.g += g * weight; bin.b += b * weight
            bins[key] = bin
        }
        let top = bins.values.max { $0.weight < $1.weight }
        let pick = top.map { ($0.r / $0.weight, $0.g / $0.weight, $0.b / $0.weight) } ?? (all.r / all.weight, all.g / all.weight, all.b / all.weight)
        return shaded(pick)
    }

    /// Dark enough for white type, never black; no louder than the cover itself.
    nonisolated static func shaded(_ rgb: (Double, Double, Double)) -> (Double, Double, Double) {
        let (r, g, b) = rgb
        let high = max(r, g, b), low = min(r, g, b), delta = high - low
        var hue = 0.0
        if delta > 0 {
            if high == r { hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if high == g { hue = (b - r) / delta + 2 }
            else { hue = (r - g) / delta + 4 }
            hue = (hue < 0 ? hue + 6 : hue) / 6
        }
        let saturation = min(high > 0 ? delta / high : 0, 0.78)
        let value = min(max(high, 0.24), 0.44)
        // Back to RGB.
        let h = hue * 6, i = Int(h) % 6, f = h - Double(Int(h))
        let p = value * (1 - saturation), q = value * (1 - saturation * f), t = value * (1 - saturation * (1 - f))
        switch i {
        case 0: return (value, t, p)
        case 1: return (q, value, p)
        case 2: return (p, value, t)
        case 3: return (p, q, value)
        case 4: return (t, p, value)
        default: return (value, p, q)
        }
    }
}

// MARK: Words

extension PodcastText {
    /// "Today", "Yesterday", "3 days ago" for the past week, then "Nov 9" (with the year when not this one).
    static func when(_ date: Date) -> String {
        let locale = Locale(identifier: L10n.resolvedLanguage())
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: Date())).day ?? 0
        if days < 7 {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.dateTimeStyle = .named
            formatter.formattingContext = .beginningOfSentence
            return formatter.localizedString(from: DateComponents(day: -max(0, days)))
        }
        let sameYear = calendar.isDate(date, equalTo: Date(), toGranularity: .year)
        return sameYear ? date.formatted(.dateTime.month(.abbreviated).day().locale(locale)) : date.formatted(.dateTime.year().month(.abbreviated).day().locale(locale))
    }

    /// What is left to hear: "54 min", "59 min left", or "Played".
    static func listening(_ state: PodcastEpisodeState, duration: Double?) -> String? {
        switch state {
        case .unplayed: duration.map(length)
        case .inProgress(let remaining, _): remaining.map { L10n.text("%@ left", length($0)) }
        case .played: L10n.text("Played")
        }
    }
}

// MARK: Rails

/// A sideways row running out to the page's edges, as Music's shelves do; pages snap to its items on iPhone and iPad,
/// and the Mac gets its scroll arrows.
struct PodcastRail<Content: View>: View {
    var spacing: CGFloat = PodcastMetrics.railSpacing
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        ScrollStrip(overlayArrows: true) {
            LazyHStack(alignment: .top, spacing: spacing) { content }.padding(.vertical, 8)
        }
        #else
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: spacing) { content }
                .padding(.vertical, 8)
                .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, Layout.gutter, for: .scrollContent)
        .padding(.horizontal, -Layout.gutter)
        #endif
    }
}

/// A show on the rail: its cover, large, and its name under it.
struct PodcastShowTile: View {
    let show: PodcastShow
    var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            MusicArtwork(url: show.image, size: PodcastMetrics.tile, symbol: "dot.radiowaves.left.and.right")
                .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
            Text(show.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
            if failed {
                Text(L10n.text("Couldn't refresh")).font(.caption).foregroundStyle(Brand.amber).lineLimit(1)
            }
        }
        .frame(width: PodcastMetrics.tile, alignment: .leading)
        .contentShape(.rect)
    }
}

// MARK: Up Next

/// An episode to hear next as a wide card in its cover's colour: the cover and show, the title, and a white pill that
/// plays it, with how much is left.
struct PodcastUpNextCard: View {
    @Environment(Store.self) private var store
    let episode: PodcastEpisode
    let queue: [PodcastEpisode]
    @State private var tint: Color?

    init(episode: PodcastEpisode, queue: [PodcastEpisode], tintCover: URL?) {
        self.episode = episode
        self.queue = queue
        _tint = State(initialValue: PodcastTint.cached(tintCover))
    }

    var body: some View {
        let library = store.podcasts
        let show = library.show(episode.feed)
        let state = library.state(of: episode)
        let current = store.music.track?.source?.podcastKey == episode.id
        Button { PodcastPlayer.playOrToggle(episode, in: queue, store: store) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    MusicArtwork(url: episode.image ?? show?.image, size: PodcastMetrics.cardCover, symbol: "dot.radiowaves.left.and.right")
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                    VStack(alignment: .leading, spacing: 3) {
                        if let name = show?.title {
                            Text(name.uppercased()).font(.caption.weight(.semibold)).tracking(0.4).lineLimit(2).opacity(0.75)
                        }
                        if let date = episode.published {
                            Text(PodcastText.when(date)).font(.caption).opacity(0.6).lineLimit(1)
                        }
                    }
                }
                // Two lines: three at a larger Dynamic Type size pushed the pill past the card's edge (#8158).
                Text(episode.title).font(.headline).lineLimit(PodcastMetrics.cardTitleLines).multilineTextAlignment(.leading)
                    .padding(.top, 12)
                Spacer(minLength: 10)
                PodcastPlayPill(state: state, duration: episode.duration, current: current, inverted: false)
            }
            .foregroundStyle(.white)
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .frame(height: PodcastMetrics.cardHeight)
            .background {
                let color = tint ?? PodcastTint.fallback
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(LinearGradient(colors: [color.blend(with: .white, by: 0.06), color.blend(with: .black, by: 0.3)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 1) }
            }
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .animation(.easeInOut(duration: 0.35), value: tint == nil)
        }
        .buttonStyle(.plain)
        .contextMenu { PodcastEpisodeMenu(episode: episode, preview: nil) }
        .task(id: show?.image ?? episode.image) {
            guard tint == nil, let cover = show?.image ?? episode.image else { return }
            tint = await PodcastTint.color(cover)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Play, with a thin bar of what was heard and the time left: white on the cards and on the show page in the dark,
/// black on a light page.
struct PodcastPlayPill: View {
    @Environment(Store.self) private var store
    let state: PodcastEpisodeState
    let duration: Double?
    let current: Bool
    /// Black on a light page; white everywhere else.
    var inverted: Bool
    /// The words before the time: "Continue Playing", "Play Latest".
    var title: String?
    var height: CGFloat = 34
    /// As wide as its row allows (the show page on iPhone).
    var stretches = false

    var body: some View {
        let playing = current && store.music.phase == .playing
        let ink: Color = inverted ? .white : .black
        HStack(spacing: 7) {
            Group {
                if current && store.music.busy {
                    ProgressView().appControlSize(.small).tint(ink)
                } else {
                    Image(systemName: playing ? "waveform" : "play.fill")
                        .symbolEffect(.variableColor.iterative, isActive: playing)
                }
            }
            .frame(width: 18)
            if let title { Text(title) }
            if title == nil, case .inProgress(_, let fraction) = state {
                Capsule().fill(ink.opacity(0.18)).frame(width: 26, height: 4)
                    .overlay(alignment: .leading) { Capsule().fill(ink).frame(width: max(4, 26 * fraction)) }
            }
            if let time = PodcastText.listening(state, duration: duration) {
                Text(time).monospacedDigit().opacity(title == nil ? 1 : 0.6)
            }
        }
        .font(height > 40 ? .body.weight(.semibold) : .subheadline.weight(.semibold))
        .lineLimit(1).minimumScaleFactor(0.8)
        .foregroundStyle(ink)
        .padding(.horizontal, height > 40 ? 20 : 14)
        .frame(maxWidth: stretches ? .infinity : nil)
        .frame(height: height)
        .background(Capsule().fill(inverted ? Color.black : Color.white))
        .contentShape(Capsule())
    }
}

// MARK: Rows

/// An episode as a calm row: its title, one line of when and how long, a dot while unheard, and a round mark that shows
/// what tapping does (play, or the bars while it plays) with a ring of how far it was heard. Tapping plays it, or pauses
/// the one playing; its menu queues it, marks it, or shows its notes.
struct PodcastEpisodeRow: View {
    @Environment(Store.self) private var store
    let episode: PodcastEpisode
    /// In lists of several shows: the show's cover and name.
    var showsCover = false
    /// The list it is in: what plays after it.
    let queue: [PodcastEpisode]
    /// The show of a page not subscribed to, for its name and cover.
    var preview: PodcastShow?

    var body: some View {
        let library = store.podcasts
        let state = library.state(of: episode)
        let current = store.music.track?.source?.podcastKey == episode.id
        Button { PodcastPlayer.playOrToggle(episode, in: queue, store: store, show: preview) } label: {
            HStack(alignment: .center, spacing: MusicLayout.gap) {
                if showsCover {
                    MusicArtwork(url: episode.image ?? library.show(episode.feed)?.image, size: PodcastMetrics.rowArt,
                                 symbol: "dot.radiowaves.left.and.right")
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(episode.title).font(.body.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                        .foregroundStyle(state == .played ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    HStack(spacing: 6) {
                        if state == .unplayed {
                            Circle().fill(Brand.accent).frame(width: 7, height: 7).accessibilityLabel(L10n.text("Unplayed"))
                        }
                        Text(meta(library, state: state)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                PodcastPlayMark(state: state, current: current)
            }
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .glassRow()
        #if !os(tvOS)
        .overlay(alignment: .bottom) {
            Rectangle().fill(.separator).frame(height: 0.5)
                .padding(.leading, showsCover ? PodcastMetrics.rowArt + MusicLayout.gap : 0)
        }
        #endif
        .contextMenu { PodcastEpisodeMenu(episode: episode, queue: queue, preview: preview) }
        .accessibilityElement(children: .combine)
    }

    private func meta(_ library: PodcastLibrary, state: PodcastEpisodeState) -> String {
        let show = showsCover ? library.show(episode.feed)?.title : nil
        return [show, episode.published.map(PodcastText.when), PodcastText.listening(state, duration: episode.duration)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// The row's round mark: play, the bars while it plays, a check once heard; a ring of how far it was heard.
struct PodcastPlayMark: View {
    @Environment(Store.self) private var store
    let state: PodcastEpisodeState
    let current: Bool

    var body: some View {
        let playing = current && store.music.phase == .playing
        let size = PodcastMetrics.mark
        ZStack {
            Circle().fill(Color.primary.opacity(0.08))
            if case .inProgress(_, let fraction) = state {
                Circle().trim(from: 0, to: max(0.03, fraction))
                    .stroke(Brand.accent, style: StrokeStyle(lineWidth: size * 0.07, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(size * 0.035)
            }
            if current && store.music.busy {
                ProgressView().appControlSize(.small)
            } else if playing {
                PlayingWaveform(size: size * 0.36, weight: .bold, color: Brand.accent).fixedSize()
            } else {
                Image(systemName: state == .played ? "checkmark" : "play.fill")
                    .font(.system(size: size * 0.36, weight: .bold))
                    .foregroundStyle(current ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary))
                    // play.fill sits a little left of its box's middle.
                    .offset(x: state != .played ? size * 0.03 : 0)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// An episode's menu: play it, queue it, mark it, read its notes.
struct PodcastEpisodeMenu: View {
    @Environment(Store.self) private var store
    let episode: PodcastEpisode
    var queue: [PodcastEpisode] = []
    let preview: PodcastShow?
    #if !os(tvOS)
    @Environment(\.podcastNotes) private var showNotes
    #endif

    var body: some View {
        let library = store.podcasts
        Button(L10n.text("Play"), menuIcon: "play.fill") { PodcastPlayer.play(episode, in: [episode], store: store, show: preview) }
        Button { store.music.playNext([PodcastPlayer.track(for: episode, store: store, preview: preview)]) } label: {
            Label(L10n.text("Play Next"), menuIcon: "text.line.first.and.arrowtriangle.forward")
        }
        if library.state(of: episode) == .played {
            Button(L10n.text("Mark as Unplayed"), menuIcon: "circle") { library.setPlayed(false, [episode]) }
        } else {
            Button(L10n.text("Mark as Played"), menuIcon: "checkmark.circle") { library.setPlayed(true, [episode]) }
        }
        // Offline (#8140): the episode's file kept with the downloaded songs, played from there.
        let download = MusicDownloadLibrary.shared.item(for: PodcastPlayer.track(for: episode, store: store, preview: preview))
        if let download {
            if download.status == .failed {
                Button(L10n.text("Retry Download"), menuIcon: "arrow.clockwise") { MusicDownloadLibrary.shared.retry(download.id) }
            }
            Button(L10n.text("Remove Download"), menuIcon: "trash", role: .destructive) {
                MusicDownloadLibrary.shared.remove([download.id])
            }
        } else {
            Button(L10n.text("Download Episode"), menuIcon: "arrow.down.circle") {
                MusicDownloadLibrary.shared.download([PodcastPlayer.track(for: episode, store: store, preview: preview)])
            }
        }
        #if !os(tvOS)
        // Apple TV: no sheets from pushed pages (tvOS 27 loops on them).
        if let showNotes, PodcastNotesCache.notes(of: episode, library: library, list: queue) != nil {
            Divider()
            Button(L10n.text("Episode Notes"), menuIcon: "doc.text") { showNotes(episode, preview) }
        }
        #endif
    }
}

// MARK: Notes

/// Each feed's shared opening and closing lines (`PodcastNotes.boilerplate`), worked out once for the episodes it has.
@MainActor enum PodcastNotesCache {
    private static var found: [String: (signature: String, boilerplate: PodcastNotes.Boilerplate)] = [:]

    static func boilerplate(for feed: URL, episodes: [PodcastEpisode]) -> PodcastNotes.Boilerplate {
        let mine = episodes.filter { $0.feed == feed }
        let signature = "\(mine.count)|\(mine.first?.id ?? "")|\(mine.last?.id ?? "")"
        if let known = found[feed.absoluteString], known.signature == signature { return known.boilerplate }
        let boilerplate = PodcastNotes.boilerplate(mine.compactMap(\.summary))
        found[feed.absoluteString] = (signature, boilerplate)
        return boilerplate
    }

    /// The episode's notes without its show's boilerplate, read against every episode of the feed at hand.
    static func notes(of episode: PodcastEpisode, library: PodcastLibrary, list: [PodcastEpisode]) -> String? {
        guard episode.summary != nil else { return nil }
        let episodes = library.episodes[episode.feed.absoluteString] ?? list
        return PodcastNotes.clean(episode.summary, removing: boilerplate(for: episode.feed, episodes: episodes))
    }
}

#if !os(tvOS)
/// Opens an episode's notes in the sheet of the page that holds the rows (`podcastNotesSheet`).
private struct PodcastNotesActionKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (PodcastEpisode, PodcastShow?) -> Void)? = nil
}

extension EnvironmentValues {
    var podcastNotes: (@MainActor @Sendable (PodcastEpisode, PodcastShow?) -> Void)? {
        get { self[PodcastNotesActionKey.self] }
        set { self[PodcastNotesActionKey.self] = newValue }
    }
}

struct PodcastNotesView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let episode: PodcastEpisode
    let preview: PodcastShow?

    var body: some View {
        let library = store.podcasts
        let show = library.show(episode.feed) ?? preview
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        MusicArtwork(url: episode.image ?? show?.image, size: 56, symbol: "dot.radiowaves.left.and.right")
                        VStack(alignment: .leading, spacing: 3) {
                            if let name = show?.title { Text(name).font(.subheadline.weight(.semibold)).lineLimit(2) }
                            Text([episode.published.map(PodcastText.when), episode.duration.map(PodcastText.length)].compactMap { $0 }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    Text(episode.title).font(.title3.weight(.bold))
                    if let notes = PodcastNotesCache.notes(of: episode, library: library, list: []) {
                        Text(notes).font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .navigationTitle(L10n.text("Episode Notes"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }
}

private struct PodcastNotesItem: Identifiable {
    let episode: PodcastEpisode
    let preview: PodcastShow?
    var id: String { episode.id }
}

private struct PodcastNotesSheetHost: ViewModifier {
    @State private var item: PodcastNotesItem?
    func body(content: Content) -> some View {
        let open = $item
        content
            .environment(\.podcastNotes) { episode, preview in open.wrappedValue = PodcastNotesItem(episode: episode, preview: preview) }
            .sheet(item: $item) { PodcastNotesView(episode: $0.episode, preview: $0.preview) }
    }
}
#endif

extension View {
    /// Where an episode's menu opens its notes: a sheet of this page's own (none on Apple TV).
    @ViewBuilder func podcastNotesSheet() -> some View {
        #if os(tvOS)
        self
        #else
        modifier(PodcastNotesSheetHost())
        #endif
    }
}
