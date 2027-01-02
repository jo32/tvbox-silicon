import SwiftUI
import TVCore

/// The viewer's source groups, the categories they file sources under on the Sources page (`SourceFolders`, #3670),
/// and each source's own switches there: searched or not (#6827), hidden, pinned, and the viewer's name and note for it
/// (#7202). Everything goes through the same stores the Sources page changes, so it syncs and backs up as usual.
@MainActor enum SourceGroupTools {
    static func make(_ context: AgentToolContext) -> [AppTool] {
        let store = context.store
        return [
            AppTool("source_groups", .read, """
                The viewer's own source groups (also called categories, folders or tags; 分组): what they file \
                sources under on the Sources page, each \
                with a group_id, how many sources it holds and the first names. A source in no group is listed under \
                its subscription's name. Give group_id for all of one group's sources with their source_ids.
                """, Schema.object([
                    "group_id": Schema.string("One group's id, to list its sources."),
                ])) { args in try groups(args, store) },

            AppTool("source_group_edit", .change, """
                Makes, renames or deletes one of the viewer's source groups. create takes a name and optionally \
                source_ids to move into it at once; rename takes group_id and the new name; delete takes group_id \
                (its sources go back under their subscriptions; no source is removed).
                """, Schema.object([
                    "action": Schema.string("What to do.", enum: ["create", "rename", "delete"]),
                    "group_id": Schema.string("The group, for rename and delete."),
                    "name": Schema.string("The group's name, for create and rename (at most 40 characters)."),
                    "source_ids": Schema.strings("For create: sources (from sources_list) to move into the new group."),
                    "match": Schema.strings("For create, instead of or with source_ids: every shown source whose name has one of these words (also by pinyin), e.g. [\"听书\", \"音乐\"]. The result lists what matched."),
                ], required: ["action"]), summary: { args in editSummary(args, store) }) { args in try edit(args, store) },

            AppTool("sources_move", .change, """
                Moves sources into one of the viewer's groups (group_id from source_groups), or out of every group \
                (group_id "none") back under their subscriptions. A source is in one group at a time. To file sources \
                under a name that has no group yet, source_group_edit create with source_ids does it in one step. Name a \
                kind of source by words in `match` rather than listing many ids.
                """, Schema.object([
                    "source_ids": Schema.strings("Sources from sources_list (at most 200)."),
                    "match": Schema.strings("Instead of or with source_ids: every shown source whose name has one of these words (also by pinyin), e.g. [\"听书\", \"音乐\"]. The result lists what matched."),
                    "group_id": Schema.string("The group to move them into, or \"none\"."),
                ], required: ["group_id"]), summary: { args in moveSummary(args, store) }) { args in try move(args, store) },

            AppTool("sources_set", .change, """
                Changes sources' own switches: search (whether Global Search asks them), hidden (a hidden source \
                leaves the app's lists; sources_list with include_hidden finds it again), pinned (first on Watch Now \
                and Sources), and, for one source at a time, the viewer's own name and note for it (empty text gives \
                back the subscription's name, or removes the note).
                """, Schema.object([
                    "source_ids": Schema.strings("Sources from sources_list (at most 200)."),
                    "match": Schema.strings("Instead of or with source_ids: every shown source whose name has one of these words (also by pinyin), e.g. [\"听书\", \"音乐\"]. The result lists what matched."),
                    "search": Schema.boolean("true: Global Search asks them; false: it leaves them out."),
                    "hidden": Schema.boolean("true hides them; false shows hidden ones again."),
                    "pinned": Schema.boolean("true pins them; false unpins."),
                    "name": Schema.string("One source only: the name to show it under."),
                    "note": Schema.string("One source only: a short note shown with its name."),
                ], required: []), summary: { args in setSummary(args, store) }) { args in try set(args, store) },
        ]
    }

    // MARK: Lookups

    static func groupID(_ folder: SourceFolder) -> String { "g_" + AgentToolKit.digest(folder.id).prefix(10) }

    static func group(_ id: String, _ store: Store) throws -> SourceFolder {
        guard let folder = store.sourceFolders.folders.first(where: { groupID($0) == id }) else {
            throw AgentToolError("No group has the id `\(id)`. Call source_groups for the ids.")
        }
        return folder
    }

    /// The group a source is filed in, if any.
    static func group(of site: Site, origin: URL, _ store: Store) -> SourceFolder? {
        store.sourceFolders.folder(containing: site, origin: origin)
    }

