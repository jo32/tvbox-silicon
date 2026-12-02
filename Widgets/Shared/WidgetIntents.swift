#if os(iOS) || os(macOS)
import AppIntents
import Foundation

// The widgets' buttons. Compiled into the app as well as the extension: the music intents are AudioPlaybackIntents,
// which the system runs in the app's process (starting it in the background if need be), and the open intent opens
// the app. The app connects them at launch (App/WidgetLinks.swift).

/// What the music buttons ask for.
enum WidgetMusicCommand: String, Sendable {
    case toggle, play, pause, next, previous, playLiked, shuffleLiked
}

/// The app's handlers. Nil in the widget extension, where these intents don't run.
@MainActor enum WidgetCommands {
    static var music: ((WidgetMusicCommand) async -> Void)?
    static var opener: ((URL) -> Void)?

    static func run(_ command: WidgetMusicCommand) async {
        // Started for the intent: the scene that connects the handler may still be coming up.
        for _ in 0..<30 where music == nil { try? await Task.sleep(for: .milliseconds(100)) }
        await music?(command)
    }

    static func open(_ url: URL) async {
        for _ in 0..<30 where opener == nil { try? await Task.sleep(for: .milliseconds(100)) }
        opener?(url)
    }
}

struct WidgetPlayPauseIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("Play or Pause", table: "Widgets")
    static let isDiscoverable = false
    init() {}
    @MainActor func perform() async throws -> some IntentResult {
        await WidgetCommands.run(.toggle)
        return .result()
    }
}

struct WidgetNextTrackIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("Next Song", table: "Widgets")
    static let isDiscoverable = false
    init() {}
    @MainActor func perform() async throws -> some IntentResult {
        await WidgetCommands.run(.next)
        return .result()
    }
}

struct WidgetPreviousTrackIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("Previous Song", table: "Widgets")
    static let isDiscoverable = false
    init() {}
    @MainActor func perform() async throws -> some IntentResult {
        await WidgetCommands.run(.previous)
        return .result()
    }
}

struct WidgetPlayLikedIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("Play Liked Songs", table: "Widgets")
    static let isDiscoverable = false
    @Parameter(title: LocalizedStringResource("Shuffle", table: "Widgets"))
    var shuffle: Bool
    init() {}
    init(shuffle: Bool) { self.shuffle = shuffle }
    @MainActor func perform() async throws -> some IntentResult {
        await WidgetCommands.run(shuffle ? .shuffleLiked : .playLiked)
        return .result()
    }
}

/// Opens a `WidgetLink` in the app: the small Quick Actions widget's buttons (a small widget has one tap target, so
/// its four buttons are intents rather than links).
struct WidgetOpenIntent: AppIntent {
    static let title = LocalizedStringResource("Open in Yingxia", table: "Widgets")
    static let isDiscoverable = false
    static let openAppWhenRun = true
    @Parameter(title: LocalizedStringResource("Link", table: "Widgets"))
    var link: String
    init() {}
    init(_ url: URL) { link = url.absoluteString }
    @MainActor func perform() async throws -> some IntentResult {
        if let url = URL(string: link) { await WidgetCommands.open(url) }
        return .result()
    }
}

/// Control Center's music toggle.
@available(iOS 18, macOS 26, *)
struct WidgetSetPlayingIntent: SetValueIntent, AudioPlaybackIntent {
    static let title = LocalizedStringResource("Play or Pause", table: "Widgets")
    static let isDiscoverable = false
    @Parameter(title: LocalizedStringResource("Playing", table: "Widgets"))
    var value: Bool
    init() {}
    @MainActor func perform() async throws -> some IntentResult {
        await WidgetCommands.run(value ? .play : .pause)
        return .result()
    }
}
#endif
