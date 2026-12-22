import SwiftUI
import TVCore

/// Comic (manga), book (novel) and music sources: what Sources › Manga, Novels and Music list, apart from the video
/// subscriptions' sources (`sources_list`). The owner asked the assistant to list, turn on and off, update and remove
/// them as it does video sources (12-22: “帮我删除所有的漫画源” had no tool). Each change goes through the store the
/// pages use, so it syncs, backs up and reports refresh failures as theirs do.
@MainActor enum MediaSourceTools {
    enum Section: String, CaseIterable {
        case comics, novels, music
        var appSection: AppSection {
            switch self {
            case .comics: .manga
            case .novels: .novels
            case .music: .music
            }
        }
    }

    /// One thing listed: a source, a source list, a music channel or one of the viewer's music servers.
    struct Item {
        enum Kind: String {
            case comicSource = "comic_source", comicList = "comic_source_list", comicOffer = "comic_source_offered",
                 bookList = "book_source_list",
                 bookSource = "book_source", lx = "lx_source", musicExtension = "music_extension",
                 channel = "music_channel", server = "music_server"
        }
        let id: String
        let kind: Kind
        let name: String
        /// What its store knows it by: a key, an id or an address.
        let key: String
        var fields: [String: JSONValue?] = [:]
        var url: URL? { URL(string: key) }

        var json: JSONValue {
            var all = fields
            all["id"] = .str(id); all["type"] = .str(kind.rawValue); all["name"] = .str(name)
            return .obj(all)
        }
    }

    static func make(_ context: AgentToolContext) -> [AppTool] {
        let store = context.store
        let sections = Section.allCases.filter { context.isAvailable($0.appSection) }
        guard !sections.isEmpty else { return [] }
        let names = sections.map(\.rawValue)
        let picking: [String: JSONValue] = [
            "ids": Schema.strings("Ids from media_sources (at most 300)."),
            "section": Schema.string("With `match` or `all`: which sources.", enum: names),
            "match": Schema.strings("Instead of or with ids: every source in `section` whose name has one of these words."),
            "all": Schema.boolean("With `section`: every source there (comics: sources and source lists; novels: the book source lists; music: LX sources and extensions, plus the channels for enabled)."),
        ]
        return [
            AppTool("media_sources", .read, """
                The viewer's comic (manga), book (novel) and music sources, which sources_list (video only) leaves \
                out; one section at a time. comics: installed comic sources (Venera, Python or Tachiyomi) and comic \
                source lists; list_id (a comic source list) lists every source it offers, installed or not, for \
                media_sources_install. novels: book source lists with how many of their sources are on; list_id or \
                a query also lists the book sources themselves. music: built-in music channels, LX Music sources, music \
                extensions and the viewer's own music servers. The ids work in media_sources_set, \
                media_sources_update and media_sources_remove. New ones are added with subscription_add.
                """, Schema.object([
                    "section": Schema.string("Which sources.", enum: names),
                    "query": Schema.string("Only those whose name has this text."),
                    "list_id": Schema.string("One comic or book source list's id: what it offers (comics) or its book sources (novels)."),
                    "offset": Schema.integer("Skip this many (for the next page).", minimum: 0),
                ], required: ["section"])) { args in try await list(args, store, sections) },

            AppTool("media_sources_install", .change, """
                Installs comic sources a comic source list offers (the ids media_sources gives with section comics and \
                list_id), or with list_id every offered source whose name has one of the `match` words, or `all` of \
                them that aren't installed yet. Installing one that is installed updates it. Source lists, book \
                source lists, LX sources and music extensions are added by address with subscription_add.
                """, Schema.object([
                    "ids": Schema.strings("Offered comic sources (comic_source_offered ids from media_sources)."),
                    "list_id": Schema.string("With `match` or `all`: the comic source list."),
                    "match": Schema.strings("Words: install the list's sources whose names have one of them."),
                    "all": Schema.boolean("Install every source of the list that isn't installed yet."),
                ]), summary: { args in installSummary(args) }) { args in try await install(args) },

            AppTool("media_sources_set", .change, """
                Turns comic, book or music sources on or off (enabled), renames one book source list (name; empty \
                gives back its address's name), or moves comic sources or LX sources to the top (move). A book \
                source list turns all its sources on or off. Comic sources, comic source lists and music servers \
                have no on/off: remove them instead.
                """, Schema.object(picking.merging([
                    "enabled": Schema.boolean("true turns them on, false off."),
                    "name": Schema.string("One book source list only: its new name."),
                    "move": Schema.string("Move them first in their list.", enum: ["top"]),
                ]) { first, _ in first }), summary: { args in setSummary(args, store, sections) }) { args in
                    try set(args, store, sections)
                },

            AppTool("media_sources_update", .read, """
                Fetches comic, book or music sources again from their addresses and reports what changed or failed: \
                the given ones, or with only `section` every one there that has an address (as the pages' Update \
                All). One imported from a file has nothing to update from.
                """, Schema.object([
                    "ids": Schema.strings("Ids from media_sources (at most 30)."),
                    "section": Schema.string("Alone: update all of this section; with `match`: which sources.", enum: names),
                    "match": Schema.strings("Instead of ids: sources in `section` whose name has one of these words."),
                ])) { args in try await update(args, store, sections) },

            AppTool("media_sources_remove", .destructive, """
                Removes comic sources, comic source lists, book source lists, LX Music sources, music extensions or \
                music servers. `all` with a section removes every one there (music servers only by id). Built-in \
                music channels can't be removed (turn them off), nor single book sources (turn them off, or remove \
                their list). Comics, history and favorites stay.
                """, Schema.object(picking), summary: { args in removeSummary(args, store, sections) }) { args in
                    try await remove(args, store, sections)
                },
        ]
    }

