import SwiftUI
import TVCore

/// Live TV, music, novels and manga. A section the app hides (the App Store build's Music before a subscription,
/// Manga and Novels without source lists) has no tools: they are left out of the list and refuse if called.
@MainActor enum MediaTools {
    static func make(_ context: AgentToolContext) -> [AppTool] {
        var tools: [AppTool] = []
        if context.isAvailable(.live) { tools += live(context) }
        if context.isAvailable(.music) { tools += music(context) }
        if context.isAvailable(.novels) { tools += novels(context) }
        if context.isAvailable(.manga) { tools += manga(context) }
        return tools
    }

    // MARK: Live TV

    static func liveID(_ source: LiveSource) -> String { "l_" + AgentToolKit.digest(source.id).prefix(10) }

    private static func live(_ context: AgentToolContext) -> [AppTool] {
        let store = context.store
        func source(_ id: String) throws -> LiveSource {
            try context.require(.live)
            guard let source = store.liveSources.first(where: { liveID($0) == id }) else {
                throw AgentToolError("No live playlist has the id `\(id)`. Call live_list without a playlist.")
            }
            return source
        }
        func channels(_ source: LiveSource) async throws -> [Channel] {
            let key = liveID(source)
            if let cached = context.playlists[key], Date().timeIntervalSince(cached.at) < 600 { return cached.channels }
            let playlist = try await AgentToolKit.withTimeout(30, "The playlist") { try await HTTPClient().playlist(source) }
            context.playlists[key] = (playlist.channels, playlist.guide, Date())
            return playlist.channels
        }
        return [
            AppTool("live_list", .read, """
                Without playlist_id: the viewer's live TV playlists. With one: its channels (name, group), \
                optionally only those matching query or in group, with a channel number for live_play.
                """, Schema.object([
                    "playlist_id": Schema.string("A playlist id from live_list."),
                    "query": Schema.string("Only channels whose name contains this text."),
                    "group": Schema.string("Only channels in this group."),
                ])) { args in
                    try context.require(.live)
                    guard let id = try args.string("playlist_id") else {
                        let items = store.liveSources.map { JSONValue.obj(["playlist_id": .str(liveID($0)), "name": .str($0.name)]) }
                        return .capped("playlists", items, limit: 30)
                    }
                    let all = try await channels(try source(id))
                    let query = try args.string("query"), group = try args.string("group")
                    let matching = all.enumerated().filter { _, channel in
                        (query.map { channel.name.localizedCaseInsensitiveContains($0) } ?? true) && (group.map { channel.group == $0 } ?? true)
                    }
                    var groups: [String] = []
                    for channel in all where !groups.contains(channel.group) { groups.append(channel.group) }
                    let result = JSONValue.capped("channels", matching.map { index, channel in
                        .obj(["channel": .num(index + 1), "name": .str(channel.name), "group": .text(channel.group)])
                    }, limit: 30, extra: ["total": .num(all.count), "groups": .list(groups.prefix(30).map { .str($0) })])
                    // A search's channels are cards to tap; a whole playlist isn't.
                    guard query != nil || group != nil else { return result }
                    return AgentCard.attach(matching.prefix(30).map { index, channel in
                        AgentCard(id: "\(id)/\(index + 1)", title: channel.name, subtitle: channel.group.isEmpty ? nil : channel.group,
                                  poster: channel.logo, play: ["playlist_id": .str(id), "channel": .num(index + 1)],
                                  action: "live_play", symbol: "tv", square: true)
                    }, to: result)
                },

            AppTool("live_play", .read, """
                Plays a live channel of a playlist, by its number from live_list or its name.
                """, Schema.object([
                    "playlist_id": Schema.string("A playlist id from live_list."),
                    "channel": Schema.numberOrText("The channel's number from live_list, or its name."),
                ], required: ["playlist_id", "channel"])) { args in
                    let source = try source(try args.requiredString("playlist_id"))
                    let all = try await channels(source)
                    let value = args.values["channel"] ?? .null
                    let channel: Channel?
                    if case .number(let number) = value { channel = all.indices.contains(Int(number) - 1) ? all[Int(number) - 1] : nil }
                    else if let name = value.string {
                        channel = all.first { $0.name == name } ?? Int(name).flatMap { all.indices.contains($0 - 1) ? all[$0 - 1] : nil }
                            ?? all.first { $0.name.localizedCaseInsensitiveContains(name) }
                    } else { channel = nil }
                    guard let channel else { throw AgentToolError("No such channel in this playlist.") }
                    let addresses = LiveGuide.addresses(for: source, playlist: context.playlists[liveID(source)]?.guide, in: store)
                    let guide = LiveGuide(addresses: addresses, context: GuideRequestContext(sourceID: source.id, origin: source.url, headers: source.headers))
                    guide?.load(all)
                    store.watch(channel, in: LiveLineup(title: source.name, channels: all), guide: guide)
                    return .obj(["playing": .str(channel.name), "playlist": .str(source.name)])
                },
        ]
    }

