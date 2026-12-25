import SwiftUI
import TVCore

/// What airs this week and what people on Yingxia watch and write (Discover's Airing Today, Popular on Yingxia and Most
/// Commented on Yingxia shelves, a title's notes), and the viewer's own account: Pro or Core, points and their place on
/// the points leaderboards (Settings › Account, Settings › Points Leaderboard). Read only: nothing here posts or
/// changes anything on the server.
@MainActor enum CommunityTools {
    static func make(_ context: AgentToolContext) -> [AppTool] {
        var tools: [AppTool] = []
        if context.isAvailable(.discover) {
            tools += [
                AppTool("discover_calendar", .read, """
                    What airs this week, as Discover's Anime Airing Today and Series Airing Today shelves and their week \
                    page show it: each title with its episode, air time (the device's time zone) and network. Titles \
                    TMDB knows come as cards that open their Discover page (title_id for discover_open).
                    """, Schema.object([
                        "kind": Schema.string("Anime or series (default anime).", enum: ["anime", "tv"]),
                        "day": Schema.string("Which day (default today); week gives all seven.",
                                             enum: ["today", "tomorrow", "week"] + weekdays),
                    ])) { args in try await calendar(args, context) },

                AppTool("yingxia_trending", .read, """
                    What people on Yingxia watch and write about lately, as Discover's shelves show it: popular (the \
                    most watched titles, with how many people watched) or commented (the titles with the most notes, \
                    with the newest notes and who wrote them). Comes as cards that open each title's Discover page.
                    """, Schema.object([
                        "list": Schema.string("Which list (default popular).", enum: ["popular", "commented"]),
                        "days": Schema.integer("Over the last how many days (popular 1-30, default 7; commented 1-90, default 30).",
                                               minimum: 1, maximum: 90),
                    ])) { args in try await trending(args, context) },

                AppTool("title_notes", .read, """
                    The notes (short recommendations) people on Yingxia wrote on a film or show, newest first, as its \
                    Discover page shows them, and how many people on Yingxia watched it. title_id from discover_search, \
                    yingxia_trending or discover_calendar.
                    """, Schema.object([
                        "title_id": Schema.string("A title_id such as tv:1399 or movie:603."),
                        "offset": Schema.integer("For the next page: the `next` of the answer before.", minimum: 0),
                    ], required: ["title_id"])) { args in try await notes(args) },
            ]
        }
        tools += [
            AppTool("account_status", .read, """
                The viewer's Yingxia account: whether they are signed in, their name, Pro or Core and until when, \
                their points (the total and how they were earned), their place on the points leaderboards, and \
                whether they share what they watch. Signing in, Pro and these switches are in Settings › Account.
                """, Schema.object()) { _ in await account(context) },

            AppTool("leaderboard", .read, """
                Settings › Points Leaderboard: the people with the most points, all time or in the last 30 days, \
                and the viewer's own place when signed in. Points come from using the app on a day, feedback that \
                led to a fix or an adopted idea, and merged pull requests.
                """, Schema.object([
                    "period": Schema.string("Which board (default all_time).", enum: ["all_time", "30_days"]),
                    "limit": Schema.integer("How many people (default 10).", minimum: 1, maximum: 50),
                ])) { args in try await leaderboard(args, context) },
        ]
        return tools
    }

