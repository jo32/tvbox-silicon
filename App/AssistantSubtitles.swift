import Foundation
import SwiftUI
import TVCore

/// Subtitles translated as they play (`LiveSubtitleTranslator`): the Translate toggle in the player's Subtitles menu,
/// for each of its two subtitles, by the engine Settings › Playback › Translation Engine chose
/// (`SubtitleTranslationEngine`). It is offered where one of them runs without being set up: the device's own
/// translation, or an assistant that is on and connected.
@MainActor enum AssistantSubtitles {
    static var isAvailable: Bool { SubtitleTranslationEngine.current != nil }

    /// The translator for one subtitle, by the engine in use; nil when none runs here. `connect` stands in for making
    /// the assistant's connection, for callers that share one between translators (comic pages translated side by side).
    static func translator(title: String?, cues: @escaping (Int64, Int64) -> [SubtitleDocument.Cue],
                           connect: (() async throws -> LiveSubtitleTranslator.Connection)? = nil) -> LiveSubtitleTranslator? {
        switch SubtitleTranslationEngine.current {
        case .onDevice:
            guard let device = SubtitleTranslation.translator else { return nil }
            SubtitleTranslationSetup.askAgain()
            return LiveSubtitleTranslator(target: target, title: title, cues: cues, device: device)
        case .assistant: return LiveSubtitleTranslator(target: target, title: title, cues: cues, connect: connect ?? Self.connect)
        case nil: return nil
        }
    }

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

extension SubtitleTranslationEngine: Identifiable {
    public var id: String { rawValue }
    var title: String { self == .onDevice ? L10n.text("On-Device") : L10n.text("Assistant") }

    static let key = "subtitles.translationEngine"
    /// Apple's Translation runs here (`SubtitleTranslationSetup`).
    static var onDeviceAvailable: Bool { SubtitleTranslation.translator != nil }
    @MainActor static var assistantAvailable: Bool { AgentSettings.isEnabled && AgentSettings.connection != nil }

    /// The viewer's choice, if any.
    static var chosen: Self? { UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) }

    /// The engine that translates now; nil when neither runs here.
    @MainActor static var current: Self? {
        resolve(chosen: chosen, onDevice: onDeviceAvailable, assistant: assistantAvailable)
    }

    @MainActor static func choose(_ engine: Self) { UserDefaults.standard.set(engine.rawValue, forKey: key) }

    /// The player menu's toggle for this engine.
    var toggleTitle: String { self == .onDevice ? L10n.text("Translate on Device") : L10n.text("Translate with Assistant") }

    static var note: String {
        L10n.text("How subtitles are translated from the player's Subtitles menu. On-Device uses Apple's translation on this device: free, nothing is sent anywhere, and each language downloads once, the first time it's needed. Assistant uses the model set up in Settings › Assistant.")
    }
}

#if !os(tvOS)
/// Settings › Playback › Translation Engine: there only where the device translates, as otherwise the assistant is the
/// one engine there is.
struct SubtitleTranslationEnginePicker: View {
    /// The note under the title, as on the Mac; iPhone and iPad show `footer` under the group instead.
    var showsNote = true
    @StoredSetting(SubtitleTranslationEngine.key) private var chosen = ""

    var body: some View {
        if SubtitleTranslationEngine.onDeviceAvailable {
            Picker(selection: Binding(get: { selection }, set: { chosen = $0.rawValue })) {
                ForEach(SubtitleTranslationEngine.allCases) { Text($0.title).tag($0) }
            } label: {
                FormLabel(symbol: "translate", tint: .orange, title: L10n.text("Translation Engine"), subtitle: showsNote ? note : nil)
            }
            .accessibilityIdentifier("settings.translationEngine")
        }
    }

    private var selection: SubtitleTranslationEngine {
        SubtitleTranslationEngine(rawValue: chosen) ?? SubtitleTranslationEngine.current ?? .onDevice
    }

    private var note: String { Self.footer(chosen: chosen) }

    /// What the choice does, and that the assistant isn't there yet when it is chosen without being set up.
    @MainActor static func footer(chosen: String) -> String {
        guard SubtitleTranslationEngine(rawValue: chosen) == .assistant, !SubtitleTranslationEngine.assistantAvailable else {
            return SubtitleTranslationEngine.note
        }
        return SubtitleTranslationEngine.note + " " + L10n.text("The assistant isn't set up, so subtitles are translated on this device for now.")
    }
}

/// iPhone and iPad: the picker (`content`) in a group of its own, its note as the group's footer. The footer reads the
/// choice here, so choosing Assistant while it isn't set up says so at once rather than the next time the page opens.
struct SubtitleTranslationEngineGroup<Content: View>: View {
    @StoredSetting(SubtitleTranslationEngine.key) private var chosen = ""
    @ViewBuilder var content: Content
    var body: some View {
        SettingsGroup(footer: SubtitleTranslationEnginePicker.footer(chosen: chosen)) { content }
    }
}
#endif
