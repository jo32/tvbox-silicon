import SwiftUI
import TVCore

/// The viewer's library: playback history, favorites and downloads.
@MainActor enum LibraryTools {
    static func make(_ context: AgentToolContext) -> [AppTool] {
        let store = context.store
        return [
            AppTool("history_list", .read, """
                The viewer's playback history, most recent first: title, episode, progress and when, with a \
                history_id for play (resumes it) and history_remove, and the video_id where the source is still there.
                """, Schema.object([
                    "query": Schema.string("Only titles containing this text."),
                    "limit": Schema.integer("How many (default 20).", minimum: 1, maximum: 30),
                ])) { args in try historyList(args, store) },

            AppTool("history_remove", .destructive, """
                Removes titles from the viewer's playback history (their progress is lost).
                """, Schema.object([
                    "history_ids": Schema.strings("Ids from history_list."),
                ], required: ["history_ids"]), summary: { args in
                    let entries = ((try? args.strings("history_ids")) ?? []).compactMap { historyEntry($0, store) }
                    return (L10n.text("Remove %@ from history?", names(entries.map(\.context.videoName))), nil)
                }) { args in
                    let ids = try args.strings("history_ids") ?? []
                    guard !ids.isEmpty else { throw AgentToolError("Give at least one id in `history_ids`.") }
                    let entries = try ids.map { id in
                        guard let entry = historyEntry(id, store) else { throw AgentToolError("No history entry has the id `\(id)`.") }
                        return entry
                    }
                    store.removeHistory(Set(entries.map(\.id)))
                    return .obj(["removed": .list(entries.map { .str($0.context.videoName) })])
                },

            AppTool("history_clear", .destructive, """
                Clears what the viewer watched in the last hour, 3 hours, 12 hours or day from their playback \
                history, as History's Clear Recent History does (their progress is lost). history_remove takes \
                particular titles instead.
                """, Schema.object([
                    "span": Schema.string("How far back.", enum: ["hour", "3_hours", "12_hours", "day"]),
                ], required: ["span"]), summary: { args in
                    let span = clearSpan((try? args.string("span")) ?? nil)
                    let entries = span.map { recent(store, $0) } ?? []
                    // History's own menu item ("Clear the Last Day") and what it takes away.
                    return (span.map { L10n.text($0.title) } ?? L10n.text("Allow the assistant to use %@?", "history_clear"),
                            entries.isEmpty ? nil : names(entries.map(\.context.videoName)))
                }) { args in
                    guard let span = clearSpan(try args.requiredString("span")) else {
                        throw AgentToolError("`span` must be hour, 3_hours, 12_hours or day.")
                    }
                    let entries = recent(store, span)
                    guard !entries.isEmpty else { return .obj(["removed": .list([]), "note": .str("Nothing was watched in that time.")]) }
                    store.removeHistory(Set(entries.map(\.id)), since: Date().addingTimeInterval(-span.seconds))
                    return .obj(["removed": .list(entries.map { .str($0.context.videoName) })])
                },

            AppTool("favorites_list", .read, """
                The viewer's favorites: videos, episodes, live channels, songs and cloud files, pinned ones first, \
                then newest first, with a favorite_id for play, favorites_remove and favorites_organize, and the \
                folders each is in. Also lists the viewer's folders.
                """, Schema.object([
                    "kind": Schema.string("Only this kind.", enum: ["video", "episode", "live", "music", "cloud"]),
                    "query": Schema.string("Only names containing this text."),
                    "folder_id": Schema.string("Only the favorites in this folder (folder ids are in every answer)."),
                ])) { args in try favoritesList(args, context) },

            AppTool("favorites_add", .change, """
                Adds a video (video_id from search_videos or video_details) to the viewer's favorites.
                """, Schema.object([
                    "video_id": Schema.string("A video id."),
                ], required: ["video_id"]), summary: { args in
                    guard let title = context.title(ofVideo: try? args.string("video_id")) else { return (L10n.text("Allow the assistant to use %@?", "favorites_add"), nil) }
                    return (L10n.text("Add “%@” to Favorites?", title), nil)
                }) { args in try await addFavorite(args, context) },

            AppTool("favorites_remove", .change, """
                Removes items from the viewer's favorites.
                """, Schema.object([
                    "favorite_ids": Schema.strings("Ids from favorites_list."),
                ], required: ["favorite_ids"]), summary: { args in
                    let items = ((try? args.strings("favorite_ids")) ?? []).compactMap { favorite($0, store) }
                    return (L10n.text("Remove %@ from Favorites?", names(items.map(title))), nil)
                }) { args in
                    let ids = try args.strings("favorite_ids") ?? []
                    guard !ids.isEmpty else { throw AgentToolError("Give at least one id in `favorite_ids`.") }
                    let items = try ids.map { id in
                        guard let item = favorite(id, store) else { throw AgentToolError("No favorite has the id `\(id)`.") }
                        return item
                    }
                    for item in items where store.favorites.contains(item) { store.favorites.toggle(item) }
                    return .obj(["removed": .list(items.map { .str(title($0)) })])
                },

            AppTool("favorites_organize", .change, """
                Organizes the viewer's favorites as the Favorites page does: pin or unpin favorites (pinned ones \
                come first), and folders: create_folder (a name, optionally with favorite_ids), rename_folder, \
                delete_folder (its favorites stay favorites), add_to_folder and remove_from_folder. favorites_list \
                gives the folder_ids and each favorite's folders.
                """, Schema.object([
                    "action": Schema.string("What to do.", enum: ["pin", "unpin", "create_folder", "rename_folder", "delete_folder",
                                                                   "add_to_folder", "remove_from_folder"]),
                    "favorite_ids": Schema.strings("Favorites from favorites_list."),
                    "folder_id": Schema.string("The folder, for rename_folder, delete_folder, add_to_folder and remove_from_folder."),
                    "name": Schema.string("The folder's name, for create_folder and rename_folder (at most 40 characters)."),
                ], required: ["action"]), summary: { args in organizeSummary(args, store) }) { args in try organize(args, store) },

            AppTool("downloads_list", .read, """
                The viewer's video downloads: title, episode, status and progress, with a download_id for play \
                (finished ones), downloads_pause and downloads_remove.
                """, Schema.object([
                    "status": Schema.string("Only downloads in this state.", enum: ["active", "paused", "completed", "failed"]),
                ])) { args in try downloadsList(args) },

            AppTool("downloads_start", .change, """
                Downloads episodes of a video to the device, for watching offline. Give video_id, optionally the \
                line, and the episodes (1-based numbers or names; default: the first episode).
                """, Schema.object([
                    "video_id": Schema.string("A video id."),
                    "line": Schema.numberOrText("The line's name or 1-based number (default: the first)."),
                    "episodes": .obj(["type": .str("array"), "items": .object(["type": .array([.str("integer"), .str("string")])]),
                                      "description": .str("Episodes by 1-based number or name; at most 50.")]),
                ], required: ["video_id"]), summary: { args in
                    let title = context.title(ofVideo: try? args.string("video_id")) ?? "?"
                    let count = args.values["episodes"]?.array?.count ?? 1
                    return (L10n.text("Download “%@”?", title), L10n.text("Episodes: %@", String(count)))
                }) { args in try await startDownloads(args, context) },

            AppTool("downloads_pause", .change, """
                Pauses or resumes downloads.
                """, Schema.object([
                    "download_ids": Schema.strings("Ids from downloads_list."),
                    "resume": Schema.boolean("true resumes them instead (default false)."),
                ], required: ["download_ids"])) { args in
                    let resume = try args.bool("resume") ?? false
                    let items = try downloads(args)
                    for item in items { if resume { DownloadLibrary.shared.resume(item.id) } else { DownloadLibrary.shared.pause(item.id) } }
                    return .obj([resume ? "resumed" : "paused": .list(items.map { .str($0.displayName) })])
                },

            AppTool("downloads_remove", .destructive, """
                Deletes downloads and their files from the device.
                """, Schema.object([
                    "download_ids": Schema.strings("Ids from downloads_list."),
                ], required: ["download_ids"]), summary: { args in
                    let items = ((try? args.strings("download_ids")) ?? []).compactMap { DownloadLibrary.shared.item(id: $0) }
                    return (L10n.text("Delete %@ from Downloads?", names(items.map(\.displayName))), nil)
                }) { args in
                    let items = try downloads(args)
                    DownloadLibrary.shared.remove(items.map(\.id))
                    return .obj(["removed": .list(items.map { .str($0.displayName) })])
                },
        ]
    }

