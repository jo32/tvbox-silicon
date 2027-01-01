#if os(iOS)
import SwiftUI
import TVCore

/// What a layout's script may ask for besides what its page shows (ScriptAssets/layouts/guide.md, "More can be asked for"), and
/// what it can do with an item. As in `PageData`, no addresses, keys or accounts: titles, progress, covers and ids.
extension PageData {
    /// Questions about what is on this device are answered at once, and again whenever the answer changes; the others ask TMDB or a music catalog.
    static let here = ["watch.history", "watch.continue", "watch.favorites", "watch.following", "live.favorites", "live.recent", "downloads.list",
                       "music.now", "music.recent", "music.liked", "music.playlists", "music.playlist", "books.shelf", "comics.shelf", "item.saved", "app.sections"]
    static let away = ["explore.list", "explore.search", "explore.filter", "explore.title", "explore.season", "explore.people", "explore.person", "music.search", "page.items"]

    /// The answer of a question about this device; nil for the others. `changed` is told once, when another one would come now.
    func follow(_ name: String, _ options: [String: JSONValue], changed: @escaping @MainActor @Sendable () -> Void) throws -> JSONValue? {
        guard samples == nil, Self.here.contains(name), let store else { return nil }
        return try withObservationTracking { Result { try local(name, options, store) } } onChange: { Task { @MainActor in changed() } }.get()
    }

    private func list(_ items: [JSONValue], _ more: [String: JSONValue] = [:]) -> JSONValue { .object(more.merging(["items": .array(items)]) { $1 }) }
    private func limit(_ options: [String: JSONValue], _ usual: Int = 50) -> Int { min(Self.mostRows, max(1, options["limit"]?.int ?? usual)) }
    /// The item a question is about: its id, or the item itself.
    private func asked(_ options: [String: JSONValue], _ key: String = "id") -> String { options[key]?.string ?? options[key]?.object?["id"]?.string ?? "" }
    private func text(_ value: String?) -> JSONValue { value.flatMap { $0.isEmpty ? nil : .string($0) } ?? .null }
    private func number(_ value: Int?) -> JSONValue { value.map { .number(Double($0)) } ?? .null }

    // MARK: On this device