    // MARK: Music

    /// What `music_search` looks for: songs, an artist's songs, albums or playlists, as Music's search chips do.
    private static let musicKinds: [String: MusicSearchKind] = ["songs": .songs, "artists": .artists, "albums": .albums, "playlists": .playlists]

    private static func music(_ context: AgentToolContext) -> [AppTool] {
        let store = context.store
        func collection(_ id: String) throws -> MusicCollection {
            guard let collection = context.collections[id] else {
                throw AgentToolError("Unknown album or playlist `\(id)`; search first with music_search and kind albums or playlists.")
            }
            return collection
        }
        /// A song by id: one a music search found, a music favorite, or one already in the viewer's playlists.
        func track(_ id: String) throws -> MusicTrack {
            if let track = context.tracks[id] { return track }
            for case .music(let track) in store.favorites.items where track.id == id { return track }
            for playlist in store.playlists.playlists {
                if let track = playlist.tracks.first(where: { $0.id == id }) { return track }
            }
            throw AgentToolError("Unknown track `\(id)`; search first with music_search.")
        }
        /// The songs of an album or catalog playlist from music_search.
        func collectionSongs(_ found: MusicCollection) async throws -> [MusicTrack] {
            guard let source = context.musicSearch.source(for: found.platform) else {
                throw AgentToolError("Its catalog can't list the songs of `\(found.title)`.")
            }
            let tracks = try await AgentToolKit.withTimeout(30, "The album") { try await source.tracks(of: found) }
            guard !tracks.isEmpty else { throw AgentToolError("`\(found.title)` lists no songs.") }
            return tracks
        }
        /// One of the viewer's own playlists (My Playlists).
        func ownPlaylist(_ id: String) throws -> MusicPlaylist {
            guard let playlist = store.playlists.playlist(id) else {
                throw AgentToolError("No playlist of the viewer's has the id `\(id)`. Call music_playlists.")
            }
            return playlist
        }
        /// The songs `track_ids` names, in order, then those of `collection_id`; for a playlist to make or grow.
        func requestedSongs(_ args: AgentArguments) async throws -> [MusicTrack] {
            var songs = try (args.strings("track_ids") ?? []).prefix(200).map(track)
            if let id = try args.string("collection_id") { songs += try await collectionSongs(try collection(id)) }
            guard !songs.isEmpty else { throw AgentToolError("Give track_ids (from music_search) or a collection_id.") }
            return songs
        }
        /// What a confirmation shows of the songs it adds: the first few, one per line.
        func songList(_ args: AgentArguments) -> String? {
            let found = ((try? args.strings("track_ids")) ?? []).compactMap { try? track($0) }
            var lines = found.prefix(8).map { song in
                song.artists.isEmpty ? song.title : song.title + " – " + song.artists.joined(separator: ", ")
            }
            if found.count > 8 { lines.append("…") }
            if let id = try? args.string("collection_id"), let album = context.collections[id] { lines.append(album.title) }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }
        func playlistCard(_ playlist: MusicPlaylist) -> AgentCard {
            AgentCard(id: playlist.id, title: playlist.name, subtitle: MusicCount.songs(playlist.tracks.count),
                      poster: playlist.tracks.first?.artwork, play: ["playlist_id": .str(playlist.id)], action: "music_open",
                      symbol: "music.note.list", square: true)
        }
        return [
            AppTool("music_search", .read, """
                Searches Music as its search page does. Songs (the default) and an artist's songs come back with a track_id \
                for music_play; albums and playlists with a collection_id for music_open (its page) or music_play (all of it).
                """, Schema.object([
                    "query": Schema.string("Song, artist, album or playlist."),
                    "kind": Schema.string("What to find (default songs).", enum: ["songs", "artists", "albums", "playlists"]),
                ], required: ["query"])) { args in
                    try context.require(.music)
                    let query = try args.requiredString("query")
                    let kind = try args.string("kind").map { name in
                        guard let kind = musicKinds[name] else { throw AgentToolError("kind is songs, artists, albums or playlists.") }
                        return kind
                    } ?? .songs
                    let model = context.musicSearch
                    model.search(query, kind: kind, immediately: true)
                    try await Task.sleep(for: .milliseconds(300))
                    let deadline = Date().addingTimeInterval(20)
                    while model.busy, Date() < deadline { try await Task.sleep(for: .milliseconds(250)) }
                    let still: JSONValue? = model.busy ? .bool(true) : nil
                    if kind.collectionKind != nil {
                        for found in model.collections { context.collections[found.id] = found }
                        let items = model.collections.map { found in
                            JSONValue.obj(["collection_id": .str(found.id), "kind": .str(found.kind.rawValue), "title": .str(found.title),
                                           "by": .text(found.subtitle), "songs": found.trackCount.map { .num($0) }, "year": .text(found.year),
                                           "catalog": .str(found.platform.name)])
                        }
                        let cards = model.collections.prefix(20).map { found in
                            AgentCard(id: found.id, title: found.title, subtitle: found.subtitle, poster: found.artwork,
                                      play: ["collection_id": .str(found.id)], action: "music_open",
                                      symbol: found.kind == .album ? "square.stack" : "music.note.list", square: true)
                        }
                        return AgentCard.attach(cards, to: .capped("collections", items, limit: 20, extra: ["query": .str(query), "still_searching": still]))
                    }
                    for track in model.results { context.tracks[track.id] = track }
                    let items = model.results.map { track in
                        JSONValue.obj(["track_id": .str(track.id), "title": .str(track.title), "artists": .text(track.artists.joined(separator: ", ")),
                                       "album": .text(track.album), "seconds": track.duration.map { .num(Int($0)) }])
                    }
                    let cards = model.results.prefix(20).map { track in
                        AgentCard(id: track.id, title: track.title, subtitle: track.artists.joined(separator: ", "), poster: track.artwork,
                                  play: ["track_ids": .list([.str(track.id)])], action: "music_play", symbol: "music.note", square: true)
                    }
                    return AgentCard.attach(cards, to: .capped("tracks", items, limit: 20, extra: ["query": .str(query), "still_searching": still]))
                },

            AppTool("music_open", .read, """
                Opens an album or playlist from music_search, or one of the viewer's own playlists (playlist_id), on its \
                page in Music, where the viewer sees its songs.
                """, Schema.object([
                    "collection_id": Schema.string("A collection id from music_search."),
                    "playlist_id": Schema.string("One of the viewer's playlists, from music_playlists."),
                ])) { args in
                    try context.require(.music)
                    if let id = try args.string("playlist_id") {
                        let playlist = try ownPlaylist(id)
                        try await AgentNavigator.push(Route { AnyView(MusicPlaylistView(id: playlist.id)) }, in: .music, store: store)
                        return .obj(["opened": .str(playlist.name), "kind": .str("my_playlist")])
                    }
                    let found = try collection(try args.requiredString("collection_id"))
                    try await AgentNavigator.push(Route { AnyView(MusicCollectionView(collection: found)) }, in: .music, store: store)
                    return .obj(["opened": .str(found.title), "kind": .str(found.kind.rawValue)])
                },

            AppTool("music_play", .read, """
                Plays songs from music_search (or music favorites) in the music player; several make a queue in order. \
                With a collection_id instead, plays that whole album or playlist in order; with a playlist_id, one of the \
                viewer's own playlists.
                """, Schema.object([
                    "track_ids": Schema.strings("Track ids, played in this order."),
                    "collection_id": Schema.string("An album or playlist from music_search, played from its first song."),
                    "playlist_id": Schema.string("One of the viewer's playlists, from music_playlists."),
                ])) { args in
                    try context.require(.music)
                    let tracks: [MusicTrack]
                    var from: String?
                    if let id = try args.string("playlist_id") {
                        let playlist = try ownPlaylist(id)
                        guard !playlist.tracks.isEmpty else { throw AgentToolError("`\(playlist.name)` has no songs yet.") }
                        tracks = playlist.tracks
                        from = playlist.name
                    } else if let id = try args.string("collection_id") {
                        let found = try collection(id)
                        tracks = try await collectionSongs(found)
                        from = found.title
                    } else {
                        tracks = try (args.strings("track_ids") ?? []).prefix(100).map(track)
                    }
                    guard let first = tracks.first else { throw AgentToolError("Give track_ids, a collection_id or a playlist_id.") }
                    let queue = MusicQueue.window(tracks)
                    if tracks.count == 1 { store.music.play(first) } else { store.music.play(queue) }
                    return .obj(["playing": .str(first.title), "queued": .num(queue.tracks.count), "from": from.map { .str($0) }])
                },

            // The viewer's own playlists (#1568), which the assistant can make and fill: "make me a playlist of…".
            AppTool("music_playlists", .read, """
                The viewer's own playlists (My Playlists in Music), newest first: name, how many songs, and a playlist_id \
                for music_playlist_add, music_open and music_play. With playlist_id, that playlist's songs (track ids) too.
                """, Schema.object([
                    "playlist_id": Schema.string("List this playlist's songs."),
                ])) { args in
                    try context.require(.music)
                    if let id = try args.string("playlist_id") {
                        let playlist = try ownPlaylist(id)
                        let items = playlist.tracks.map { track in
                            JSONValue.obj(["track_id": .str(track.id), "title": .str(track.title), "artists": .text(track.artists.joined(separator: ", "))])
                        }
                        return AgentCard.attach([playlistCard(playlist)], to: .capped("tracks", items, limit: 50, extra: ["playlist_id": .str(playlist.id), "name": .str(playlist.name)]))
                    }
                    let all = store.playlists.playlists
                    let items = all.map { playlist in
                        JSONValue.obj(["playlist_id": .str(playlist.id), "name": .str(playlist.name), "songs": .num(playlist.tracks.count)])
                    }
                    return AgentCard.attach(all.prefix(20).map(playlistCard), to: .capped("playlists", items, limit: 30))
                },

            AppTool("music_playlist_create", .change, """
                Makes a new playlist in the viewer's My Playlists, holding songs in the order given: track_ids from \
                music_search (or music favorites or another playlist), and/or a collection_id to copy an album's or a \
                catalog playlist's songs. To build one from a mood, a theme or a list of songs, music_search each song \
                (kind songs), take the best match's track_id, and pass them all here in one call. Songs can be added later \
                with music_playlist_add; music_open shows it.
                """, Schema.object([
                    "name": Schema.string("The playlist's name, in the viewer's language."),
                    "track_ids": Schema.strings("Track ids, in playlist order (at most 200)."),
                    "collection_id": Schema.string("An album or playlist from music_search whose songs it copies."),
                ], required: ["name"]), summary: { args in
                    let name = ((try? args.string("name")) ?? nil) ?? ""
                    return (L10n.text("Create the playlist “%@”?", name), songList(args))
                }) { args in
                    try context.require(.music)
                    let name = try args.requiredString("name")
                    let songs = try await requestedSongs(args)
                    let playlist = store.playlists.create(name: name, fallback: L10n.text("Untitled Playlist"), tracks: songs)
                    return AgentCard.attach([playlistCard(playlist)], to: .obj([
                        "created": .str(playlist.name), "playlist_id": .str(playlist.id), "songs": .num(playlist.tracks.count),
                    ]))
                },

            AppTool("music_playlist_add", .change, """
                Adds songs to the top of one of the viewer's playlists: track_ids from music_search (or favorites), and/or \
                a collection_id to add an album's or a catalog playlist's songs. Songs already in it are skipped.
                """, Schema.object([
                    "playlist_id": Schema.string("A playlist from music_playlists or music_playlist_create."),
                    "track_ids": Schema.strings("Track ids, in order (at most 200)."),
                    "collection_id": Schema.string("An album or playlist from music_search whose songs it adds."),
                ], required: ["playlist_id"]), summary: { args in
                    let name = ((try? args.string("playlist_id")) ?? nil).flatMap { store.playlists.playlist($0)?.name } ?? ""
                    return (L10n.text("Add songs to “%@”?", name), songList(args))
                }) { args in
                    try context.require(.music)
                    let playlist = try ownPlaylist(try args.requiredString("playlist_id"))
                    let songs = try await requestedSongs(args)
                    let added = store.playlists.add(songs, to: playlist.id)
                    let now = store.playlists.playlist(playlist.id) ?? playlist
                    return AgentCard.attach([playlistCard(now)], to: .obj([
                        "playlist": .str(now.name), "added": .num(added), "already_there": .num(songs.count - added), "songs": .num(now.tracks.count),
                    ]))
                },
        ]
    }