    /// “A”, “A, B”, or “A, B and 3 more”, for a confirmation card.
    static func names(_ names: [String]) -> String {
        let quoted = names.map { "“\($0)”" }
        guard quoted.count > 2 else { return quoted.joined(separator: ", ") }
        return L10n.text("%@ and %@ more", quoted.prefix(2).joined(separator: ", "), String(quoted.count - 2))
    }

    // MARK: History

    static func historyID(_ entry: PlaybackHistoryEntry) -> String { "h_" + AgentToolKit.digest(entry.id).prefix(12) }

    static func clearSpan(_ name: String?) -> HistoryClearSpan? {
        switch name {
        case "hour": .hour
        case "3_hours": .threeHours
        case "12_hours": .halfDay
        case "day": .day
        default: nil
        }
    }

    /// The titles whose latest watch was within `span`, as History's Clear Recent History finds them.
    static func recent(_ store: Store, _ span: HistoryClearSpan) -> [PlaybackHistoryEntry] {
        let since = Date().addingTimeInterval(-span.seconds)
        return store.visibleHistory.filter { $0.updatedAt >= since }
    }

    static func historyEntry(_ id: String, _ store: Store) -> PlaybackHistoryEntry? {
        store.visibleHistory.first { historyID($0) == id }
    }

    private static func historyList(_ args: AgentArguments, _ store: Store) throws -> JSONValue {
        let limit = try args.int("limit", in: 1...30, default: 20)
        let query = try args.string("query")
        let entries = store.visibleHistory.filter { entry in
            query.map { entry.context.videoName.localizedCaseInsensitiveContains($0) } ?? true
        }
        let config = store.subscription
        let items: [JSONValue] = entries.map { entry in
            var videoID: String?
            if let config, let site = config.sites.first(where: { $0.origin(or: config.origin) == entry.context.origin && $0.sourceKey == entry.context.sourceKey }) {
                videoID = AgentLookup.videoID(site, origin: config.origin, video: entry.context.videoID)
            }
            return .obj([
                "history_id": .str(historyID(entry)), "title": .str(entry.context.videoName),
                "episode": .text(entry.context.episodeName), "source": .text(entry.context.sourceName),
                "progress": entry.duration > 0 ? .str("\(Int((entry.progress * 100).rounded()))%") : nil,
                "completed": entry.completed ? .bool(true) : nil,
                "watched": .str(AgentLookup.isoDate(entry.updatedAt)),
                "video_id": videoID.map { .str($0) },
            ])
        }
        let cards = entries.prefix(limit).map { entry in
            AgentCard(id: historyID(entry), title: entry.context.videoName,
                      subtitle: entry.context.episodeName.isEmpty ? entry.context.sourceName : entry.context.episodeName,
                      poster: entry.context.poster, posterHeaders: entry.context.posterHeaders,
                      progress: entry.duration > 0 && !entry.completed ? entry.progress : nil, play: ["history_id": .str(historyID(entry))])
        }
        return AgentCard.attach(cards, to: .capped("history", items, limit: limit))
    }