    /// The sources a call names: by `source_ids` (hidden ones too, since sources_set shows them again), and by `match`,
    /// every shown source whose name has one of the words (also by pinyin or initials). Matching saves the model from
    /// writing out dozens of ids to file a kind of source; the confirmation card lists what matched.
    static func selected(_ args: AgentArguments, _ store: Store) throws -> (sites: [Site], config: Subscription) {
        let ids = try args.strings("source_ids") ?? []
        let words = (try args.strings("match") ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !ids.isEmpty || !words.isEmpty else { throw AgentToolError("Give `source_ids`, or words in `match`.") }
        let config = try AgentLookup.subscription(store)
        let index = AgentLookup.sourceIndex(config)
        var sites: [Site] = []
        var seen = Set<String>()
        for id in ids {
            guard let site = try AgentLookup.source(id, in: config, index: index) else {
                throw AgentToolError("No source has the id `\(id)` in the subscriptions that are on. Call sources_list.")
            }
            if seen.insert(site.id).inserted { sites.append(site) }
        }
        if !words.isEmpty {
            let queries = words.map(SourceNameMatch.Query.init)
            let shown = store.orderedSites(config).filter { !store.hiddenSources.contains($0, origin: config.origin) }
            let matched = shown.filter { site in queries.contains { site.matches($0) } }
            guard !matched.isEmpty else { throw AgentToolError("No shown source's name matches \(words.joined(separator: ", ")).") }
            for site in matched where seen.insert(site.id).inserted { sites.append(site) }
        }
        guard sites.count <= 200 else { throw AgentToolError("That is \(sites.count) sources; at most 200 at a time.") }
        return (sites, config)
    }

    private static func siteNames(_ args: AgentArguments, _ store: Store) -> String {
        let found = (try? selected(args, store))?.sites ?? []
        return LibraryTools.names(found.map(\.name))
    }

    // MARK: Groups

    private static func groups(_ args: AgentArguments, _ store: Store) throws -> JSONValue {
        let config = store.subscription
        // Each group's sources that the subscriptions that are on still list.
        let byKey: [String: Site] = config.map { config in
            Dictionary(config.sites.map { (SourceFolders.key($0, origin: config.origin), $0) }, uniquingKeysWith: { first, _ in first })
        } ?? [:]
        if let id = try args.string("group_id") {
            let folder = try group(id, store)
            let sites = folder.keys.compactMap { byKey[$0] }
            let items: [JSONValue] = sites.map { site in
                .obj(["source_id": config.map { JSONValue.str(AgentLookup.sourceID(site, origin: $0.origin)) }, "name": .str(site.name)])
            }
            return .capped("sources", items, limit: 100, extra: ["group_id": .str(id), "name": .str(folder.name), "count": .num(sites.count)])
        }
        let items: [JSONValue] = store.sourceFolders.folders.map { folder in
            let sites = folder.keys.compactMap { byKey[$0] }
            return .obj([
                "group_id": .str(groupID(folder)), "name": .str(folder.name), "count": .num(sites.count),
                "sources": .list(sites.prefix(8).map { .str($0.name) }),
            ])
        }
        return .obj(["groups": .list(items),
                     "note": items.isEmpty ? .str("The viewer has no groups yet; source_group_edit create makes one.") : nil])
    }

    private static func editSummary(_ args: AgentArguments, _ store: Store) -> (summary: String, detail: String?) {
        let name = (try? args.string("name")) ?? ""
        let folder = (try? args.string("group_id")).flatMap { try? group($0, store) }
        switch (try? args.choice("action", ["create", "rename", "delete"])) ?? nil {
        case "create"?:
            let picks = args.has("source_ids") || args.has("match")
            return (L10n.text("Create the group “%@”?", name), picks ? siteNames(args, store) : nil)
        case "rename"?: return (L10n.text("Rename the group “%@” to “%@”?", folder?.name ?? "?", name), nil)
        case "delete"?: return (L10n.text("Delete the group “%@”?", folder?.name ?? "?"), L10n.text("Its sources go back under their subscriptions."))
        default: return (L10n.text("Allow the assistant to use %@?", "source_group_edit"), nil)
        }
    }

    private static func edit(_ args: AgentArguments, _ store: Store) throws -> JSONValue {
        guard let action = try args.choice("action", ["create", "rename", "delete"]) else {
            throw AgentToolError("Give `action`: create, rename or delete.")
        }
        let folders = store.sourceFolders
        switch action {
        case "create":
            let name = try args.requiredString("name")
            if let same = folders.folders.first(where: { $0.name == name }) {
                throw AgentToolError("A group is already called “\(name)” (group_id `\(groupID(same))`): move sources into it with sources_move.")
            }
            var moved: [Site] = []
            var origin = store.subscription?.origin
            if args.has("source_ids") || args.has("match") {
                let found = try Self.selected(args, store)
                moved = found.sites
                origin = found.config.origin
            }
            guard let origin else { throw AgentToolError("No video sources yet: add a subscription first (subscription_add).") }
            guard let id = folders.create(named: name, with: moved, origin: origin), let folder = folders.folder(id: id) else {
                throw AgentToolError("Give the group a name.")
            }
            return .obj(["created": .str(folder.name), "group_id": .str(groupID(folder)), "moved": .list(moved.map { .str($0.name) })])
        case "rename":
            let folder = try group(try args.requiredString("group_id"), store)
            let name = try args.requiredString("name")
            folders.rename(folder.id, to: name)
            return .obj(["renamed": .str(folder.name), "name": .str(folders.folder(id: folder.id)?.name ?? name)])
        default:
            let folder = try group(try args.requiredString("group_id"), store)
            folders.delete(folder.id)
            return .obj(["deleted": .str(folder.name)])
        }
    }

    // MARK: Moving

    private static func moveSummary(_ args: AgentArguments, _ store: Store) -> (summary: String, detail: String?) {
        let names = siteNames(args, store)
        let target = (try? args.string("group_id")) ?? nil
        if target?.lowercased() == "none" { return (L10n.text("Take %@ out of their group?", names), nil) }
        let folder = target.flatMap { try? group($0, store) }
        return (L10n.text("Move %@ to “%@”?", names, folder?.name ?? "?"), nil)
    }

    private static func move(_ args: AgentArguments, _ store: Store) throws -> JSONValue {
        let target = try args.requiredString("group_id")
        let folder: SourceFolder? = target.lowercased() == "none" ? nil : try group(target, store)
        let (sites, config) = try Self.selected(args, store)
        store.sourceFolders.move(sites, origin: config.origin, to: folder?.id)
        return .obj(["moved": .list(sites.map { .str($0.name) }), "group": .str(folder?.name ?? "none")])
    }

    // MARK: Switches, names and notes

    private static func setSummary(_ args: AgentArguments, _ store: Store) -> (summary: String, detail: String?) {
        let names = siteNames(args, store)
        var changes: [String] = []
        if let search = try? args.bool("search") { changes.append(L10n.text(search ? "Search On" : "Search Off")) }
        if let hidden = try? args.bool("hidden") { changes.append(L10n.text(hidden ? "Hide" : "Show")) }
        if let pinned = try? args.bool("pinned") { changes.append(L10n.text(pinned ? "Pin source" : "Unpin")) }
        if args.has("name") { changes.append(L10n.text("Name: %@", ((try? args.string("name")) ?? nil) ?? "–")) }
        if args.has("note") { changes.append(L10n.text("Note: %@", ((try? args.string("note")) ?? nil) ?? "–")) }
        return (L10n.text("Change %@?", names), changes.isEmpty ? nil : changes.joined(separator: " · "))
    }

    private static func set(_ args: AgentArguments, _ store: Store) throws -> JSONValue {
        guard ["search", "hidden", "pinned", "name", "note"].contains(where: args.has) else {
            throw AgentToolError("Give at least one of search, hidden, pinned, name or note.")
        }
        let (sites, config) = try Self.selected(args, store)
        let origin = config.origin
        if args.has("name") || args.has("note") {
            guard sites.count == 1, let site = sites.first else { throw AgentToolError("A name or a note is for one source at a time.") }
            let current = store.sourceAliases.alias(for: site, origin: origin) ?? SourceAlias()
            var name = current.name, note = current.note
            if args.has("name") { name = try args.string("name") ?? "" }
            if args.has("note") { note = try args.string("note") ?? "" }
            // The subscription's own name is no name of the viewer's, as the page's editor keeps it.
            store.sourceAliases.set(site, origin: origin, to: SourceAlias(name: name == site.subscriptionName ? "" : name, note: note))
        }
        if let search = try args.bool("search") { store.searchSources.set(sites, origin: origin, included: search) }
        if let hidden = try args.bool("hidden") { store.hiddenSources.setHidden(sites, origin: origin, hidden: hidden) }
        if let pinned = try args.bool("pinned") {
            for site in sites where store.pinnedSources.contains(site, origin: origin) != pinned { store.pinnedSources.toggle(site, origin: origin) }
        }
        return .obj(["sources": .list(sites.map { state($0, origin: origin, store) })])
    }

    /// A source's switches as they are now.
    static func state(_ site: Site, origin: URL, _ store: Store) -> JSONValue {
        let alias = store.sourceAliases.alias(for: site, origin: origin)
        let name = alias.flatMap { $0.name.isEmpty ? nil : $0.name } ?? site.subscriptionName
        return .obj([
            "source_id": .str(AgentLookup.sourceID(site, origin: origin)), "name": .str(name),
            "subscription_name": name == site.subscriptionName ? nil : .str(site.subscriptionName),
            "note": .text(alias?.note),
            "search": .bool(site.searchable && store.searchSources.includes(site, origin: origin)),
            "searchable": .bool(site.searchable),
            "hidden": .bool(store.hiddenSources.contains(site, origin: origin)),
            "pinned": .bool(store.pinnedSources.contains(site, origin: origin)),
            "group": .text(group(of: site, origin: origin, store)?.name),
        ])
    }
}