    private func local(_ name: String, _ options: [String: JSONValue], _ store: Store) throws -> JSONValue {
        let most = limit(options), hidden = store.hiddenSections
        switch name {
        case "watch.history": return list(store.visibleHistory.prefix(min(200, most)).map(item))
        case "watch.continue": return list(store.continueWatching.prefix(most).map(item))
        case "watch.favorites": return list(store.homeFavorites.prefix(most).compactMap(item))
        case "watch.following": return list(store.followedShows.shows.prefix(most).map { item($0.catalogItem) })
        case "live.favorites":
            guard !hidden.contains(.live) else { return list([]) }
            return list(store.visibleFavorites(.live).prefix(most).compactMap { if case .live(let channel) = $0 { self.channel(channel, "favorite") { [weak store] in store?.watchFavorite(channel) } } else { nil } })
        case "live.recent":
            guard !hidden.contains(.live) else { return list([]) }
            return list(store.recentLive.prefix(most).map { one in channel(one.channel, "recent") { [weak store] in store?.watch(one.channel, on: .recents) } })
        case "downloads.list":
            DownloadLibrary.shared.loadIfNeeded()
            return list(DownloadLibrary.shared.items.reversed().prefix(most).map { one in
                let id = "download/" + one.id
                opens[id] = { [weak store] in
                    guard let store else { return }
                    if let now = DownloadLibrary.shared.item(id: one.id), now.status == .completed { store.playing = store.savedChannel(now) } else { try? AgentNavigator.open(.downloads, in: store) }
                }
                return .object(["id": .string(id), "name": .string(one.title), "episode": .string(one.episode), "status": .string(one.status.rawValue), "progress": .number(one.status == .completed ? 1 : one.fraction),
                                "size": .number(Double(one.size)), "poster": named.name(one.poster, one.posterHeaders)])
            })
        case "music.now":
            let music = store.music, playing = music.track, track = playing ?? music.library.musicResumePoint?.queue.current
            guard !hidden.contains(.music), let track else { return .object(["song": .null, "playing": .bool(false), "items": .array([])]) }
            let queue = playing == nil ? nil : music.queue, first = (queue?.index ?? 0) + 1
            let song = songs([track], "playing") { [weak store] _ in
                guard let store else { return }
                if store.music.track != nil { store.music.presentsPlayer = true } else { store.music.resume() }
            }.first ?? .null
            return .object(["song": song, "playing": .bool(music.isPlaying), "duration": track.duration.map(JSONValue.number) ?? .null, "saved": .bool(store.favorites.contains(.music(track))),
                            "items": .array(songs((queue?.tracks.dropFirst(first) ?? []).prefix(most), "queue") { [weak store] in store?.music.jump(to: first + $0) })])
        case "music.recent":
            guard !hidden.contains(.music) else { return list([]) }
            let tracks = Array(store.music.library.history.compactMap(\.track).prefix(most))
            return list(songs(tracks, "recent") { [weak store] in guard let store else { return }; store.music.play(store.music.library.recentQueue(from: tracks[$0])) })
        case "music.liked":
            guard !hidden.contains(.music) else { return list([]) }
            let all = store.favorites.musicTracks
            return list(songs(all.prefix(most), "liked") { [weak store] in store?.music.play(MusicQueue(tracks: all, start: $0, source: MusicLikedView.title)) }, ["count": .number(Double(all.count))])
        case "music.playlists":
            guard !hidden.contains(.music) else { return list([]) }
            return list(store.playlists.playlists.prefix(most).map { one in
                let id = "playlist/" + one.id
                opens[id] = { [weak self] in self?.push(Route { AnyView(MusicPlaylistView(id: one.id)) }) }
                plays[id] = { [weak store] in if let now = store?.playlists.playlist(one.id), !now.tracks.isEmpty { store?.music.play(MusicQueue(tracks: now.tracks, source: now.name, playlistID: now.id)) } }
                return .object(["id": .string(id), "name": .string(one.name), "count": .number(Double(one.tracks.count)), "poster": named.name(one.tracks.lazy.compactMap(\.artwork).first)])
            })
        case "music.playlist":
            let id = asked(options)
            guard !hidden.contains(.music), id.hasPrefix("playlist/"), let one = store.playlists.playlist(String(id.dropFirst(9))) else { return list([]) }
            return list(songs(one.tracks.prefix(most), id) { [weak store] in store?.music.play(MusicQueue(tracks: one.tracks, start: $0, source: one.name, playlistID: one.id)) }, ["name": .string(one.name), "count": .number(Double(one.tracks.count))])
        case "books.shelf":
            guard !hidden.contains(.novels) else { return list([]) }
            let shelf = NovelLibrary.sorted(NovelLibrary.shown(NovelStore.shared.shelf), by: .recent)
            return list(shelf.prefix(most).map { entry in
                let book = entry.volume, request = entry.displayBook.coverRequest
                let open = { @MainActor [weak self] (reads: Bool) in self?.push(Route { AnyView(NovelDetailView(book: entry.book, continuesReading: reads)) }); return () }
                return volume(.init(id: "book/" + entry.id, name: ContentText.display(book.title), author: ContentText.display(book.detail), poster: request?.url, headers: request?.headers ?? [:], read: book.read, total: book.total, progress: book.fraction,
                                    fresh: book.newChapters, started: book.started, place: ContentText.display(book.chapter), audio: book.isAudio, open: { open(false) }, resume: { open(true) }))
            }, ["count": .number(Double(shelf.count))])
        case "comics.shelf":
            guard !hidden.contains(.manga) else { return list([]) }
            let manga = MangaStore.shared
            let shelf = MangaBookshelf.entries(category: .all, favorites: manga.favorites, history: manga.history, bookmarks: manga.bookmarks, cached: [], updates: manga.updates, sort: .recentlyRead)
            return list(shelf.prefix(most).map { entry in
                let book = entry.volume, comic = entry.comic
                let open = { @MainActor [weak self] (reads: Bool) in self?.push(Route { AnyView(MangaDetailView(comic: comic, continuesReading: reads)) }); return () }
                return volume(.init(id: "comic/" + entry.id, name: ContentText.display(book.title), author: ContentText.display(book.detail), poster: URL(string: comic.cover), comic: comic.sourceKey, read: book.read, total: book.total, progress: book.fraction,
                                    fresh: book.newChapters, started: book.started, place: entry.progress.map(MangaProgressText.short) ?? "", open: { open(false) }, resume: { open(true) }))
            }, ["count": .number(Double(shelf.count))])
        case "item.saved": return .object(["saved": .bool(isSaved(asked(options), store))])
        case "app.sections": return list(AgentNavigator.sections(store).map { .object(["id": .string("section/" + AgentNavigator.name($0)), "name": .string($0.title), "icon": .string($0.icon)]) })
        default: throw Refusal("There is no question “\(name)”.")
        }
    }
    /// A title by its id alone: it can be asked about before it has loaded, and is followed from then on.
    private func isSaved(_ id: String, _ store: Store) -> Bool {
        guard let (kind, number) = try? title(id) else { return saves[id]?.is() ?? false }
        return kind == .tv ? store.followedShows.contains(number) : store.followedTitles.contains(number)
    }
    private func channel(_ channel: Channel, _ kind: String, _ watch: @escaping () -> Void) -> JSONValue {
        let id = "channel/\(kind)/\(channel.id.hashValue)"
        opens[id] = watch
        return .object(["id": .string(id), "name": .string(channel.name), "group": .string(channel.displayGroup), "kind": .string("live"), "poster": named.name(channel.logo)])
    }
    /// Songs, which play with the list they stand in and can be liked.
    private func songs(_ tracks: some Collection<MusicTrack>, _ kind: String, play: @escaping (Int) -> Void) -> [JSONValue] {
        let now = store?.music.track?.id
        for (place, track) in tracks.prefix(Self.mostRows).enumerated() {
            saves["\(kind)/\(place)"] = (is: { [weak store] in store?.favorites.contains(.music(track)) ?? false }, toggle: { [weak store] in store?.favorites.toggle(.music(track)) })
        }
        return rows(Self.rows(Array(tracks), playing: now), kind, open: play).array ?? []
    }

