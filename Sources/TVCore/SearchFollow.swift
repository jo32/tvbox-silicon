import Foundation

/// A source's match, not its title text, decides which series enters My Shows.
public enum SearchFollow {
    public static func item(details: TMDBMatch.Details?, choice: TMDBMatchStore.Choice?,
                            answer: TMDBMatch.Answer?) -> TMDBCatalog.Item? {
        guard let details, details.mediaType == .tv, details.id > 0,
              !details.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch choice {
        case .some(.none):
            return nil
        case .some(.work(let type, let id, _)):
            guard type == .tv, id == details.id else { return nil }
        case nil:
            guard let answer, answer.status == .matched, let match = answer.match,
                  match.mediaType == .tv, match.id == details.id else { return nil }
        }
        return TMDBCatalog.Item(id: details.id, mediaType: .tv, name: details.name, originalName: details.originalName,
                                year: details.year, overview: details.overview, poster: details.poster,
                                backdrop: details.backdrop, rating: details.rating,
                                genreIDs: details.genreItems?.map(\.id) ?? [], date: details.date,
                                ratings: details.ratings, votes: details.voteCount)
    }
}