    // MARK: Lists

    private static func digest(_ text: String) -> String { String(AgentToolKit.digest(text).prefix(10)) }

    static func items(_ section: Section, _ store: Store, bookSources: Bool = false) -> [Item] {
        switch section {
        case .comics:
            let lists = MangaStore.shared.repositories.map { url in
                Item(id: "cl_" + digest(url.absoluteString), kind: .comicList,
                     name: MangaSources.shared.repositoryName(url) ?? MangaSources.title(of: url), key: url.absoluteString,
                     fields: ["host": .text(AgentLookup.host(url.absoluteString))])
            }
            let sources = MangaStore.shared.sources.map { source in
                Item(id: "cs_" + digest(source.key), kind: .comicSource, name: source.name, key: source.key, fields: [
                    "kind": .str(source.isTachiyomi ? "tachiyomi" : source.isPython ? "python" : "venera"),
                    "version": .text(source.version),
                    "from": .text(source.origin.map { AgentLookup.host($0.absoluteString) }),
                    "can_update": source.origin == nil ? .bool(false) : nil,
                ])
            }
            return lists + sources
        case .novels:
            let lists = NovelStore.shared.lists.map(bookList)
            return bookSources ? lists + NovelStore.shared.lists.flatMap(books) : lists
        case .music:
            let disabled = store.music.preferences.disabled
            let channels = (CloudMusic.current?.channels ?? []).map { channel in
                Item(id: "mc_" + digest(channel.id.rawValue), kind: .channel, name: channel.name, key: channel.id.rawValue,
                     fields: ["on": .bool(!disabled.contains(channel.id))])
            }
            let lx = LXSourceLibrary.shared.sources.map { source in
                Item(id: "lx_" + digest(source.id), kind: .lx, name: source.info.name, key: source.id, fields: [
                    "on": .bool(source.enabled), "version": .text(source.info.version),
                    "can_update": source.origin == nil ? .bool(false) : nil,
                ])
            }
            let extensions = MusicExtensionLibrary.shared.extensions.map { item in
                Item(id: "mx_" + digest(item.id), kind: .musicExtension, name: item.name, key: item.id, fields: [
                    "on": .bool(item.enabled), "version": .text(item.version),
                    "can_update": item.origin == nil ? .bool(false) : nil,
                ])
            }
            let servers = MusicServerLibrary.shared.servers.map { server in
                Item(id: "mv_" + digest(server.id), kind: .server, name: server.displayName, key: server.id,
                     fields: ["host": .text(AgentLookup.host(server.address))])
            }
            return channels + lx + extensions + servers
        }
    }