    // MARK: Novels

    private static func novelID(_ book: NovelBook) -> String { AgentToolKit.encodeID("n", [book.sourceKey, book.url]) }

    private static func novels(_ context: AgentToolContext) -> [AppTool] {
        let store = context.store
        return [
            AppTool("novels_search", .read, """
                Searches the viewer's novel (book) sources for a title or author; books found on several sources are \
                merged. Returns a book_id for novels_open.
                """, Schema.object([
                    "query": Schema.string("Title or author."),
                    "wait_seconds": Schema.integer("How long to wait for sources (default 15).", minimum: 3, maximum: 30),
                ], required: ["query"])) { args in
                    try context.require(.novels)
                    let query = try args.requiredString("query")
                    let wait = try args.int("wait_seconds", in: 3...30, default: 15)
                    let sources = NovelStore.shared.searchScope
                    guard !sources.isEmpty else { throw AgentToolError("No book sources can search.") }
                    var hits: [NovelSearchHit] = [], answered = 0
                    let deadline = Date().addingTimeInterval(Double(wait))
                    let stream = NovelBooks.search(query, in: sources)
                    let collect = Task { @MainActor in
                        for await answer in stream {
                            answered += 1
                            if case .success(let books) = answer.result { NovelBooks.merge(books, into: &hits, keyword: query) }
                            if Date() >= deadline { break }
                        }
                    }
                    while Date() < deadline, answered < sources.count { try await Task.sleep(for: .milliseconds(250)) }
                    collect.cancel()
                    for hit in hits { context.books[novelID(hit.book)] = hit }
                    let items = hits.map { hit in
                        JSONValue.obj(["book_id": .str(novelID(hit.book)), "title": .str(hit.book.name), "author": .text(hit.book.author),
                                       "sources": .num(hit.books.count), "intro": .text(AgentToolKit.clip(hit.book.intro, 120))])
                    }
                    let cards = hits.prefix(20).map { hit in
                        AgentCard(id: novelID(hit.book), title: hit.book.name, subtitle: hit.book.author.isEmpty ? nil : hit.book.author,
                                  poster: AgentToolKit.webURL(hit.book.cover), play: ["book_id": .str(novelID(hit.book))],
                                  action: "novels_open", symbol: "text.book.closed")
                    }
                    return AgentCard.attach(cards, to: .capped("books", items, limit: 20, extra: ["sources_answered": .num(answered), "sources_total": .num(sources.count)]))
                },

            AppTool("novels_open", .read, """
                Opens a book from novels_search on its page in Novels, where the viewer reads it.
                """, Schema.object([
                    "book_id": Schema.string("A book id from novels_search."),
                ], required: ["book_id"])) { args in
                    try context.require(.novels)
                    let id = try args.requiredString("book_id")
                    guard let hit = context.books[id] else { throw AgentToolError("Unknown book `\(id)`; search first with novels_search.") }
                    try await AgentNavigator.push(Route { AnyView(NovelDetailView(book: hit.book, alternatives: hit.books)) }, in: .novels, store: store)
                    return .obj(["opened": .str(hit.book.name)])
                },
        ]
    }