    // MARK: TMDB and the music catalogs

    /// A title by its id: one of the data, or `title/movie:603`.
    private func title(_ id: String) throws -> (TMDBMatch.MediaType, Int) {
        let parts = id.split(separator: "/").last?.split(separator: ":").map(String.init) ?? []
        guard id.hasPrefix("title/"), parts.count == 2, let kind = TMDBMatch.MediaType(rawValue: parts[0]), let number = Int(parts[1]), number > 0 else { throw Refusal("“\(id)” isn't a title. Its id is that of an item of Explore, or page.title.id on `detail`: title/movie:603.") }
        return (kind, number)
    }
    private func person(_ id: Int?, _ name: String, _ role: String?, _ picture: URL?) -> JSONValue {
        let key = id.map { "person/\($0)" }
        if let id, let key { opens[key] = { [weak self] in self?.push(Route { AnyView(DiscoverPersonView(id: id, name: name, profile: picture)) }) } }
        return .object(["id": text(key), "name": .string(name), "role": text(role), "poster": named.name(picture)])
    }
    private func item(_ one: TMDBMatch.Candidate) -> JSONValue {
        item(TMDBCatalog.Item(id: one.id, mediaType: one.mediaType, name: one.name, originalName: one.originalName ?? one.name, year: one.year, overview: one.overview ?? "", poster: one.poster, backdrop: nil, rating: nil, genreIDs: []))
    }
    private func pages(_ found: TMDBCatalog.SearchPage) -> JSONValue {
        list(found.items.map(item), ["page": .number(Double(found.page)), "pages": .number(Double(found.totalPages))])
    }

