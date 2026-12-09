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
