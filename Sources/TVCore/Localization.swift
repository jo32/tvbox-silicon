import Foundation

/// Shared by the SwiftUI app and core errors. Source keys are readable English.
/// Production follows Apple's per-app language selection; explicit languages are
/// useful for previews and tests and do not mutate global preferences.
public enum L10n {
    public static let supportedLanguages = ["en", "zh-Hans", "zh-Hant", "ja", "ko"]

    /// One of `supportedLanguages`: the match for `language`, or the language the app's UI is shown in.
    public static func resolvedLanguage(_ language: String? = nil) -> String {
        guard let language else { return Bundle.module.preferredLocalizations.first ?? "en" }
        let match = Bundle.preferredLocalizations(from: supportedLanguages, forPreferences: [language]).first ?? "en"
        return supportedLanguages.contains(match) ? match : "en"
    }

    public static func text(_ key: String, _ arguments: CVarArg..., language: String? = nil) -> String {
        let bundle: Bundle
        if let language {
            let selected = resolvedLanguage(language)
            bundle = Bundle.module.path(forResource: selected, ofType: "lproj").flatMap(Bundle.init(path:)) ?? Bundle.module
        } else { bundle = Bundle.module }
        let format = bundle.localizedString(forKey: key, value: key, table: "Localizable")
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: Locale(identifier: language ?? bundle.preferredLocalizations.first ?? "en"), arguments: arguments)
    }
}

/// A source's own words — a title, its synopsis, remarks and tags — shown in the script the app is
/// shown in: Traditional for a zh-Hant viewer, Simplified for zh-Hans, as written otherwise. Sources
/// mostly write Simplified, so without this every detail page stayed Simplified under a Traditional
/// interface. Display only: the raw text is what search, matching and history keep, so a title still
/// finds itself on its source. The novel reader's transforms do the converting (#1007).
///
/// Off unless Settings › Show Source Text in the App's Script is on: then every text stays as the
/// source wrote it, as before the setting existed.
public enum ContentText {
    /// Settings › Show Source Text in the App's Script; off by default.
    public static let key = "content.appScript"
    public static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }
    /// The setting means something only when the app is shown in Chinese.
    public static var offered: Bool { ["zh-Hans", "zh-Hant"].contains(L10n.resolvedLanguage()) }

    /// `enabled` nil reads the setting.
    public static func display(_ text: String, language: String? = nil, enabled: Bool? = nil) -> String {
        guard !text.isEmpty, enabled ?? isOn else { return text }
        switch L10n.resolvedLanguage(language) {
        case "zh-Hant": return NovelScript.traditional.convert(text)
        case "zh-Hans": return NovelScript.simplified.convert(text)
        default: return text
        }
    }
}

/// Counts on music rows and pages. English needs the singular ("1 song", not "1 songs"); the other languages say both alike.
public enum MusicCount {
    public static func songs(_ count: Int, language: String? = nil) -> String {
        count == 1 ? L10n.text("1 song", language: language) : L10n.text("%lld songs", count, language: language)
    }
    public static func playlists(_ count: Int, language: String? = nil) -> String {
        count == 1 ? L10n.text("1 playlist", language: language) : L10n.text("%lld playlists", count, language: language)
    }
    public static func albums(_ count: Int, language: String? = nil) -> String {
        count == 1 ? L10n.text("1 album", language: language) : L10n.text("%lld albums", count, language: language)
    }
    public static func artists(_ count: Int, language: String? = nil) -> String {
        count == 1 ? L10n.text("1 artist", language: language) : L10n.text("%lld artists", count, language: language)
    }
    public static func albumsAndPlaylists(_ count: Int, language: String? = nil) -> String {
        count == 1 ? L10n.text("1 album or playlist", language: language) : L10n.text("%lld albums and playlists", count, language: language)
    }
    /// The Delete button for picked downloads.
    public static func deleteSongs(_ count: Int, language: String? = nil) -> String {
        count == 1 ? L10n.text("Delete 1 Song", language: language) : L10n.text("Delete %lld Songs", count, language: language)
    }
}
