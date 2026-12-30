import Foundation

/// Playback History narrowed to one source for the visit (#10816), beside hiding a source's history for good.
public enum HistorySourcePick {
    public struct Source: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
    }

    /// The source a line came from. Each drive in Cloud Files counts as one of its own.
    public static func key(_ context: PlaybackHistoryContext) -> String {
        context.sourceKey == CloudFiles.sourceKey ? context.episodeFlag : context.origin.absoluteString + "|" + context.sourceKey
    }

    /// The sources of `entries` (newest first), once each, in the order their newest title was watched.
    public static func sources(_ entries: [PlaybackHistoryEntry]) -> [Source] {
        var seen = Set<String>()
        return entries.compactMap { entry in
            let context = entry.context, id = key(context)
            guard seen.insert(id).inserted else { return nil }
            return Source(id: id, name: context.sourceName.isEmpty ? context.sourceKey : context.sourceName)
        }
    }

    public static func filter(_ entries: [PlaybackHistoryEntry], source: String) -> [PlaybackHistoryEntry] {
        entries.filter { key($0.context) == source }
    }
}