    /// What comic source lists offer, by offered id, as the last listing found them (each list is fetched on demand).
    private static var offered: [String: (entry: MangaRepositoryEntry, list: URL)] = [:]

    private static func offers(_ list: URL) async throws -> [Item] {
        let entries = try await MangaSources.shared.entries(of: list)
        return entries.map { entry in
            let id = "co_" + digest(list.absoluteString + "\n" + entry.id)
            offered[id] = (entry, list)
            let installed = MangaRepositoryInstalls.isInstalled(entry, in: MangaStore.shared)
            return Item(id: id, kind: .comicOffer, name: entry.name, key: entry.id, fields: [
                "version": .text(entry.version), "description": .text(AgentToolKit.clip(entry.description, 80)),
                "installed": installed ? .bool(true) : nil,
                "update": installed && MangaSources.shared.hasUpdate(entry) ? .bool(true) : nil,
                "installable": entry.installable ? nil : .bool(false),
            ])
        }
    }

    private static func comicList(_ id: String) throws -> URL {
        guard let url = MangaStore.shared.repositories.first(where: { "cl_" + digest($0.absoluteString) == id }) else {
            throw AgentToolError("No comic source list has the id `\(id)`. Call media_sources with section comics.")
        }
        return url
    }

    private static func bookList(_ list: NovelSourceList) -> Item {
        let sources = NovelSources.shared.sources(in: list.address)
        return Item(id: "nl_" + digest(list.address.absoluteString), kind: .bookList, name: NovelStore.shared.title(of: list.address),
                    key: list.address.absoluteString, fields: [
                        "host": .text(AgentLookup.host(list.address.absoluteString)), "sources": .num(sources.count),
                        "on": .num(sources.filter { NovelSources.shared.isEnabled($0) }.count),
                    ])
    }

    private static func books(_ list: NovelSourceList) -> [Item] {
        let title = NovelStore.shared.title(of: list.address)
        return NovelSources.shared.sources(in: list.address).map { source in
            Item(id: "ns_" + digest(source.key), kind: .bookSource, name: source.name, key: source.key, fields: [
                "on": .bool(NovelSources.shared.isEnabled(source)), "list": .str(title), "group": .text(source.group),
            ])
        }
    }

    private static func chosenSection(_ args: AgentArguments, _ sections: [Section]) throws -> Section? {
        try args.choice("section", sections.map(\.rawValue)).flatMap(Section.init(rawValue:))
    }

    private static func list(_ args: AgentArguments, _ store: Store, _ sections: [Section]) async throws -> JSONValue {
        guard let section = try chosenSection(args, sections) else { throw AgentToolError("Give `section`.") }
        let query = try args.string("query")?.trimmingCharacters(in: .whitespaces)
        let offset = try args.int("offset") ?? 0
        var found: [Item]
        var note: String?
        if section == .comics, let listID = try args.string("list_id") {
            found = try await offers(try comicList(listID))
        } else if section == .novels, let listID = try args.string("list_id") {
            guard let list = NovelStore.shared.lists.first(where: { "nl_" + digest($0.address.absoluteString) == listID }) else {
                throw AgentToolError("No book source list has the id `\(listID)`. Call media_sources with section novels.")
            }
            found = books(list)
        } else {
            found = items(section, store, bookSources: section == .novels && query?.isEmpty == false)
            if section == .novels, query?.isEmpty != false, !found.isEmpty { note = "Give list_id or a query to list book sources." }
        }
        if let query, !query.isEmpty { found = found.filter { $0.name.localizedCaseInsensitiveContains(query) } }
        return .capped("sources", Array(found.dropFirst(offset)).map(\.json), limit: 40,
                       extra: ["section": .str(section.rawValue), "total": .num(found.count), "note": .text(note)])
    }

