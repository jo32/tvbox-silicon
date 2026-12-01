import Foundation
import TVCore

/// Subtitles the assistant translates as they play (`LiveSubtitleTranslator`): Translate with Assistant in the player's
/// Subtitles menu, for each of its two subtitles. Like AI Sort, it is offered only once the assistant is on and
/// connected, so it never asks anyone to set something up.
@MainActor enum AssistantSubtitles {
    static var isAvailable: Bool { AgentSettings.isEnabled && AgentSettings.connection != nil }

    /// The viewer's choice for a slot, kept for the next video: a series watched translated stays translated.
    static func isOn(_ slot: SubtitleStyle.Slot) -> Bool { UserDefaults.standard.bool(forKey: key(slot)) }
    static func set(_ on: Bool, for slot: SubtitleStyle.Slot) { UserDefaults.standard.set(on, forKey: key(slot)) }
    private static func key(_ slot: SubtitleStyle.Slot) -> String { slot == .secondary ? "player.aiTranslatesSecondary" : "player.aiTranslates" }

    /// Into the language the app is shown in.
    static var target: String { L10n.resolvedLanguage() }
    /// That language's own name: “한국어”, “中文（简体）”.
    static var languageName: String { Locale(identifier: target).localizedString(forIdentifier: target) ?? target }

    /// The assistant's client and model, as AI Sort makes them.
    nonisolated static func connect() async throws -> LiveSubtitleTranslator.Connection {
        guard let connection = AgentSettings.connection else {
            throw AgentFailure(.notSignedIn, L10n.text("Choose how the assistant connects to a model in Settings › Assistant."))
        }
        let client = try AgentClients.make(connection)
        var model = AgentSettings.model ?? ""
        if model.isEmpty { model = try await client.models().first?.id ?? "" }
        return (client, model)
    }

    /// The line under the menu's toggle: what the translation is doing, when there is something to say.
    static func status(_ state: LiveSubtitleTranslator.State?) -> String? {
        switch state {
        case .translating: L10n.text("Translating…")
        case .sameLanguage: L10n.text("These subtitles are already in %@.", languageName)
        case .failed(let message): message
        case .ready, nil: nil
        }
    }
}