    // MARK: Manga

    private static func mangaID(_ comic: MangaComic) -> String { AgentToolKit.encodeID("m", [comic.sourceKey, comic.id]) }

    private static func manga(_ context: AgentToolContext) -> [AppTool] {
        let store = context.store
        return [
            AppTool("manga_search", .read, """
                Searches the viewer's comic (manga) sources for a title. Returns a comic_id for manga_open.
                """, Schema.object([
                    "query": Schema.string("The title."),
                ], required: ["query"])) { args in
                    try context.require(.manga)
                    let query = try args.requiredString("query")
                    let sources = MangaStore.shared.sources
                    guard !sources.isEmpty else { throw AgentToolError("No comic sources are installed.") }
                    var found: [JSONValue] = [], cards: [AgentCard] = [], failures = 0
                    // Every source at once, each with its own time limit.
                    let searches = sources.prefix(12).map { source in
                        Task { () -> (String, [MangaComic]?) in
                            do {
                                let comics = try await AgentToolKit.withTimeout(20, "The source") {
                                    try await MangaRuntime.shared.holding(source.key) { () async throws -> [MangaComic] in
                                        let info = try await MangaRuntime.shared.info(source.key)
                                        guard info.canSearch else { return [MangaComic]() }
                                        return try await MangaRuntime.shared.search(source.key, keyword: query,
                                                                                    options: MangaOptionRows.defaults(info.searchOptions).map(Optional.some), cursor: nil).comics
                                    }
                                }
                                return (source.name, comics)
                            } catch { return (source.name, nil) }
                        }
                    }
                    for search in searches {
                        let (name, comics) = await search.value
                        guard let comics else { failures += 1; continue }
                        for comic in comics.prefix(5) {
                            context.comics[mangaID(comic)] = comic
                            found.append(.obj(["comic_id": .str(mangaID(comic)), "title": .str(comic.title), "source": .str(name),
                                               "subtitle": .text(AgentToolKit.clip(comic.subtitle, 60))]))
                            cards.append(AgentCard(id: mangaID(comic), title: comic.title, subtitle: name, poster: AgentToolKit.webURL(comic.cover),
                                                   play: ["comic_id": .str(mangaID(comic))], action: "manga_open", symbol: "book"))
                        }
                    }
                    return AgentCard.attach(Array(cards.prefix(30)), to: .capped("comics", found, limit: 30, extra: ["failed_sources": failures > 0 ? .num(failures) : nil]))
                },

            AppTool("manga_open", .read, """
                Opens a comic from manga_search on its page in Manga, where the viewer reads it.
                """, Schema.object([
                    "comic_id": Schema.string("A comic id from manga_search."),
                ], required: ["comic_id"])) { args in
                    try context.require(.manga)
                    let id = try args.requiredString("comic_id")
                    guard let comic = context.comics[id] else { throw AgentToolError("Unknown comic `\(id)`; search first with manga_search.") }
                    try await AgentNavigator.push(Route { AnyView(MangaDetailView(comic: comic)) }, in: .manga, store: store)
                    return .obj(["opened": .str(comic.title)])
                },
        ]
    }
}
