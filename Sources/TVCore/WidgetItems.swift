import Foundation
import WidgetData

/// Where a widget thumbnail comes from; App/WidgetPublisher.swift fetches it the way the app's own views do.
public enum WidgetImageSource: Hashable, Sendable {
    /// A poster, cover, logo or artwork address, with the headers its host needs (PosterResource).
    case poster(URL, headers: [String: String])
    /// A comic cover, through the comic source's own image loading (MangaImages).
    case comic(source: String, url: String)

    /// The thumbnail's file name in the widgets' container.
    public var fileName: String {
        switch self {
        case let .poster(url, _): WidgetStorage.imageName(for: url.absoluteString)
        case let .comic(source, url): WidgetStorage.imageName(for: "comic\n" + source + "\n" + url)
        }
    }
}

/// A widget item and the image to fetch for it.
public struct WidgetEntry: Hashable, Sendable {
    public var item: WidgetItem
    public var image: WidgetImageSource?
    public init(item: WidgetItem, image: WidgetImageSource?) {
        var item = item
        item.image = image?.fileName
        self.item = item; self.image = image
    }
}

/// The app's data as widget items (Docs/widgets.md). Plain functions of the models, so tests cover them.
public enum WidgetItems {
    /// How many items a list keeps: the large and extra large sizes show up to eight.
    public static let limit = 8

    /// Progress to the nearest percent, so a playing video's position saves don't rewrite the snapshot each time.
    static func rounded(_ value: Double) -> Double { (value * 100).rounded() / 100 }

    /// Continue Watching: unfinished titles, newest first, one per title (the history keeps one entry per video).
    public static func watching(_ entries: [PlaybackHistoryEntry], profile: String) -> [WidgetEntry] {
        var seen = Set<String>()
        return entries.filter { !$0.completed && $0.duration > 0 && seen.insert($0.context.id).inserted }.prefix(limit).map { entry in
            let context = entry.context
            let episode = context.episodeName.trimmingCharacters(in: .whitespaces)
            return WidgetEntry(
                item: WidgetItem(id: context.id, title: context.videoName,
                                 subtitle: episode.isEmpty || episode == context.videoName ? nil : episode,
                                 caption: context.sourceName.isEmpty ? nil : context.sourceName,
                                 progress: rounded(entry.progress), date: entry.updatedAt,
                                 link: .watch(id: context.id, profile: profile)),
                image: context.poster.map { .poster($0, headers: context.posterHeaders ?? [:]) })
        }
    }

    /// Favorites: videos and saved episodes, newest first.
    public static func favorites(_ items: [FavoriteItem], profile: String) -> [WidgetEntry] {
        items.compactMap { item -> WidgetEntry? in
            let video: FavoriteVideo, subtitle: String?
            switch item {
            case let .video(saved): video = saved; subtitle = saved.year
            case let .episode(saved): video = saved.video; subtitle = saved.episodeName
            default: return nil
            }
            return WidgetEntry(
                item: WidgetItem(id: item.key, title: video.videoName, subtitle: subtitle.flatMap { $0.isEmpty ? nil : $0 },
                                 caption: video.sourceName.isEmpty ? nil : video.sourceName, link: .favorite(id: item.key, profile: profile)),
                image: video.poster.map { .poster($0, headers: video.posterHeaders) })
        }.prefix(limit * 2).map { $0 }
    }

    /// Live TV: favorite channels, with their logos.
    public static func channels(_ channels: [Channel], profile: String) -> [WidgetEntry] {
        channels.prefix(limit * 2).map { channel in
            WidgetEntry(item: WidgetItem(id: channel.id, title: channel.name, subtitle: channel.group.isEmpty ? nil : channel.group,
                                         link: .channel(id: channel.id, profile: profile)),
                        image: channel.logo.map { .poster($0, headers: channel.headers) })
        }
    }