    // MARK: Favorites

    static func favoriteID(_ item: FavoriteItem) -> String { "f_" + AgentToolKit.digest(item.key).prefix(12) }

    static func favorite(_ id: String, _ store: Store) -> FavoriteItem? { store.favorites.items.first { favoriteID($0) == id } }

    static func title(_ item: FavoriteItem) -> String {
        switch item {
        case .live(let channel): channel.name
        case .video(let video): video.videoName
        case .episode(let episode): episode.video.videoName + " · " + episode.episodeName
        case .music(let track): track.title
        case .cloud(let file): file.fileName
        }
    }

    private static func favoritesList(_ args: AgentArguments, _ context: AgentToolContext) throws -> JSONValue {
        let store = context.store
        let kind = try args.choice("kind", ["video", "episode", "live", "music", "cloud"])
        let query = try args.string("query")
        let folder = try args.string("folder_id").map { try favoriteFolder($0, store) }
        let config = store.subscription
        let favorites = store.favorites
        // As the page lists them: the pinned first, then the newest.
        let items = Favorites.arranged(Array(favorites.items.reversed()), sort: .added, pins: favorites.pins)
        let found: [(item: JSONValue, card: AgentCard?)] = items.compactMap { item in
            let name = title(item)
            if let query, !name.localizedCaseInsensitiveContains(query) { return nil }
            if let folder, !favorites.isInFolder(item, folder.id) { return nil }
            let folders = favorites.folders.filter { $0.keys.contains(item.key) }.map { JSONValue.str($0.name) }
            var fields: [String: JSONValue?] = ["favorite_id": .str(favoriteID(item)), "title": .str(name),
                                                "pinned": favorites.isPinned(item) ? .bool(true) : nil,
                                                "folders": folders.isEmpty ? nil : .list(folders)]
            let saved: FavoriteVideo? = switch item {
            case .video(let video): video
            case .episode(let episode): episode.video
            default: nil
            }
            switch item {
            case .video, .episode:
                guard let video = saved else { return nil }
                fields["kind"] = .str(item.kind == .video ? "video" : "episode")
                fields["source"] = .str(video.sourceName)
                if let config, let site = config.sites.first(where: { $0.origin(or: config.origin) == video.origin && $0.sourceKey == video.sourceKey }) {
                    let id = AgentLookup.videoID(site, origin: config.origin, video: video.videoID)
                    context.videoTitles[id] = video.videoName
                    fields["video_id"] = .str(id)
                }
            case .live(let channel):
                fields["kind"] = .str("live"); fields["group"] = .text(channel.group)
            case .music(let track):
                guard context.isAvailable(.music) else { return nil }
                fields["kind"] = .str("music"); fields["artists"] = .text(track.artists.joined(separator: ", "))
                context.tracks[track.id] = track
            case .cloud(let file):
                fields["kind"] = .str("cloud")
                if file.isFolder == true { fields["is_folder"] = .bool(true) }
            }
            if let kind, fields["kind"] != .str(kind) { return nil }
            // Videos and episodes get a cover card; tapping it plays the favorite.
            let card = saved.map { video in
                AgentCard(id: favoriteID(item), title: video.videoName,
                          subtitle: item.kind == .video ? video.sourceName : name.replacingOccurrences(of: video.videoName + " · ", with: ""),
                          poster: video.poster, posterHeaders: video.posterHeaders, play: ["favorite_id": .str(favoriteID(item))])
            }
            return (.obj(fields), card)
        }
        let folders: [JSONValue] = favorites.folders.map { folder in
            .obj(["folder_id": .str(folderID(folder)), "name": .str(folder.name), "count": .num(folder.keys.filter { key in favorites.items.contains { $0.key == key } }.count)])
        }
        return AgentCard.attach(found.prefix(30).compactMap(\.card),
                                to: .capped("favorites", found.map(\.item), limit: 30, extra: ["folders": folders.isEmpty ? nil : .list(folders)]))
    }

