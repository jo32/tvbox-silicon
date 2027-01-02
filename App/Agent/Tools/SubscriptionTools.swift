import SwiftUI
import TVCore

/// The viewer's subscriptions and the video sources they bring. Addresses are shown by host only: the rest of one
/// can carry a token.
@MainActor enum SubscriptionTools {
    static func make(_ context: AgentToolContext) -> [AppTool] {
        let store = context.store
        return [
            AppTool("subscriptions_list", .read, """
                The viewer's subscriptions in their order: id, name, host (never the full address), on or off, \
                how many sources and live playlists each brings, when it last refreshed successfully \
                (last_refresh_at) and its last refresh error. Use offset and limit for pages; responses \
                include total and next_offset when another page exists. Without limit, a page has 30.
                """, Schema.object([
                    "offset": Schema.integer("Skip this many (for the next page).", minimum: 0),
                    "limit": Schema.integer("How many subscriptions (1-120; default 30).", minimum: 1, maximum: 120),
                ])) { args in try list(args, store) },

            AppTool("subscription_add", .change, """
                Adds a subscription by its address (a TVBox JSON config, an M3U/TXT live playlist, a source list for \
                novels or comics…), as Settings › Add Subscription does, and reports what was imported.
                """, Schema.object([
                    "address": Schema.string("The subscription's address (http, https, or a file the viewer imported)."),
                    "name": Schema.string("A name to show for it (optional)."),
                ], required: ["address"]), summary: { args in
                    let host = ((try? args.string("address")) ?? nil).map(AgentLookup.host) ?? ""
                    return (L10n.text("Add the subscription from %@?", host.isEmpty ? "?" : host), (try? args.string("name")) ?? nil)
                }) { args in try await add(args, store) },

            AppTool("subscription_refresh", .read, """
                Fetches subscriptions again (one by id, or every one that is on) and reports errors. A subscription \
                that fails keeps its last good copy.
                """, Schema.object([
                    "subscription_id": Schema.string("Only this subscription (an id from subscriptions_list)."),
                ])) { args in try await refresh(args, store) },

            AppTool("subscription_edit", .change, """
                Changes a subscription: turn it on or off, rename it (an empty name shows its host again), or move \
                it (to the top or bottom, or up or down one place; earlier subscriptions win when sources clash).
                """, Schema.object([
                    "subscription_id": Schema.string("An id from subscriptions_list."),
                    "enabled": Schema.boolean("Turn it on (true) or off (false)."),
                    "name": Schema.string("Its new name."),
                    "move": Schema.string("Where to move it.", enum: ["top", "bottom", "up", "down"]),
                ], required: ["subscription_id"]), summary: { args in editSummary(args, store) }) { args in try await edit(args, store) },

            AppTool("subscription_remove", .destructive, """
                Removes a subscription and the sources it brings.
                """, Schema.object([
                    "subscription_id": Schema.string("An id from subscriptions_list."),
                ], required: ["subscription_id"]), summary: { args in
                    let entry = (try? args.requiredString("subscription_id")).flatMap { try? AgentLookup.subscriptionEntry($0, store: store) }
                    return (L10n.text("Remove the subscription “%@”?", entry.map(title) ?? "?"), entry.map { AgentLookup.host($0.address) })
                }) { args in
                    let entry = try AgentLookup.subscriptionEntry(try args.requiredString("subscription_id"), store: store)
                    store.removeSubscription(entry)
                    return .obj(["removed": .str(title(entry)), "subscriptions_left": .num(store.subscriptions.count)])
                },

            AppTool("sources_list", .read, """
                The video sources of the subscriptions that are on, in the viewer's order: source_id, name, subscription \
                and subscription_id, kind of source, whether Global Search asks it (search) and could (searchable), pinned, the viewer's group \
                (source_groups) and note for it, its health (healthy, unstable, failing or unknown), when it last \
                answered (last_checked_at, absent if it never has), and why an unknown health is unknown \
                (health_reason: not_searchable, search_off, never_checked or expired). Hidden sources \
                are left out unless include_hidden. Find a source by name, pinyin or initials. To look over many sources \
                (to sort them into groups), use brief: source_id, name, group, and subscription when names repeat. \
                Use offset and limit for pages; responses include total and next_offset when another page exists. \
                Without limit, brief has 120 items and full detail has 30.
                """, Schema.object([
                    "brief": Schema.boolean("Only source_id, name, group (and subscription when names repeat), more to a page."),
                    "query": Schema.string("Only sources whose name matches this text (also by pinyin or initials)."),
                    "health": Schema.string("Only sources with this health.", enum: ["healthy", "unstable", "failing", "unknown"]),
                    "group_id": Schema.string("Only sources in this group (from source_groups), or \"none\" for sources in no group."),
                    "subscription_id": Schema.string("Only sources from this subscription (from subscriptions_list)."),
                    "include_hidden": Schema.boolean("Also list the sources the viewer hid (marked hidden)."),
                    "offset": Schema.integer("Skip this many (for the next page).", minimum: 0),
                    "limit": Schema.integer("How many sources (1-120; default 120 with brief, otherwise 30).", minimum: 1, maximum: 120),
                ])) { args in try sources(args, store) },
        ]
    }

