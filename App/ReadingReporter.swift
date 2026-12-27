import SwiftUI
import TVCore

/// What the readers tell: the year's log on this device (YearLogStore), and the accounts server, for the reader's profile
/// (ReadingCommunity). A book counts once it has been open a minute, so looking into one doesn't. Reports wait on the
/// device and go together, as songs do (MusicListenReporter). Never in Incognito or while signed out, only from the main
/// profile, and nothing waits once the server says sharing is off.
@MainActor final class ReadingReporter {
    static let shared = ReadingReporter()
    /// How long a book is open before it counts.
    static let minimumTime: TimeInterval = 60
    static let flushAfter: TimeInterval = 5 * 60
    static let keptLimit = 100
    private static let key = "readsPending"

    private let defaults: UserDefaults
    private let year: YearLogStore
    private(set) var pending: [ReadingCommunity.Read]
    /// When each book was opened since launch, and when a report first waited.
    private var opened: [String: Date] = [:]
    private var waitingSince: Date?
    private var sending = false

    init(defaults: UserDefaults = .standard, year: YearLogStore = .shared) {
        self.defaults = defaults; self.year = year
        pending = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([ReadingCommunity.Read].self, from: $0) } ?? []
    }

    /// From a reader, whenever it saves its place. `part` names the chapter within the book, `chapter` is its place from 0.
    func read(_ book: ReadingCommunity.Book, part: String, chapter: Int, of chapters: Int, at date: Date = Date()) {
        guard Incognito.remembers(book.isNovel ? .novels : .manga), Profiles.shared.current.isMain, !book.title.isEmpty else { return }
        let key = book.key
        guard let since = opened[key] else { opened[key] = date; return }
        guard date.timeIntervalSince(since) >= Self.minimumTime else { return }
        year.read(book, part: part, at: date)
        // Books go out only for someone who chose to list them on their profile.
        guard book.isPublic, AccountStore.shared.account?.social?.shelf == true else { return }
        let read = ReadingCommunity.Read(book, chapter: chapter + 1, chapters: chapters > 0 ? chapters : nil, at: date)
        // The place is saved every few seconds; only another chapter is worth keeping again.
        if let index = pending.firstIndex(where: { $0.book == key }) {
            if pending[index].chapter != read.chapter { pending[index] = read; save() }
        } else {
            if sent[key] == read.chapter { return }
            pending.append(read)
            if pending.count > Self.keptLimit { pending.removeFirst(pending.count - Self.keptLimit) }
            save()
        }
        if waitingSince == nil { waitingSince = date }
        if let waitingSince, date.timeIntervalSince(waitingSince) >= Self.flushAfter { flush() }
    }
    /// The chapter last sent of each book since launch.
    private var sent: [String: Int?] = [:]

    /// Sends what waits, one batch at a time; also as the app goes to the background and comes back.
    func flush() {
        BangumiSync.shared.flush()
        guard !sending, !pending.isEmpty, Incognito.remembers(.novels), Incognito.remembers(.manga), let token = AccountKeychain.token() else { return }
        sending = true
        waitingSince = nil
        let batch = Array(pending.prefix(ReadingCommunity.readsPerRequest))
        Task {
            defer { sending = false }
            do {
                if try await ReadingCommunity.report(batch, token: token) {
                    pending.removeAll { batch.contains($0) }
                    for read in batch { sent[read.book] = read.chapter }
                } else {
                    pending.removeAll()
                }
                save()
            } catch AccountService.Failure.signedOut {
                pending.removeAll()
                save()
            } catch {
                Diagnostics.shared.record(.debug, "reading", "reads not sent: \(error.localizedDescription)")
            }
        }
    }

    private func save() {
        if pending.isEmpty { defaults.removeObject(forKey: Self.key) }
        else if let data = try? JSONEncoder().encode(pending) { defaults.set(data, forKey: Self.key) }
    }
}

extension YearLogStore {
    /// Fills the year in from the histories on this device (and what iCloud brought them from others).
    func seedFromHistories() {
        guard Profiles.shared.current.isMain else { return }
        let comics = MangaStore.shared
        seed(history: PlaybackHistory.shared.entries, songs: MusicLibrary.shared.history, novels: NovelStore.shared.shelf,
             comics: comics.history, readChapters: comics.readChapters)
    }
}

