import Foundation

/// The description on a film's detail page in the app's language (#8290, #8291): a synopsis written in Traditional
/// Chinese shows in Simplified under a Simplified app, and one written in Simplified shows in Traditional under a
/// Traditional app. Reuses the novel reader's ICU transforms (`NovelScript`). Display only: the raw text is what
/// search, matching and history keep.
///
/// Either setting converts the synopsis. Other source text follows ContentText alone.
public enum DetailScript {
    /// Settings › Detail Description Follows the App's Language.
    public static let key = "content.detailScript"

    /// Whether the viewer has the detail description converted.
    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key)
    }

    /// The setting means something only when the app is shown in Chinese.
    public static func offered(_ language: String? = nil) -> Bool {
        ["zh-Hans", "zh-Hant"].contains(L10n.resolvedLanguage(language))
    }

    /// `text` in the script the app is shown in: Traditional converted to Simplified for zh-Hans, Simplified converted
    /// to Traditional for zh-Hant. Unchanged in other languages, when empty, or when the detail setting and the
    /// all-source setting (`ContentText`) are both off. Nil reads the stored settings.
    public static func display(_ text: String, language: String? = nil, detailOn: Bool? = nil, contentOn: Bool? = nil) -> String {
        ContentText.display(text, language: language, enabled: (contentOn ?? ContentText.isOn) || (detailOn ?? isOn()))
    }
}