    static func folderID(_ folder: FavoriteFolder) -> String { "fo_" + AgentToolKit.digest(folder.id).prefix(10) }

    static func favoriteFolder(_ id: String, _ store: Store) throws -> FavoriteFolder {
        guard let folder = store.favorites.folders.first(where: { folderID($0) == id }) else {
            throw AgentToolError("No folder has the id `\(id)`. favorites_list lists the folders.")
        }
        return folder
    }

    private static let organizeActions = ["pin", "unpin", "create_folder", "rename_folder", "delete_folder", "add_to_folder", "remove_from_folder"]

    private static func organizeSummary(_ args: AgentArguments, _ store: Store) -> (summary: String, detail: String?) {
        let items = ((try? args.strings("favorite_ids")) ?? nil)?.compactMap { favorite($0, store) } ?? []
        let list = names(items.map(title))
        let folder = ((try? args.string("folder_id")) ?? nil).flatMap { try? favoriteFolder($0, store) }
        let name = ((try? args.string("name")) ?? nil) ?? ""
        switch (try? args.choice("action", organizeActions)) ?? nil {
        case "pin"?: return (L10n.text("Pin %@?", list), nil)
        case "unpin"?: return (L10n.text("Unpin %@?", list), nil)
        case "create_folder"?: return (L10n.text("Create the folder “%@”?", name), items.isEmpty ? nil : list)
        case "rename_folder"?: return (L10n.text("Rename the folder “%@” to “%@”?", folder?.name ?? "?", name), nil)
        case "delete_folder"?: return (L10n.text("Delete the folder “%@”?", folder?.name ?? "?"), L10n.text("Its favorites stay in Favorites."))
        case "add_to_folder"?: return (L10n.text("Add %@ to “%@”?", list, folder?.name ?? "?"), nil)
        case "remove_from_folder"?: return (L10n.text("Remove %@ from “%@”?", list, folder?.name ?? "?"), nil)
        default: return (L10n.text("Allow the assistant to use %@?", "favorites_organize"), nil)
        }
    }

