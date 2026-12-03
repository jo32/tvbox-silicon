import Foundation

/// Continue Watching for a source whose titles last only as long as its plugin runs (#3938): a drive-link search source
/// answers details and plays only for ids its own search gave out since the app started, so after a restart the saved
/// title came back empty ("the plugin returned no content") though it still played from a fresh search. The source is
/// searched for the title again and the saved episode plays from the result that is that title.
extension CatalogClient {
    /// How many results of that search are tried: a search for a title lists it near the top, and each try asks the
    /// source twice more.
    static let refindLimit = 3

    /// Whether a result of the source's search is the saved title: its id, else its name.
    static func sameTitle(_ candidate: Video, as context: PlaybackHistoryContext) -> Bool {
        if candidate.id == context.videoID { return true }
        let saved = titleKey(context.videoName)
        return !saved.isEmpty && titleKey(candidate.name) == saved
    }

    /// A title as names compare: case, spaces and full-width spaces aside.
    static func titleKey(_ name: String) -> String {
        name.lowercased().filter { !$0.isWhitespace }
    }

    /// The saved title found again by the source's own search, its saved episode and a playable address for it; nil
    /// when the source can't search, or no result has that episode.
    public func refind(_ context: PlaybackHistoryContext) async throws -> (video: Video, episode: Episode, channel: Channel)? {
        guard site.searchable else { return nil }
        let keyword = SearchModel.sourceKeyword(context.videoName)
        guard !keyword.isEmpty else { return nil }
        let found = try await list(category: nil, query: keyword, page: 1).videos
        for candidate in found.filter({ Self.sameTitle($0, as: context) }).prefix(Self.refindLimit) {
            try Task.checkCancellation()
            guard let video = try? await detail(candidate.id), let episode = context.episode(in: video.episodes) else { continue }
            try Task.checkCancellation()
            if let channel = try? await playback(episode) { return (video, episode, channel) }
        }
        return nil
    }
}