    private static let weekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]

    /// A local time for the model: the device's zone, to the minute.
    private static func local(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm"
        return format.string(from: date)
    }

    private static func card(_ item: TMDBCatalog.Item, subtitle: String?) -> AgentCard {
        AgentCard(id: item.key, title: item.name, subtitle: subtitle, poster: item.poster,
                  play: ["title_id": .str(item.key), "title": .str(item.name)], action: "discover_open",
                  symbol: item.mediaType == .tv ? "tv" : "film")
    }

    // MARK: Calendar

    private static func calendar(_ args: AgentArguments, _ context: AgentToolContext) async throws -> JSONValue {
        try context.require(.discover)
        let kind: TMDBCalendar.Kind = try args.choice("kind", ["anime", "tv"]) == "tv" ? .tv : .anime
        let day = try args.choice("day", ["today", "tomorrow", "week"] + weekdays) ?? "today"
        let week = try await AgentToolKit.withTimeout(30, "The calendar") { try await TMDBCalendar.week(kind) }
        let days: [TMDBCalendar.Day]
        switch day {
        case "week": days = week.days
        case "today": days = week.today().map { [$0] } ?? []
        case "tomorrow":
            guard let tomorrow = week.today(Date().addingTimeInterval(24 * 3600)) else {
                throw AgentToolError("Tomorrow is in next week's calendar, which isn't out yet.")
            }
            days = [tomorrow]
        default:
            let number = (weekdays.firstIndex(of: day) ?? 0) + 1
            days = week.days.filter { $0.weekday == number }
        }
        var cards: [AgentCard] = []
        var listed: [JSONValue] = []
        for entry in days {
            let items: [JSONValue] = entry.items.map { item in
                var titleID: String?
                if let work = item.tmdb {
                    let catalog = TMDBCatalog.Item(id: work.id, mediaType: work.type, name: item.title, originalName: item.originalTitle,
                                                   year: nil, overview: item.overview ?? "", poster: item.cover, backdrop: nil,
                                                   rating: item.rating, genreIDs: [])
                    context.titles[catalog.key] = catalog
                    titleID = catalog.key
                    let episode = item.episode.map { L10n.text("Episode %@", String($0)) }
                    let time = item.airDate?.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale))
                    let subtitle = [episode, time].compactMap { $0 }.joined(separator: " · ")
                    if cards.count < 30 { cards.append(card(catalog, subtitle: subtitle.isEmpty ? item.network : subtitle)) }
                }
                return .obj([
                    "title": .str(item.title), "original_title": item.originalTitle == item.title ? nil : .text(item.originalTitle),
                    "season": item.season.map { .num($0) }, "episode": item.episode.map { .num($0) },
                    "airs": item.airDate.map { .str(local($0)) }, "network": .text(item.network),
                    "rating": item.rating.flatMap { $0 > 0 ? .num($0) : nil }, "title_id": titleID.map { .str($0) },
                ])
            }
            listed.append(.obj(["date": .str(entry.date), "weekday": .str(weekdays[max(0, min(6, entry.weekday - 1))]),
                                "titles": .capped("items", items, limit: day == "week" ? 15 : 40)]))
        }
        var note: JSONValue?
        if listed.isEmpty { note = .str("Nothing is listed for that day.") } else if week.stale { note = .str("The calendar couldn't be refreshed; this is an older copy.") }
        return AgentCard.attach(cards, to: .obj([
            "kind": .str(kind.rawValue), "days": .list(listed), "now": .str(local(Date())),
            "note": note,
        ]))
    }

    // MARK: Trending on Yingxia

    private static func trending(_ args: AgentArguments, _ context: AgentToolContext) async throws -> JSONValue {
        try context.require(.discover)
        let commented = try args.choice("list", ["popular", "commented"]) == "commented"
        if commented {
            let days = try args.int("days", in: 1...90, default: 30)
            let list = try await AgentToolKit.withTimeout(20, "Yingxia's server") { try await Audience.commented(days: days) }
            let entries = Array(list.works.filter { $0.title != nil && !$0.notes.isEmpty }.prefix(20))
            let found = await DiscoverTitles.items(entries.compactMap(\.title))
            var cards: [AgentCard] = []
            let titles: [JSONValue] = zip(entries, found).compactMap { entry, item in
                guard let item else { return nil }
                context.titles[item.key] = item
                cards.append(card(item, subtitle: item.year.map(String.init)))
                return .obj([
                    "title_id": .str(item.key), "title": .str(item.name), "year": item.year.map { .num($0) }, "notes_count": .num(entry.count),
                    "notes": .list(entry.notes.prefix(3).map(noteJSON)),
                ])
            }
            return AgentCard.attach(cards, to: .obj(["list": .str("commented"), "days": .num(list.days), "titles": .list(titles)]))
        }
        let days = try args.int("days", in: 1...30, default: 7)
        let list = try await AgentToolKit.withTimeout(20, "Yingxia's server") { try await Audience.popular(days: days) }
        let entries = Array(list.works.filter { $0.title != nil }.prefix(20))
        let found = await DiscoverTitles.items(entries.compactMap(\.title))
        var cards: [AgentCard] = []
        let titles: [JSONValue] = zip(entries, found).compactMap { entry, item in
            guard let item else { return nil }
            context.titles[item.key] = item
            cards.append(card(item, subtitle: item.year.map(String.init)))
            return .obj(["title_id": .str(item.key), "title": .str(item.name), "year": item.year.map { .num($0) },
                         "kind": .str(item.mediaType.rawValue), "watched_by": .num(entry.count)])
        }
        return AgentCard.attach(cards, to: .obj(["list": .str("popular"), "days": .num(list.days), "titles": .list(titles)]))
    }

    private static func noteJSON(_ note: Audience.Commented.Note) -> JSONValue {
        .obj(["by": .str(note.person.shownName), "note": .str(AgentToolKit.clip(note.note, 240)),
              "date": .str(String(local(Date(timeIntervalSince1970: note.created)).prefix(10)))])
    }

    // MARK: A title's notes

    private static func notes(_ args: AgentArguments) async throws -> JSONValue {
        let work = try args.requiredString("title_id")
        guard Audience.title(of: work) != nil else { throw AgentToolError("`\(work)` isn't a title_id; they look like tv:1399 or movie:603.") }
        let offset = try args.int("offset") ?? 0
        async let audience = try? Audience.summaries([work])
        let page = try await AgentToolKit.withTimeout(20, "Yingxia's server") { try await Audience.notes(work, offset: offset) }
        let watched = await audience?[work]?.count
        return .obj([
            "title_id": .str(work), "notes_count": .num(page.count), "watched_by": watched.map { .num($0) },
            "notes": .list(page.notes.prefix(20).map(noteJSON)), "next": page.next.map { .num($0) },
            "note": page.notes.isEmpty ? .str("Nobody has written a note on it yet.") : nil,
        ])
    }

    // MARK: Account

    /// The leaderboards are shown where Settings › Supporters is: not in App Store builds, and with extras unlocked.
    private static func leaderboardShown(_ context: AgentToolContext) -> Bool {
        context.store.extrasUnlocked && AccountStore.shared.proAvailable
    }

    private static func account(_ context: AgentToolContext) async -> JSONValue {
        let accounts = AccountStore.shared
        guard let account = accounts.account else {
            return .obj(["signed_in": .bool(false), "note": .str("Not signed in. Settings › Account signs in with Apple or Telegram.")])
        }
        func until(_ date: Date?, lifetime: Bool) -> JSONValue? {
            guard let date else { return nil }
            return lifetime ? .str("lifetime") : .str(String(local(date).prefix(10)))
        }
        var fields: [String: JSONValue?] = [
            "signed_in": .bool(true), "name": .text(account.displayName),
            "tier": .str(accounts.isPro ? "pro" : accounts.isCore ? "core" : "member"),
            "pro_until": until(accounts.proUntil, lifetime: accounts.isLifetime),
            "core_until": until(accounts.coreUntil, lifetime: accounts.isCoreLifetime),
            "signed_in_with": .list(account.identities.map { .str($0.provider) }),
        ]
        if let points = account.points {
            fields["points"] = .obj([
                "total": .num(points.total), "days_used": .num(points.days), "feedback_sent": .num(points.sent),
                "bugs_fixed": .num(points.fixed), "ideas_adopted": .num(points.adopted),
                "pull_requests_merged": .num(points.merged), "adjusted": points.adjusted == 0 ? nil : .num(points.adjusted),
            ])
        }
        if let social = account.social {
            fields["shares_what_they_watch"] = .bool(social.sharing)
            fields["profile_shows_history"] = .bool(social.showsHistory)
        }
        if leaderboardShown(context) {
            async let all = try? Leaderboard.fetch(.allTime, token: AccountKeychain.token())
            async let month = try? Leaderboard.fetch(.lastMonth, token: AccountKeychain.token())
            let (allTime, lastMonth) = await (all, month)
            func place(_ board: Leaderboard?) -> JSONValue? {
                guard let me = board?.me else { return nil }
                guard me.shown else { return .str("left the leaderboards") }
                return .obj(["rank": me.rank.map { .num($0) } ?? .str("unranked"), "points": .num(me.points), "of": board.map { .num($0.count) }])
            }
            fields["leaderboard"] = .obj(["all_time": place(allTime), "last_30_days": place(lastMonth)])
        }
        return .obj(fields)
    }

    private static func leaderboard(_ args: AgentArguments, _ context: AgentToolContext) async throws -> JSONValue {
        guard leaderboardShown(context) else { throw AgentToolError("The points leaderboard isn't shown in this app.") }
        let period: Leaderboard.Period = try args.choice("period", ["all_time", "30_days"]) == "30_days" ? .lastMonth : .allTime
        let limit = try args.int("limit", in: 1...50, default: 10)
        let board = try await AgentToolKit.withTimeout(20, "Yingxia's server") { try await Leaderboard.fetch(period, token: AccountKeychain.token()) }
        let people: [JSONValue] = board.people.prefix(limit).map { entry in
            .obj(["rank": .num(entry.rank), "name": .str(entry.person.shownName), "points": .num(entry.points),
                  "tier": entry.tier == "member" ? nil : .text(entry.tier), "you": board.isMine(entry) ? .bool(true) : nil])
        }
        var me: JSONValue?
        if let mine = board.me {
            me = .obj(["rank": mine.rank.map { .num($0) }, "points": .num(mine.points), "shown": .bool(mine.shown)])
        }
        return .obj(["period": .str(period == .allTime ? "all_time" : "30_days"), "ranked": .num(board.count), "people": .list(people), "you": me])
    }
}