    private static func organize(_ args: AgentArguments, _ store: Store) throws -> JSONValue {
        guard let action = try args.choice("action", organizeActions) else {
            throw AgentToolError("Give `action`: \(organizeActions.joined(separator: ", ")).")
        }
        let favorites = store.favorites
        func items() throws -> [FavoriteItem] {
            let ids = try args.strings("favorite_ids") ?? []
            return try ids.map { id in
                guard let item = favorite(id, store) else { throw AgentToolError("No favorite has the id `\(id)`. Call favorites_list.") }
                return item
            }
        }
        func needItems() throws -> [FavoriteItem] {
            let found = try items()
            guard !found.isEmpty else { throw AgentToolError("Give at least one id in `favorite_ids`.") }
            return found
        }
        switch action {
        case "pin", "unpin":
            let found = try needItems()
            // Pinned last goes on top, so the first given ends up first.
            for item in found.reversed() { if action == "pin" { favorites.pin(item) } else { favorites.unpin(item) } }
            return .obj([action == "pin" ? "pinned" : "unpinned": .list(found.map { .str(title($0)) })])
        case "create_folder":
            let name = try args.requiredString("name")
            if let same = favorites.folders.first(where: { $0.name == name }) {
                throw AgentToolError("A folder is already called “\(name)” (folder_id `\(folderID(same))`): use add_to_folder.")
            }
            let found = try items()
            guard let id = favorites.createFolder(named: name, with: found), let folder = favorites.folders.first(where: { $0.id == id }) else {
                throw AgentToolError("Give the folder a name.")
            }
            return .obj(["created": .str(folder.name), "folder_id": .str(folderID(folder)), "added": .num(found.count)])
        case "rename_folder":
            let folder = try favoriteFolder(try args.requiredString("folder_id"), store)
            favorites.renameFolder(folder.id, to: try args.requiredString("name"))
            return .obj(["renamed": .str(folder.name), "name": .str(favorites.folders.first { $0.id == folder.id }?.name ?? folder.name)])
        case "delete_folder":
            let folder = try favoriteFolder(try args.requiredString("folder_id"), store)
            favorites.deleteFolder(folder.id)
            return .obj(["deleted": .str(folder.name)])
        default:
            let folder = try favoriteFolder(try args.requiredString("folder_id"), store)
            let found = try needItems()
            for item in found { favorites.setItem(item, inFolder: folder.id, action == "add_to_folder") }
            return .obj([action == "add_to_folder" ? "added" : "removed": .list(found.map { .str(title($0)) }), "folder": .str(folder.name)])
        }
    }

    private static func addFavorite(_ args: AgentArguments, _ context: AgentToolContext) async throws -> JSONValue {
        let store = context.store
        let id = try args.requiredString("video_id")
        let (site, client, videoID) = try AgentLookup.video(id, store: store)
        // The poster and year come from the details, as the page's heart button saves them.
        let video = try await AgentToolKit.withTimeout(30, "The source") { try await client.detail(videoID, cached: true) }
        context.videoTitles[id] = video.name
        let item = FavoriteItem.video(FavoriteVideo(origin: client.origin, site: site, video: video))
        if store.favorites.contains(item) { return .obj(["title": .str(video.name), "already_favorite": .bool(true)]) }
        store.favorites.toggle(item)
        return .obj(["added": .str(video.name), "favorite_id": .str(favoriteID(item))])
    }