    static func title(_ entry: SubscriptionEntry) -> String {
        let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? AgentLookup.host(entry.address) : name
    }

    private static func json(_ entry: SubscriptionEntry, _ store: Store) -> JSONValue {
        let document = store.documents[entry.address]
        return .obj([
            "subscription_id": .str(AgentLookup.subscriptionID(entry)), "name": .str(title(entry)),
            "host": .str(AgentLookup.host(entry.address)), "enabled": .bool(entry.enabled),
            "local_file": ImportedFiles.isImported(entry.address) ? .bool(true) : nil,
            "sources": document.map { .num($0.sites.count) }, "live_playlists": document.flatMap { $0.lives.isEmpty ? nil : .num($0.lives.count) },
            "last_refresh_at": document.map { .str(Self.stamp($0.importedAt)) },
            "error": .text(store.subscriptionErrors[entry.address].map { AgentToolKit.clip($0, 200) }),
        ])
    }

    /// A refresh time as the log lines carry it, in the viewer's own time zone.
    private static func stamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return format.string(from: date)
    }

    private static func list(_ args: AgentArguments, _ store: Store) throws -> JSONValue {
        let offset = try args.int("offset") ?? 0
        guard offset >= 0 else { throw AgentToolError("`offset` must be 0 or more.") }
        let limit: Int
        if let requested = try args.int("limit") {
            guard (1...120).contains(requested) else { throw AgentToolError("`limit` must be between 1 and 120.") }
            limit = requested
        } else {
            limit = 30
        }
        // Only the page is described: a viewer can keep hundreds of subscriptions (#11007), and
        // describing every one to show thirty is the work the cap was avoiding.
        let page = AgentToolKit.paginated(store.subscriptions, offset: offset, limit: limit)
        return .obj([
            "total": .num(page.total),
            "more": page.more > 0 ? .num(page.more) : nil,
            "next_offset": page.nextOffset.map { .num($0) },
            "busy": store.importing ? .bool(true) : nil,
            "subscriptions": .list(page.items.map { json($0, store) }),
        ])
    }

    /// Waits for an import or refresh the viewer started to end, so the tool's own call isn't dropped.
    private static func waitIdle(_ store: Store) async throws {
        for _ in 0..<120 where store.importing { try await Task.sleep(for: .milliseconds(250)) }
        guard !store.importing else { throw AgentToolError("The app is still importing subscriptions; try again shortly.") }
    }

    private static func add(_ args: AgentArguments, _ store: Store) async throws -> JSONValue {
        let address = try args.requiredString("address")
        guard let url = try? WebAddress.resolve(typed: address) else { throw AgentToolError("That isn't a web address.") }
        try await waitIdle(store)
        let before = Set(store.subscriptions.map(\.address))
        await store.importSubscription(address: address, name: try args.string("name"))
        if let error = store.importError { store.importError = nil; throw AgentToolError(error) }
        let entry = store.subscriptions.first { $0.address == url.absoluteString }
        return .obj([
            "result": .text(store.notice),
            "subscription": entry.map { json($0, store) },
            "new": .bool(entry.map { !before.contains($0.address) } ?? false),
        ])
    }

    private static func refresh(_ args: AgentArguments, _ store: Store) async throws -> JSONValue {
        try await waitIdle(store)
        if let id = try args.string("subscription_id") {
            let entry = try AgentLookup.subscriptionEntry(id, store: store)
            guard entry.enabled else { throw AgentToolError("That subscription is off; turn it on with subscription_edit first.") }
            await store.refreshSubscription(entry)
            return .obj(["subscription": store.subscriptions.first { $0.address == entry.address }.map { json($0, store) }])
        }
        await store.refreshSubscriptions()
        let failed = store.subscriptions.filter { $0.enabled && store.subscriptionErrors[$0.address] != nil }
        return .obj(["refreshed": .num(store.subscriptions.filter(\.enabled).count), "failed": .list(failed.map { json($0, store) }),
                     "note": .text(store.notice)])
    }

    private static func editSummary(_ args: AgentArguments, _ store: Store) -> (summary: String, detail: String?) {
        guard let id = try? args.requiredString("subscription_id"), let entry = try? AgentLookup.subscriptionEntry(id, store: store) else {
            return (L10n.text("Change a subscription?"), nil)
        }
        let name = title(entry)
        if let on = try? args.bool("enabled") {
            return (on ? L10n.text("Turn on the subscription “%@”?", name) : L10n.text("Turn off the subscription “%@”?", name), nil)
        }
        if let new = try? args.string("name") { return (L10n.text("Rename the subscription “%@” to “%@”?", name, new), nil) }
        return (L10n.text("Move the subscription “%@”?", name), nil)
    }

    private static func edit(_ args: AgentArguments, _ store: Store) async throws -> JSONValue {
        var entry = try AgentLookup.subscriptionEntry(try args.requiredString("subscription_id"), store: store)
        let move = try args.choice("move", ["top", "bottom", "up", "down"])
        let enabled = try args.bool("enabled")
        guard enabled != nil || args.has("name") || move != nil else { throw AgentToolError("Give enabled, name or move.") }
        if let enabled, enabled != entry.enabled {
            try await waitIdle(store)
            await store.setSubscription(entry, enabled: enabled)
        }
        if args.has("name") {
            let name = (try args.text("name") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.count <= 80 else { throw AgentToolError("`name` is too long.") }
            if let current = store.subscriptions.first(where: { $0.address == entry.address }) { entry = current }
            store.renameSubscription(entry, to: name)
        }
        if let move, let current = store.subscriptions.first(where: { $0.address == entry.address }) {
            switch move {
            case "top": store.moveSubscription(current, toTop: true)
            case "bottom": store.moveSubscription(current, toTop: false)
            case "up": store.moveSubscription(current, by: -1)
            default: store.moveSubscription(current, by: 1)
            }
        }
        guard let updated = store.subscriptions.first(where: { $0.address == entry.address }) else { return try list(args, store) }
        return .obj(["subscription": json(updated, store),
                     "position": .num((store.subscriptions.firstIndex(of: updated) ?? 0) + 1), "of": .num(store.subscriptions.count)])
    }

    static func health(_ site: Site, origin: URL) -> String {
        switch SourceHealth.shared.status(site, origin: origin) {
        case .unknown: "unknown"
        case .healthy: "healthy"
        case .unstable: "unstable"
        case .failing: "failing"
        }
    }

    private static func kind(_ site: Site) -> String {
        switch site.runtime {
        case .api: "api"
        case .python: "python"
        case .javascript: "javascript"
        case .jar: "jar"
        case .unsupported: "unsupported"
        }
    }

    private static func sources(_ args: AgentArguments, _ store: Store) throws -> JSONValue {
        let config = try AgentLookup.subscription(store)
        let query = try args.string("query")
        let wanted = try args.choice("health", ["healthy", "unstable", "failing", "unknown"])
        let offset = try args.int("offset") ?? 0
        guard offset >= 0 else { throw AgentToolError("`offset` must be 0 or more.") }
        let brief = try args.bool("brief") ?? false
        let limit: Int
        if let requested = try args.int("limit") {
            guard (1...120).contains(requested) else { throw AgentToolError("`limit` must be between 1 and 120.") }
            limit = requested
        } else {
            limit = brief ? 120 : 30
        }
        // By name, pinyin or initials, as the Sources page finds them (#4801).
        let typed = query.map(SourceNameMatch.Query.init)
        let includeHidden = try args.bool("include_hidden") ?? false
        let wantedGroup = try args.string("group_id")
        var group: SourceFolder?
        if let wantedGroup, wantedGroup.lowercased() != "none" { group = try SourceGroupTools.group(wantedGroup, store) }
        let wantedSub = try args.string("subscription_id").map { try AgentLookup.subscriptionEntry($0, store: store) }
        // Hidden sources aren't in the ordered list; they follow it, in the subscription's order.
        var sites = store.orderedSites(config)
        if includeHidden {
            let listed = Set(sites.map(\.id))
            sites += config.sites.filter { !listed.contains($0.id) && store.hiddenSources.contains($0, origin: config.origin) }
        }
        var nameCounts: [String: Int] = [:]
        for site in sites { nameCounts[site.name, default: 0] += 1 }
        let items: [JSONValue] = sites.compactMap { site in
            let hidden = store.hiddenSources.contains(site, origin: config.origin)
            guard includeHidden || !hidden else { return nil }
            if let typed, !site.matches(typed) { return nil }
            let subEntry = store.subscriptionEntry(of: site)
            if let wantedSub, subEntry?.address != wantedSub.address { return nil }
            let subName = subEntry.map(title)
            let subID = subEntry.map(AgentLookup.subscriptionID)
            let filed = SourceGroupTools.group(of: site, origin: config.origin, store)
            if wantedGroup != nil, filed?.id != group?.id { return nil }
            let health = health(site, origin: config.origin)
            if let wanted, wanted != health { return nil }
            if brief {
                let repeated = nameCounts[site.name, default: 0] > 1
                return .obj(["source_id": .str(AgentLookup.sourceID(site, origin: config.origin)), "name": .str(site.name),
                             "subscription": repeated ? .text(subName) : nil,
                             "group": .text(filed?.name), "hidden": hidden ? .bool(true) : nil])
            }
            let checkedAt = SourceHealth.shared.lastChecked(site, origin: config.origin)
            // Why an unknown health is unknown, so a patrol does not report a source nobody asks
            // as broken (#11925): it cannot search, Global Search does not ask it, it has never
            // answered, or its last answer is too old to say anything about today.
            let healthReason: String?
            if health != "unknown" { healthReason = nil }
            else if checkedAt != nil { healthReason = "expired" }
            else if !site.searchable { healthReason = "not_searchable" }
            else if store.searchSources.includes(site, origin: config.origin) { healthReason = "never_checked" }
            else { healthReason = "search_off" }
            return .obj([
                "source_id": .str(AgentLookup.sourceID(site, origin: config.origin)), "name": .str(site.name),
                "subscription": .text(subName), "subscription_id": .text(subID),
                "kind": .str(kind(site)), "health": .str(health),
                "last_checked_at": checkedAt.map { .str(AgentLookup.isoDate($0)) },
                "health_reason": .text(healthReason),
                "search": .bool(site.searchable && store.searchSources.includes(site, origin: config.origin)),
                "searchable": .bool(site.searchable),
                "pinned": store.pinnedSources.contains(site, origin: config.origin) ? .bool(true) : nil,
                "hidden": hidden ? .bool(true) : nil,
                "group": .text(filed?.name), "note": .text(site.note),
            ])
        }
        let page = AgentToolKit.paginated(items, offset: offset, limit: limit)
        return .obj([
            "total": .num(page.total),
            "more": page.more > 0 ? .num(page.more) : nil,
            "next_offset": page.nextOffset.map { .num($0) },
            "sources": .list(page.items),
        ])
    }
}