    /// Liked Songs, newest first.
    public static func songs(_ tracks: [MusicTrack], profile: String) -> [WidgetEntry] {
        tracks.prefix(limit).map { track in
            WidgetEntry(item: WidgetItem(id: track.id, title: track.title, subtitle: track.artistLine.isEmpty ? nil : track.artistLine,
                                         link: .song(id: track.id, profile: profile)),
                        image: track.artwork.map { .poster($0, headers: [:]) })
        }
    }

    /// Continue Reading, comics: the reading history, newest first.
    public static func comics(_ history: [MangaLibrary.Progress]) -> [WidgetEntry] {
        history.sorted { $0.updated > $1.updated }.prefix(limit).map { progress in
            let comic = progress.comic
            let count = progress.chapterCount
            return WidgetEntry(
                item: WidgetItem(id: comic.identity, title: comic.title,
                                 subtitle: progress.chapterTitle.isEmpty ? nil : progress.chapterTitle,
                                 caption: count > 0 ? "\(min(count, progress.chapterIndex + 1))/\(count)" : nil,
                                 progress: count > 0 ? rounded(Double(progress.chapterIndex + 1) / Double(count)) : nil,
                                 date: progress.updated, link: .comic(id: comic.identity)),
                image: comic.cover.isEmpty ? nil : .comic(source: comic.sourceKey, url: comic.cover))
        }
    }

    /// Continue Reading, novels: the books on the shelf that were started, the last read first.
    public static func novels(_ shelf: [NovelLibrary.ShelfBook]) -> [WidgetEntry] {
        shelf.filter(\.started).sorted { $0.updated > $1.updated }.prefix(limit).map { entry in
            let count = entry.chapterCount
            let through = count > 0 ? (Double(entry.chapterIndex) + min(1, max(0, entry.position))) / Double(count) : nil
            return WidgetEntry(
                item: WidgetItem(id: entry.book.id, title: entry.book.name,
                                 subtitle: entry.chapterTitle.isEmpty ? (entry.book.author.isEmpty ? nil : entry.book.author) : entry.chapterTitle,
                                 caption: count > 0 ? "\(min(count, entry.chapterIndex + 1))/\(count)" : nil,
                                 progress: through.map(rounded), date: entry.updated, link: .novel(id: entry.book.id)),
                image: entry.book.coverRequest.map { .poster($0.url, headers: $0.headers) })
        }
    }

    /// Up Next: followed shows with an episode coming, soonest first. `caption` words the day ("Tonight", "Thu").
    public static func upNext(_ upcoming: [AirSchedule.Upcoming], profile: String,
                              caption: (AirSchedule.Upcoming) -> String?) -> [WidgetEntry] {
        upcoming.filter { $0.day != nil }.prefix(limit).map { entry in
            let show = entry.show
            let episodes = entry.day.map(\.range).flatMap { $0.isEmpty ? nil : $0 }
            let label = episodes.map { range in entry.schedule.map { "S\($0.season) E" + range } ?? "E" + range }
            return WidgetEntry(
                item: WidgetItem(id: String(show.id), title: show.name, subtitle: caption(entry), caption: label,
                                 date: entry.day.flatMap { AirSchedule.date($0.date) },
                                 link: .show(id: show.id, profile: profile)),
                image: show.poster.map { .poster($0, headers: [:]) })
        }
    }

    /// What airs today (TMDB calendar), soonest first.
    public static func airing(_ items: [TMDBCalendar.Item]) -> [WidgetEntry] {
        items.sorted { ($0.airDate ?? .distantFuture) < ($1.airDate ?? .distantFuture) }.prefix(limit * 2).map { item in
            let episode: String? = switch (item.season, item.episode) {
            case let (season?, episode?): "S\(season) E\(episode)"
            case let (nil, episode?): "E\(episode)"
            default: nil
            }
            return WidgetEntry(
                item: WidgetItem(id: item.id, title: item.title, subtitle: episode, caption: item.network, date: item.airDate, link: .calendar),
                image: item.cover.map { .poster($0, headers: [:]) })
        }
    }
}