    static func playFavorite(_ id: String, _ context: AgentToolContext) async throws -> JSONValue {
        let store = context.store
        guard let item = favorite(id, store) else { throw AgentToolError("No favorite has the id `\(id)`. Call favorites_list.") }
        switch item {
        case .episode(let episode):
            guard store.catalogClient(for: episode.video) != nil else { throw AgentToolError("This favorite's source is no longer in the subscriptions that are on.") }
            store.play(episode)
            return try await VideoTools.started(store, title: title(item))
        case .cloud(let file):
            guard file.isFolder != true else { throw AgentToolError("This favorite is a folder, not a playable file. Open it from Favorites.") }
            store.play(file)
            return try await VideoTools.started(store, title: file.fileName)
        case .live(let channel):
            store.playing = channel
            return .obj(["playing": .str(channel.name)])
        case .music(let track):
            try context.require(.music)
            store.music.play(store.favorites.liked(track))
            return .obj(["playing": .str(track.title)])
        case .video(let video):
            guard let client = store.catalogClient(for: video) else { throw AgentToolError("This favorite's source is no longer in the subscriptions that are on.") }
            let videoID = AgentLookup.videoID(client.site, origin: client.origin, video: video.videoID)
            context.videoTitles[videoID] = video.videoName
            throw AgentToolError("This favorite is a whole video: call play with video_id `\(videoID)` (and an episode if wanted).")
        }
    }

    // MARK: Downloads

    private static func downloads(_ args: AgentArguments) throws -> [DownloadItem] {
        let ids = try args.strings("download_ids") ?? []
        guard !ids.isEmpty else { throw AgentToolError("Give at least one id in `download_ids`.") }
        return try ids.map { id in
            guard let item = DownloadLibrary.shared.item(id: id) else { throw AgentToolError("No download has the id `\(id)`.") }
            return item
        }
    }

    private static func downloadsList(_ args: AgentArguments) throws -> JSONValue {
        let wanted = try args.choice("status", ["active", "paused", "completed", "failed"])
        DownloadLibrary.shared.loadIfNeeded()
        let items: [JSONValue] = DownloadLibrary.shared.items.reversed().compactMap { item in
            let status: String = switch item.status {
            case .queued, .downloading, .finishing: "active"
            case .paused: "paused"
            case .completed: "completed"
            case .failed: "failed"
            }
            if let wanted, wanted != status { return nil }
            return .obj([
                "download_id": .str(item.id), "title": .str(item.title), "episode": .text(item.episode),
                "status": .str(item.status.rawValue),
                "progress": item.status == .completed ? nil : .str("\(Int((item.fraction * 100).rounded()))%"),
                "size_mb": item.size > 0 ? .num(Int(item.size / 1_000_000)) : nil,
                "failure": .text(item.failure.map { AgentToolKit.clip($0, 160) }),
            ])
        }
        return .capped("downloads", items, limit: 30)
    }

    private static func startDownloads(_ args: AgentArguments, _ context: AgentToolContext) async throws -> JSONValue {
        let store = context.store
        let id = try args.requiredString("video_id")
        let (site, client, videoID) = try AgentLookup.video(id, store: store)
        let video = try await AgentToolKit.withTimeout(30, "The source") { try await client.detail(videoID) }
        context.videoTitles[id] = video.name
        let line = try AgentLookup.line(args.values["line"]?.string, in: video)
        var episodes: [Episode] = []
        if let values = args.values["episodes"]?.array {
            guard values.count <= 50 else { throw AgentToolError("At most 50 episodes at a time.") }
            episodes = try values.compactMap { try AgentLookup.episode($0, in: line.episodes) }
        }
        if episodes.isEmpty, let first = line.episodes.first { episodes = [first] }
        guard !episodes.isEmpty else { throw AgentToolError("This line has no episodes.") }
        let items = episodes.map { episode in
            DownloadLibrary.shared.download(DownloadSource(site: site, videoID: video.id, episode: episode), title: video.name,
                                            poster: video.poster, posterHeaders: video.posterHeaders)
        }
        return .obj(["started": .list(items.map { .obj(["download_id": .str($0.id), "episode": .text($0.episode), "status": .str($0.status.rawValue)]) })])
    }
}