// MARK: On the profile

/// The songs someone played lately, on their profile; one plays when tapped, with the rest after it.
struct ProfileListenedRow: View {
    let list: Audience.Profile.ListenedList
    @Environment(Store.self) private var store

    var body: some View {
        let entries = list.items.compactMap { item in item.info.track.map { (item: item, track: $0) } }
        let title = L10n.text("Recently Played")
        // The Music page and its songs are hidden in some builds until a subscription is added.
        if store.extrasUnlocked, !entries.isEmpty {
            ProfileMediaRow(title: title) {
                ForEach(Array(entries.enumerated()), id: \.element.item.key) { index, entry in
                    Button { store.music.play(MusicQueue(tracks: entries.map(\.track), start: index, source: title)) } label: {
                        #if os(tvOS)
                        WatchNowTVCover(title: entry.track.displayTitle, detail: entry.track.displayArtistLine, poster: entry.item.info.artwork,
                                        square: true, symbol: "music.note")
                        #else
                        ProfileMediaTile(title: entry.track.displayTitle, detail: entry.track.displayArtistLine) {
                            MusicArtwork(url: entry.item.info.artwork, size: AudienceProfileView.Metrics.poster, cornerRadius: 10)
                        }
                        #endif
                    }
                    #if os(tvOS)
                    .cardButton()
                    #else
                    .buttonStyle(.plain)
                    #endif
                }
            }
            .accessibilityIdentifier("audience.profile.listened")
        }
    }
}

/// The novels and comics someone read lately, on their profile; one opens a search for it in the viewer's own sources.
struct ProfileReadRow: View {
    let list: Audience.Profile.ReadList

    var body: some View {
        ProfileMediaRow(title: L10n.text("Recently Read by Them")) {
            ForEach(list.items) { item in
                RouteLink {
                    if item.isNovel { NovelSearchView(asked: item.title) } else { MangaSearchView(asked: item.title) }
                } label: {
                    #if os(tvOS)
                    WatchNowTVCover(title: ContentText.display(item.title), detail: detail(item), poster: item.cover, symbol: "book.closed")
                    #else
                    ProfileMediaTile(title: ContentText.display(item.title), detail: detail(item)) {
                        NovelCover(book: NovelBook(sourceKey: "profile", url: item.key, name: item.title, author: item.author ?? "",
                                                   cover: item.cover?.absoluteString ?? ""))
                            .frame(width: AudienceProfileView.Metrics.poster, height: AudienceProfileView.Metrics.poster * 1.5)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    #endif
                }
                #if os(tvOS)
                .cardButton()
                #else
                .buttonStyle(.plain)
                #endif
            }
        }
        .accessibilityIdentifier("audience.profile.read")
    }

    /// "12 / 88", the chapter reached; else when.
    private func detail(_ item: Audience.Profile.Read) -> String {
        if let chapter = item.chapter, let chapters = item.chapters, chapters >= chapter { return "\(chapter) / \(chapters)" }
        return Date(timeIntervalSince1970: item.last).formatted(.relative(presentation: .named))
    }
}

/// A heading and a row of covers, as the profile's watched titles.
private struct ProfileMediaRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(tvOS)
        WatchNowTVRail(title: title, gutter: DiscoverLayout.gutter, content: content)
            .padding(.horizontal, -DiscoverLayout.gutter)
        #else
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: AudienceProfileView.Metrics.heading, weight: .bold))
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: AudienceProfileView.Metrics.posterGap) { content() }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
        #endif
    }
}

#if !os(tvOS)
private struct ProfileMediaTile<Cover: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let cover: () -> Cover

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            cover()
            Text(title).font(.system(size: AudienceProfileView.Metrics.heading * 0.65, weight: .medium)).lineLimit(1)
            Text(detail).font(.system(size: AudienceProfileView.Metrics.heading * 0.55)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
        }
        .frame(width: AudienceProfileView.Metrics.poster, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
#endif