    func answer(_ name: String, _ options: [String: JSONValue]) async throws -> JSONValue {
        let page = min(50, max(1, options["page"]?.int ?? 1)), words = String((options["query"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        if let samples, name != "page.items" {
            guard Self.here.contains(name) || Self.away.contains(name) else { throw unknown(name) }
            return sampled(name, options, samples)
        }
        switch name {
        case "explore.list":
            let asked = options["list"]?.string ?? ""
            guard let feed = TMDBCatalog.Feed(rawValue: asked) else { throw Refusal("There is no list “\(asked)”. The lists are: \(TMDBCatalog.Feed.allCases.map(\.rawValue).joined(separator: ", ")).") }
            let found = try await TMDBCatalog.page(feed, page: page)
            return list(found.items.map(item), ["page": .number(Double(found.page)), "pages": .number(Double(found.totalPages))])
        case "explore.search":
            guard !words.isEmpty else { throw Refusal("explore.search needs a query.") }
            return pages(try await TMDBCatalog.search(query: words, kind: options["kind"]?.string == "tv" ? .tv : .movie, page: page))
        case "explore.filter":
            let kind: TMDBCatalog.SearchKind = options["kind"]?.string == "tv" ? .tv : .movie
            let genres = (options["genres"]?.array?.compactMap(\.string) ?? [options["genres"]?.string].compactMap { $0 }).map { $0.lowercased().replacingOccurrences(of: " ", with: "_") }
            let known = DiscoverTools.genres.filter { (kind == .movie ? $0.value.movie : $0.value.tv) != nil }
            if let wrong = genres.first(where: { known[$0] == nil }) { throw Refusal("There is no genre “\(wrong)” for \(kind.rawValue). The genres are: \(known.keys.sorted().joined(separator: ", ")).") }
            var filter = TMDBCatalog.Filter()
            filter.kind = kind; filter.matchAllGenres = true; filter.genres = Set(genres.compactMap { kind == .movie ? known[$0]?.movie : known[$0]?.tv })
            filter.originalLanguage = String((options["language"]?.string ?? "").prefix(5)).lowercased()
            filter.from = options["from"]?.int.map(String.init) ?? ""; filter.to = options["to"]?.int.map(String.init) ?? ""
            filter.minRuntime = options["minMinutes"]?.int.map(String.init) ?? ""; filter.maxRuntime = options["maxMinutes"]?.int.map(String.init) ?? ""
            switch options["sort"]?.string {
            case "rating": filter.sort = "vote_average.desc"; filter.votes = 200
            case "newest": filter.sort = "date.desc"; filter.votes = 10
            case nil, "popular": break
            case let other?: throw Refusal("There is no sort “\(other)”: popular, rating or newest.")
            }
            return pages(try await TMDBCatalog.search(kind: kind, page: page, filter: filter))
        case "explore.title":
            let (kind, id) = try title(asked(options)), one = try await TMDBMatch.details(kind, id: id, season: nil)
            let about = item(TMDBCatalog.Item(id: one.id, mediaType: one.mediaType, name: one.name, originalName: one.originalName, year: one.year, overview: one.overview, poster: one.poster, backdrop: one.backdrop, rating: one.rating, genreIDs: [], date: one.date))
            var all = about.object ?? [:]
            all["genres"] = .string(one.genres.joined(separator: " / ")); all["genreList"] = .array(one.genres.map(JSONValue.string))
            all["originalName"] = .string(one.originalName); all["tagline"] = text(one.tagline); all["date"] = text(one.date); all["status"] = text(one.status)
            all["minutes"] = one.runtime.map(JSONValue.number) ?? .null; all["votes"] = .number(Double(one.voteCount))
            all["countries"] = .array(one.countries.map(JSONValue.string)); all["networks"] = .array(one.networks.map(JSONValue.string))
            all["logo"] = named.name(one.logo)
            all["studios"] = .array((one.studios ?? []).map { .object(["name": .string($0.name), "poster": named.name($0.logo)]) })
            all["stills"] = .array((one.stills ?? []).prefix(40).map { .object(["poster": named.name($0), "backdrop": named.name($0)]) })
            all["cast"] = .array(one.cast.prefix(60).map { person($0.id, $0.name, $0.role, $0.profile) })
            all["crew"] = .array(one.crew.prefix(40).map { person($0.id, $0.name, $0.role, $0.profile) })
            all["seasons"] = .array(one.seasons.map { .object(["number": .number(Double($0.number)), "name": .string($0.name), "count": .number(Double($0.episodeCount)), "year": number($0.year), "poster": named.name($0.poster)]) })
            all["related"] = .array((one.recommendations ?? []).map(item))
            return .object(all)
        case "explore.season":
            let (kind, id) = try title(asked(options))
            guard kind == .tv, let number = options["season"]?.int else { throw Refusal("explore.season needs a series' id and a season's number.") }
            let found = try await TMDBMatch.details(kind, id: id, season: number).season
            return list((found?.episodes ?? []).map { one in
                .object(["number": .number(Double(one.number)), "name": .string(one.name), "overview": .string(one.overview), "date": text(one.airDate), "minutes": one.runtime.map(JSONValue.number) ?? .null,
                         "rating": one.rating.flatMap { $0 > 0 ? .number($0) : nil } ?? .null, "poster": named.name(one.still), "backdrop": named.name(one.still)])
            }, ["name": .string(found?.name ?? ""), "overview": .string(found?.overview ?? ""), "poster": named.name(found?.poster)])
        case "explore.people":
            guard words.isEmpty else { return list(try await TMDBCatalog.search(query: words, kind: .person, page: page).people.map { person($0.id, $0.name, $0.department, $0.profile) }) }
            return list(try await TMDBCatalog.collections().people.map { person($0.id, $0.name, nil, $0.profile) })
        case "explore.person":
            let key = asked(options)
            guard key.hasPrefix("person/"), let id = Int(key.dropFirst(7)) else { throw Refusal("“\(key)” isn't a person: their id is that of someone in cast, crew or explore.people.") }
            let one = try await TMDBCatalog.person(id)
            return .object((person(one.id, one.name, one.department, one.profile).object ?? [:]).merging(["overview": .string(one.biography), "birthday": text(one.birthday), "birthplace": text(one.birthplace),
                "items": .array(one.works.prefix(100).map { work in .object((item(work.item).object ?? [:]).merging(["role": text(work.roles.joined(separator: " / "))]) { $1 }) })]) { $1 })
        case "music.search":
            guard let store, !store.hiddenSections.contains(.music) else { return list([]) }
            guard !words.isEmpty else { throw Refusal("music.search needs a query.") }
            let asked = options["kind"]?.string ?? "songs"
            guard let kind = MusicSearchKind.filters.first(where: { $0.rawValue == asked }) else { throw Refusal("There is no kind “\(asked)”: songs, artists, albums or playlists.") }
            // One for each question: two asked together don't end each other.
            let model = MusicSearchModel(kind: kind)
            model.search(words, kind: kind, immediately: true)
            try await Task.sleep(for: .milliseconds(300))
            for _ in 0..<60 where model.busy { try await Task.sleep(for: .milliseconds(250)) }
            guard kind.collectionKind != nil else {
                let tracks = Array(model.results.prefix(100))
                return list(songs(tracks, "found/\(asked)/\(words)") { [weak store] in store?.music.play(MusicQueue(tracks: tracks, start: $0)) })
            }
            return list(model.collections.prefix(60).map { one in
                let id = "collection/" + one.id
                opens[id] = { [weak self] in self?.push(Route { AnyView(MusicCollectionView(collection: one)) }) }
                return .object(["id": .string(id), "name": .string(ContentText.display(one.title)), "artist": text(one.subtitle), "kind": .string(one.kind.rawValue), "count": number(one.trackCount), "year": text(one.year), "poster": named.name(one.artwork)])
            })
        case "page.items":
            let from = max(0, options["from"]?.int ?? 0)
            guard let more else { throw Refusal("page.items is for a book's or a comic's page.") }
            return .object(["items": rows(more(from), "row", from: from, open: openRow)])
        case _ where Self.here.contains(name): return list([])
        default: throw unknown(name)
        }
    }
    private func unknown(_ name: String) -> Refusal { Refusal("There is no question “\(name)”. The questions are: \((Self.away + Self.here).joined(separator: ", ")).") }

    // MARK: Samples

    /// The same questions in a picture or a trial of a layout: nothing of the viewer's.
    private func sampled(_ name: String, _ options: [String: JSONValue], _ samples: LayoutSamples) -> JSONValue {
        let titles = samples.titles.map(item), songs = rows(samples.rows(), "list/songs") { _ in }.array ?? [], people = samples.books.map { person(nil, $0.author, L10n.text("Actor"), nil) }
        func turned(_ by: Int) -> [JSONValue] { titles.isEmpty ? [] : Array(titles[(by % titles.count)...] + titles[..<(by % titles.count)]) }
        switch name {
        case "music.now": return .object(["song": songs.first ?? .null, "playing": .bool(true), "duration": .number(200), "saved": .bool(true), "items": .array(Array(songs.dropFirst()))])
        case "music.search" where options["kind"] == nil || options["kind"] == .string("songs"), "music.recent", "music.liked", "music.playlist": return list(songs, ["name": .string(L10n.text("Liked Songs")), "count": .number(Double(songs.count))])
        case "music.playlists", "music.search": return list(samples.songs.enumerated().map { .object(["id": .string("list/albums/\($0)"), "name": .string($1.name), "artist": .string($1.author), "count": .number(12), "poster": named.name($1.cover)]) })
        case "books.shelf", "comics.shelf": return list(samples.volumes.map(volume), ["count": .number(Double(samples.volumes.count))])
        case "live.favorites", "live.recent": return list((1...6).map { .object(["id": .string("sample/channel/\($0)"), "name": .string(L10n.text("Live TV") + " \($0)"), "group": .string(""), "kind": .string("live"), "poster": .null]) })
        case "watch.history", "watch.continue", "downloads.list":
            return list(turned(1).enumerated().map { index, one in .object((one.object ?? [:]).merging(["episode": .string(L10n.text("Episode %lld", index + 1)), "source": .string(""), "status": .string("completed"), "size": .number(7e8), "progress": .number(0.2 + Double(index % 5) * 0.15), "position": .number(600), "duration": .number(1500)]) { $1 }) })
        case "item.saved": return .object(["saved": .bool(true)])
        case "app.sections": return list([AppSection.home, .discover, .live, .music, .manga, .novels, .settings].map { .object(["id": .string("section/" + AgentNavigator.name($0)), "name": .string($0.title), "icon": .string($0.icon)]) })
        case "explore.people": return list(people)
        case "explore.person": return .object((people.first?.object ?? [:]).merging(["overview": .string(LayoutSamples.overview), "birthday": .null, "birthplace": .null, "items": .array(titles)]) { $1 })
        case "explore.season": return list(titles.enumerated().map { index, one in .object((one.object ?? [:]).merging(["number": .number(Double(index + 1)), "minutes": .number(45), "date": .string("2026-01-01")]) { $1 }) }, ["name": .string(""), "overview": .string(""), "poster": .null])
        case "explore.title":
            let id = asked(options), one = titles.first { $0.object?["id"]?.string == id } ?? titles.first
            var all = one?.object ?? [:]
            for key in ["genreList", "countries", "networks", "studios", "seasons"] { all[key] = .array([]) }
            for key in ["tagline", "status", "logo"] { all[key] = .null }
            all["originalName"] = all["name"] ?? .null; all["minutes"] = .number(15); all["votes"] = .number(1200); all["date"] = .string("2026-01-01")
            all["stills"] = .array(titles.map { let picture = $0.object?["backdrop"] ?? .null; return .object(["poster": picture, "backdrop": picture]) })
            all["cast"] = .array(people); all["crew"] = .array(people); all["related"] = .array(turned(2))
            return .object(all)
        default: return list(turned(options["list"]?.string?.count ?? 0), ["page": .number(1), "pages": .number(1)])
        }
    }
}

/// What the scripts of a layout keep for themselves (`page.save`), for all of its pages and after a restart: a colour that was
/// chosen, a list that was folded. On this device only.
@MainActor @Observable final class LayoutNotes {
    static let shared = LayoutNotes()
    private var notes: [String: [String: JSONValue]] = [:]
    private static let most = 20_000
    /// Of the layout in use.
    var now: [String: JSONValue] {
        guard let id = PlayerLayoutLibrary.shared.chosen else { return [:] }
        return notes[id] ?? Self.read(id)
    }
    /// `text`: an object whose values are kept; null lets go of one.
    func save(_ text: String) {
        guard let id = PlayerLayoutLibrary.shared.chosen else { return }
        let kept = Self.merged(now, text)
        guard let data = try? JSONEncoder().encode(kept), data.count <= Self.most else { return }
        notes[id] = kept
        UserDefaults.standard.set(data, forKey: PlayerLayoutLibrary.notesKey(id))
    }
    static func merged(_ notes: [String: JSONValue], _ text: String) -> [String: JSONValue] {
        let new = (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))?.object ?? [:]
        return notes.merging(new) { $1 }.filter { $0.value != .null }
    }
    private static func read(_ id: String) -> [String: JSONValue] { UserDefaults.standard.data(forKey: PlayerLayoutLibrary.notesKey(id)).flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) } ?? [:] }
}
#endif
