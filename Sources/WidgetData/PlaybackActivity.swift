#if os(iOS)
import ActivityKit

/// Shared Live Activity attributes for the currently playing lyrics or subtitles.
/// The title and text live in the content state so one activity can follow track
/// and episode changes without being restarted.
public struct PlaybackActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var title: String
        public var subtitle: String
        public var kind: String
        public var line: String
        public var next: String
        public var isPlaying: Bool

        public init(title: String, subtitle: String, kind: String, line: String, next: String, isPlaying: Bool) {
            self.title = title
            self.subtitle = subtitle
            self.kind = kind
            self.line = line
            self.next = next
            self.isPlaying = isPlaying
        }
    }

    public init() {}
}
#endif