    /// What a call names: `ids`, and with `section`, `match` words or `all`.
    static func selected(_ args: AgentArguments, _ store: Store, _ sections: [Section]) throws -> [Item] {
        let ids = try args.strings("ids") ?? []
        let words = (try args.strings("match") ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let all = args.has("all") ? (try args.bool("all") ?? false) : false
        let section = try chosenSection(args, sections)
        guard !ids.isEmpty || !words.isEmpty || all else {
            throw AgentToolError("Give `ids` from media_sources, or `section` with `match` words or `all`.")
        }
        if !words.isEmpty || all, section == nil { throw AgentToolError("`match` and `all` need `section`.") }
        var picked: [Item] = []
        var seen = Set<String>()
        if !ids.isEmpty {
            let known = sections.flatMap { items($0, store, bookSources: true) }
            let index = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for id in ids {
                if let offer = offered[id] {
                    let item = Item(id: id, kind: .comicOffer, name: offer.entry.name, key: offer.entry.id)
                    if seen.insert(id).inserted { picked.append(item) }
                    continue
                }
                guard let item = index[id] else { throw AgentToolError("No source has the id `\(id)`. Call media_sources for the ids.") }
                if seen.insert(item.id).inserted { picked.append(item) }
            }
        }
        if let section, !words.isEmpty || all {
            let pool = items(section, store, bookSources: !all && !words.isEmpty)
            let matched = all ? pool : pool.filter { item in words.contains { item.name.localizedCaseInsensitiveContains($0) } }
            guard !matched.isEmpty else {
                throw AgentToolError(all ? "There are no \(section.rawValue) sources."
                                     : "No \(section.rawValue) source's name has \(words.joined(separator: ", ")).")
            }
            for item in matched where seen.insert(item.id).inserted { picked.append(item) }
        }
        guard picked.count <= 300 else { throw AgentToolError("That is \(picked.count) sources; at most 300 at a time.") }
        return picked
    }

    private static func names(_ items: [Item]) -> String { LibraryTools.names(items.map(\.name)) }

    // MARK: Set

    private static func setSummary(_ args: AgentArguments, _ store: Store, _ sections: [Section]) -> (summary: String, detail: String?) {
        let picked = (try? selected(args, store, sections)) ?? []
        let list = names(picked)
        if let on = try? args.bool("enabled") { return (on ? L10n.text("Turn on %@?", list) : L10n.text("Turn off %@?", list), nil) }
        if args.has("name") { return (L10n.text("Rename “%@” to “%@”?", picked.first?.name ?? "?", ((try? args.text("name")) ?? nil) ?? ""), nil) }
        return (L10n.text("Move %@ to the top?", list), nil)
    }

    private static func set(_ args: AgentArguments, _ store: Store, _ sections: [Section]) throws -> JSONValue {
        let picked = try selected(args, store, sections)
        let enabled = try args.bool("enabled")
        let toTop = try args.choice("move", ["top"]) != nil
        guard enabled != nil || args.has("name") || toTop else { throw AgentToolError("Give enabled, name or move.") }
        var changed: [String] = []
        var skipped: [JSONValue] = []
        func skip(_ item: Item, _ reason: String) { skipped.append(.obj(["name": .str(item.name), "reason": .str(reason)])) }

        if args.has("name") {
            guard picked.count == 1, let item = picked.first, item.kind == .bookList, let url = item.url else {
                throw AgentToolError("Only one book source list at a time can be renamed.")
            }
            let name = (try args.text("name") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.count <= 80 else { throw AgentToolError("`name` is too long.") }
            NovelStore.shared.renameList(url, to: name)
            changed.append(item.name)
        }
        if let enabled {
            var bookKeys: [String] = []
            for item in picked {
                switch item.kind {
                case .bookList:
                    guard let url = item.url else { continue }
                    bookKeys += NovelSources.shared.sources(in: url).map(\.key)
                case .bookSource: bookKeys.append(item.key)
                case .lx: LXSourceLibrary.shared.setEnabled(item.key, enabled)
                case .musicExtension: MusicExtensionLibrary.shared.setEnabled(item.key, enabled)
                case .channel:
                    let id = MusicProviderID(rawValue: item.key)
                    if enabled { store.music.preferences.disabled.remove(id) } else { store.music.preferences.disabled.insert(id) }
                case .comicSource, .comicList, .server, .comicOffer:
                    skip(item, "has no on/off; remove it instead"); continue
                }
                changed.append(item.name)
            }
            if !bookKeys.isEmpty { NovelStore.shared.setEnabled(enabled, bookKeys) }
        }
        if toTop {
            // Last first, so the first named ends on top.
            for item in picked.reversed() {
                switch item.kind {
                case .comicSource:
                    guard let index = MangaStore.shared.sources.firstIndex(where: { $0.key == item.key }) else { continue }
                    MangaStore.shared.move(IndexSet(integer: index), 0)
                case .lx: LXSourceLibrary.shared.moveToTop(item.key)
                default: skip(item, "only comic sources and LX sources have an order here"); continue
                }
                if !changed.contains(item.name) { changed.append(item.name) }
            }
        }
        return .obj(["changed": .num(changed.count), "names": changed.isEmpty ? nil : .text(LibraryTools.names(changed)),
                     "skipped": skipped.isEmpty ? nil : .list(skipped)])
    }

    // MARK: Update

    private static func failures(_ failed: [SourceRefresh.Failure]) -> JSONValue? {
        failed.isEmpty ? nil : .list(failed.prefix(20).map { .obj(["name": .str($0.name), "reason": .str(AgentToolKit.clip($0.reason, 160))]) })
    }

    private static func update(_ args: AgentArguments, _ store: Store, _ sections: [Section]) async throws -> JSONValue {
        if !args.has("ids"), !args.has("match") {
            guard let section = try chosenSection(args, sections) else { throw AgentToolError("Give `ids`, or a `section` to update all of it.") }
            var failed: [SourceRefresh.Failure]
            switch section {
            case .comics:
                failed = await MangaSources.shared.refreshAll()
                MangaStore.shared.reloadSources()
                RefreshFailures.shared.replace([.comicSource, .comicSourceList], with: failed)
            case .novels:
                failed = await NovelStore.shared.refreshLists()
                RefreshFailures.shared.replace([.bookSourceList], with: failed)
            case .music:
                failed = await LXSourceLibrary.shared.refreshAll()
                failed += await MusicExtensionLibrary.shared.refreshAll()
                RefreshFailures.shared.replace([.lxSource, .musicExtension], with: failed)
            }
            let updatable = items(section, store).filter { [.comicSource, .bookList, .lx, .musicExtension].contains($0.kind) && ($0.fields["can_update"] ?? nil) == nil }
            return .obj(["section": .str(section.rawValue), "checked": .num(updatable.count), "failed": failures(failed)])
        }
        let picked = try selected(args, store, sections)
        guard picked.count <= 30 else { throw AgentToolError("At most 30 at a time; give only a `section` to update all of it.") }
        var updated: [String] = [], unchanged: [String] = []
        var failed: [JSONValue] = [], skipped: [JSONValue] = []
        for item in picked {
            if Task.isCancelled { break }
            do {
                switch item.kind {
                case .comicSource:
                    guard let source = MangaStore.shared.sources.first(where: { $0.key == item.key }), source.origin != nil else {
                        skipped.append(.obj(["name": .str(item.name), "reason": .str("imported from a file")])); continue
                    }
                    try await MangaSources.shared.update(source)
                    MangaStore.shared.reloadSources()
                    updated.append(item.name)
                case .bookList:
                    guard let url = item.url else { continue }
                    try await NovelStore.shared.refresh(url)
                    updated.append(item.name)
                case .lx:
                    if try await LXSourceLibrary.shared.update(item.key).changed { updated.append(item.name) } else { unchanged.append(item.name) }
                case .musicExtension:
                    if try await MusicExtensionLibrary.shared.update(item.key).changed { updated.append(item.name) } else { unchanged.append(item.name) }
                case .comicList:
                    skipped.append(.obj(["name": .str(item.name), "reason": .str("a list updates with its comic sources: update them, or the whole section")]))
                case .comicOffer:
                    skipped.append(.obj(["name": .str(item.name), "reason": .str("install it with media_sources_install")]))
                case .bookSource, .channel, .server:
                    skipped.append(.obj(["name": .str(item.name), "reason": .str("nothing to update")]))
                }
            } catch {
                failed.append(.obj(["name": .str(item.name), "reason": .str(AgentToolKit.clip(error.localizedDescription, 160))]))
            }
        }
        return .obj(["updated": updated.isEmpty ? nil : .text(LibraryTools.names(updated)), "updated_count": .num(updated.count),
                     "unchanged": unchanged.isEmpty ? nil : .num(unchanged.count),
                     "failed": failed.isEmpty ? nil : .list(failed), "skipped": skipped.isEmpty ? nil : .list(skipped)])
    }

    // MARK: Install

    /// The offered sources a call names, from the last listing; with list_id, the list is fetched again.
    private static func toInstall(_ args: AgentArguments) async throws -> [MangaRepositoryEntry] {
        let words = (try args.strings("match") ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let all = try args.bool("all") ?? false
        var picked: [MangaRepositoryEntry] = []
        var seen = Set<String>()
        for id in try args.strings("ids") ?? [] {
            guard let offer = offered[id] else {
                throw AgentToolError("No offered source has the id `\(id)`. Call media_sources with section comics and the list's list_id.")
            }
            if seen.insert(offer.entry.id).inserted { picked.append(offer.entry) }
        }
        if let listID = try args.string("list_id") {
            guard !words.isEmpty || all else { throw AgentToolError("With list_id, give `match` words or `all`.") }
            let url = try comicList(listID)
            _ = try await offers(url)
            let entries = offered.values.filter { $0.list == url }.map(\.entry)
            let matched = entries.filter { entry in
                all ? !MangaRepositoryInstalls.isInstalled(entry, in: MangaStore.shared)
                    : words.contains { entry.name.localizedCaseInsensitiveContains($0) }
            }
            guard !matched.isEmpty else { throw AgentToolError(all ? "Every source of that list is installed." : "No source of that list has \(words.joined(separator: ", ")).") }
            for entry in matched.sorted(by: { $0.name < $1.name }) where seen.insert(entry.id).inserted { picked.append(entry) }
        }
        guard !picked.isEmpty else { throw AgentToolError("Give `ids`, or `list_id` with `match` or `all`.") }
        guard picked.count <= 150 else { throw AgentToolError("That is \(picked.count) sources; at most 150 at a time.") }
        return picked
    }

    private static func installSummary(_ args: AgentArguments) -> (summary: String, detail: String?) {
        let ids = ((try? args.strings("ids")) ?? nil) ?? []
        let named = ids.compactMap { offered[$0]?.entry.name }
        if !named.isEmpty { return (L10n.text("Install %@?", LibraryTools.names(named)), nil) }
        let list = ((try? args.string("list_id")) ?? nil).flatMap { try? comicList($0) }
        let name = list.map { MangaSources.shared.repositoryName($0) ?? MangaSources.title(of: $0) } ?? "?"
        let words = ((try? args.strings("match")) ?? nil) ?? []
        return (L10n.text("Install %@?", words.isEmpty ? name : LibraryTools.names(words)), words.isEmpty ? nil : name)
    }

    private static func install(_ args: AgentArguments) async throws -> JSONValue {
        // The profile the call was made in (#8333): up to 150 installs run in the background while the
        // viewer is free to switch profile, and the rest must not land in the new one.
        let profile = MangaSources.shared.root
        let entries = try await toInstall(args)
        var installed: [String] = []
        var failed: [JSONValue] = []
        for entry in entries {
            if Task.isCancelled { break }
            guard entry.installable else {
                failed.append(.obj(["name": .str(entry.name), "reason": .str("not supported yet")])); continue
            }
            do {
                try await MangaStore.shared.install(entry, profile: profile)
                installed.append(entry.name)
            } catch is CancellationError {
                break
            } catch {
                failed.append(.obj(["name": .str(entry.name), "reason": .str(AgentToolKit.clip(error.localizedDescription, 160))]))
            }
        }
        return .obj(["installed": .num(installed.count), "names": .text(LibraryTools.names(installed)),
                     "failed": failed.isEmpty ? nil : .list(failed)])
    }

    // MARK: Remove

    /// What a removal takes: with `all`, music servers stay (they hold the viewer's sign-in), and channels and single
    /// book sources are never removed.
    private static func removable(_ args: AgentArguments, _ store: Store, _ sections: [Section]) throws -> (remove: [Item], keep: [Item]) {
        var picked = try selected(args, store, sections)
        if (try? args.bool("all")) == true {
            let named = Set(try args.strings("ids") ?? [])
            picked.removeAll { $0.kind == .server && !named.contains($0.id) }
        }
        let keep = picked.filter { $0.kind == .channel || $0.kind == .bookSource }
        return (picked.filter { $0.kind != .channel && $0.kind != .bookSource }, keep)
    }

    private static func removeSummary(_ args: AgentArguments, _ store: Store, _ sections: [Section]) -> (summary: String, detail: String?) {
        let picked = (try? removable(args, store, sections))?.remove ?? []
        return (L10n.text("Remove %@?", names(picked)), picked.count > 2 ? L10n.text("%lld sources", picked.count) : nil)
    }

    private static func remove(_ args: AgentArguments, _ store: Store, _ sections: [Section]) async throws -> JSONValue {
        let (picked, kept) = try removable(args, store, sections)
        guard !picked.isEmpty else {
            throw AgentToolError("Built-in music channels and single book sources can't be removed: turn them off with media_sources_set.")
        }
        var removed: [String] = []
        for item in picked {
            switch item.kind {
            case .comicSource: await MangaStore.shared.remove(item.key)
            case .comicList: if let url = item.url { MangaStore.shared.removeRepository(url) }
            case .bookList: if let url = item.url { NovelStore.shared.removeList(url) }
            case .lx: LXSourceLibrary.shared.remove(item.key)
            case .musicExtension: MusicExtensionLibrary.shared.remove(item.key)
            case .server: MusicServerLibrary.shared.remove(item.key)
            case .comicOffer:
                guard let offer = offered[item.id], MangaRepositoryInstalls.isInstalled(offer.entry, in: MangaStore.shared) else { continue }
                await MangaRepositoryInstalls.remove(offer.entry, from: MangaStore.shared)
            case .channel, .bookSource: continue
            }
            removed.append(item.name)
        }
        return .obj([
            "removed": .num(removed.count), "names": .text(LibraryTools.names(removed)),
            "not_removed": kept.isEmpty ? nil : .text("\(LibraryTools.names(kept.map(\.name))): turn these off instead"),
        ])
    }
}
