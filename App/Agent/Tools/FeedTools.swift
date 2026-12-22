import SwiftUI
import TVCore

/// The viewer's RSS feeds (Sources › RSS, #6035): what their feeds have, and one article's text to summarize or answer
/// about. Articles come from what the app already saved; reading one marks it read, as opening it in the reader does.
@MainActor enum FeedTools {
    static func make(_ context: AgentToolContext) -> [AppTool] {
        [
            AppTool("rss_articles", .read, """
                The viewer's RSS feeds (Sources › RSS) with their unread counts, and articles, newest first, each \
                with an article_id for rss_read. Give feed_id for one feed's articles, unread_only, or query to find \
                articles by title. Off feeds are left out of the articles unless feed_id names one.
                """, Schema.object([
                    "feed_id": Schema.string("One feed's id, from an earlier answer."),
                    "unread_only": Schema.boolean("Only unread articles."),
                    "query": Schema.string("Only articles whose title contains this text."),
                    "limit": Schema.integer("How many articles (default 15).", minimum: 1, maximum: 30),
                ])) { args in try await articles(args, context) },

            AppTool("rss_read", .read, """
                Reads one article's text (article_id from rss_articles), to summarize it or answer about it, and \
                marks it read. open: true also shows it in the app's reader.
                """, Schema.object([
                    "article_id": Schema.string("An article_id from rss_articles."),
                    "open": Schema.boolean("Also open it on screen (default false)."),
                ], required: ["article_id"])) { args in try await read(args, context) },
        ]
    }

    nonisolated static func feedID(_ address: URL) -> String { "rss_" + AgentToolKit.digest(address.absoluteString).prefix(10) }
    nonisolated static func articleID(_ article: FeedArticle) -> String { "a_" + AgentToolKit.digest(article.id).prefix(12) }

    private static func feeds() throws -> [FeedSubscription] {
        let feeds = FeedStore.shared.feeds
        guard !feeds.isEmpty else { throw AgentToolError("The viewer has no RSS feeds; they add them in Sources › RSS.") }
        return feeds
    }

    private static func articles(_ args: AgentArguments, _ context: AgentToolContext) async throws -> JSONValue {
        let feeds = try feeds()
        let limit = try args.int("limit", in: 1...30, default: 15)
        let unreadOnly = try args.bool("unread_only") ?? false
        let query = try args.string("query")
        var feed: FeedSubscription?
        if let id = try args.string("feed_id") {
            guard let found = feeds.first(where: { feedID($0.address) == id }) else { throw AgentToolError("No feed has the id `\(id)`.") }
            feed = found
        }
        let address = feed?.address
        let on = Set(feeds.filter(\.isEnabled).map(\.address)), listLimit = FeedStore.listLimit
        // Read off the main thread, as the RSS page reads its list.
        let loaded = await Task.detached(priority: .userInitiated) {
            if let address { return FeedLibrary.shared.articles(in: address) }
            return FeedLibrary.shared.newestArticles(limit: listLimit, among: on)
        }.value
        let titles = Dictionary(feeds.map { ($0.address, $0.title) }, uniquingKeysWith: { first, _ in first })
        let matched = loaded.filter { article in
            (!unreadOnly || !article.read) && (query.map { article.item.title.localizedCaseInsensitiveContains($0) } ?? true)
        }
        let items: [JSONValue] = matched.prefix(limit).map { article in
            context.articles[articleID(article)] = article
            return .obj([
                "article_id": .str(articleID(article)), "title": .str(article.item.title),
                "feed": .text(titles[article.feed]), "author": .text(article.item.author),
                "published": (article.item.published ?? article.item.updated).map { .str(AgentLookup.isoDate($0)) },
                "read": article.read ? .bool(true) : nil,
                "summary": .text(article.item.summary.map { AgentToolKit.clip($0, 160) }),
            ])
        }
        let feedList: [JSONValue] = feed == nil ? feeds.prefix(30).map { feed in
            .obj(["feed_id": .str(feedID(feed.address)), "title": .str(feed.title), "unread": .num(feed.unread ?? 0),
                  "off": feed.isEnabled ? nil : .bool(true), "failing": feed.isFailed ? .bool(true) : nil])
        } : []
        return .obj([
            "feeds": feedList.isEmpty ? nil : .list(feedList), "feed_count": feed == nil ? .num(feeds.count) : nil,
            "articles": .list(items), "more": matched.count > limit ? .num(matched.count - limit) : nil,
            "note": items.isEmpty ? .str("No saved articles match; the RSS page refreshes feeds when it opens.") : nil,
        ])
    }

    private static func read(_ args: AgentArguments, _ context: AgentToolContext) async throws -> JSONValue {
        _ = try feeds()
        let id = try args.requiredString("article_id")
        var article = context.articles[id]
        if article == nil {
            // From an earlier conversation: look through what is saved.
            article = await Task.detached(priority: .userInitiated) {
                FeedLibrary.shared.newestArticles(limit: 2_000).first { FeedTools.articleID($0) == id }
            }.value
        }
        guard let article else { throw AgentToolError("No article has the id `\(id)`. Call rss_articles.") }
        let feed = article.feed, itemID = article.item.id, summary = article.item.summary
        let paragraphs = await Task.detached(priority: .userInitiated) {
            await FeedLibrary.shared.paragraphs(of: itemID, in: feed) ?? summary.map { [$0] } ?? []
        }.value
        FeedStore.shared.setRead(true, article: article)
        let title = FeedStore.shared.title(of: feed)
        if try args.bool("open") == true {
            try await AgentNavigator.push(Route { AnyView(FeedReaderView(article: article, feedTitle: title)) }, in: .sites, store: context.store)
        }
        let text = paragraphs.joined(separator: "\n\n")
        return .obj([
            "title": .str(article.item.title), "feed": .str(title), "author": .text(article.item.author),
            "published": (article.item.published ?? article.item.updated).map { .str(AgentLookup.isoDate($0)) },
            "text": .str(AgentToolKit.clip(text, 6_000)), "cut": text.count > 6_000 ? .bool(true) : nil,
            "link": article.item.link.map { .str($0.absoluteString) },
            "note": text.isEmpty ? .str("This article has no text in the feed; only its link.") : nil,
        ])
    }
}
