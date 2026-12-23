import SwiftUI
import TVCore
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// What a detail page knows about its title, for the rating badges' links (#8751): tapping a badge opens the site's
/// own page for the title when the app knows its ID there (Douban's subject, IMDb's title, TMDB's work), else the
/// site's search for its name. On iOS a site whose app is installed opens in it through its universal link, and the
/// browser answers where it is not. Apple TV has no browser, so its badges stay untappable.
struct RatingLinkContext: Equatable, Sendable {
    var mediaType: TMDBMatch.MediaType?
    var tmdbID: Int?
    var name: String
    var year: Int?
    var imdbID: String?
    var doubanID: String?
    var bangumiID: Int?

    init(mediaType: TMDBMatch.MediaType? = nil, tmdbID: Int? = nil, name: String = "", year: Int? = nil,
         imdbID: String? = nil, doubanID: String? = nil, bangumiID: Int? = nil) {
        self.mediaType = mediaType; self.tmdbID = tmdbID; self.name = name; self.year = year
        self.imdbID = imdbID; self.doubanID = doubanID; self.bangumiID = bangumiID
    }

    /// The site's page for the title, or its search for the title's name; nil only with nothing to look up at all.
    func url(for site: RatingValue.Site) -> URL? {
        // "&", "/" or "?" in a name ("Will & Grace", "Face/Off") would end the search there.
        let query = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=/?#"))) ?? ""
        switch site {
        case .douban:
            if let doubanID { return URL(string: "https://movie.douban.com/subject/\(doubanID)/") }
            return search(query).flatMap { URL(string: "https://m.douban.com/search/?query=\($0)") }
        case .bangumi:
            if let bangumiID { return URL(string: "https://bgm.tv/subject/\(bangumiID)") }
            return search(query).flatMap { URL(string: "https://bgm.tv/subject_search/\($0)?cat=2") }
        case .imdb:
            if let imdbID { return URL(string: "https://www.imdb.com/title/\(imdbID)/") }
            return search(query).flatMap { URL(string: "https://www.imdb.com/find/?q=\($0)") }
        case .tmdb:
            if let tmdbID, let mediaType { return URL(string: "https://www.themoviedb.org/\(mediaType.rawValue)/\(tmdbID)") }
            return search(query).flatMap { URL(string: "https://www.themoviedb.org/search?query=\($0)") }
        case .trakt:
            return search(query).flatMap { URL(string: "https://trakt.tv/search?query=\($0)") }
        case .tomatometer, .popcornmeter:
            return search(query).flatMap { URL(string: "https://www.rottentomatoes.com/search?search=\($0)") }
        case .metacritic:
            return search(query).flatMap { URL(string: "https://www.metacritic.com/search/\($0)/") }
        case .letterboxd:
            return search(query).flatMap { URL(string: "https://letterboxd.com/search/\($0)/") }
        }
    }

    /// A path piece is a query piece for every site here; nil only when the name is empty.
    private func search(_ query: String) -> String? {
        query.isEmpty ? nil : query
    }

    #if !os(tvOS)
    /// Open the site's page, in its app where one is installed: iOS opens universal links in their app when asked to,
    /// and Safari otherwise.
    static func open(_ url: URL) {
        #if os(iOS)
        UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { opened in
            if !opened { UIApplication.shared.open(url) }
        }
        #else
        NSWorkspace.shared.open(url)
        #endif
    }
    #endif
}

// The key exists on Apple TV too (its badges never become buttons, `RatingBadge`), so pages can set it unconditionally.
private struct RatingLinkContextKey: EnvironmentKey {
    static let defaultValue: RatingLinkContext? = nil
}

extension EnvironmentValues {
    /// Set on a detail page so every rating badge in it opens the title's page on its site when tapped.
    var ratingLinkContext: RatingLinkContext? {
        get { self[RatingLinkContextKey.self] }
        set { self[RatingLinkContextKey.self] = newValue }
    }
}
