import Foundation

/// Shared by the SwiftUI app and core errors. Source keys are readable English.
/// Production follows Apple's per-app language selection; explicit languages are
/// useful for previews and tests and do not mutate global preferences.
///
/// The language is worked out from the preferences in force, not taken from the bundle's own, which are fixed when the
/// process starts: a new system language, or one chosen in Settings, shows as soon as the views are built again (#9171).
/// `text` is called for every word of every page, so what the preferences come to is kept until `languageChanged()` says
/// to read them again — which is called by whoever noticed the change, before it reads the language.
public enum L10n {
    public static let supportedLanguages = ["en", "zh-Hans", "zh-Hant", "ja", "ko"]

    /// The languages to show text in, most wanted first: the app's own choice (`AppleLanguages` in the app's defaults,
    /// which Settings and System Settings › Applications write), then the device's, and the bundle's own last, which is
    /// what an older build had fixed.
    public static func languagePreferences(_ defaults: UserDefaults = .standard) -> [String] {
        let chosen = defaults.stringArray(forKey: AppleLanguagesKey) ?? []
        var wanted: [String] = []
        for language in chosen + Locale.preferredLanguages where !language.isEmpty && !wanted.contains(language) {
            wanted.append(language)
        }
        if let launched = Bundle.module.preferredLocalizations.first { wanted.append(launched) }
        return wanted
    }

    /// The `AppleLanguages` key: the app's own languages, as Apple's per-app language selection keeps them.
    public static let AppleLanguagesKey = "AppleLanguages"

    /// One of `supportedLanguages`: the match for `language`, or the language the app's UI is shown in. `preferences`
    /// nil reads the preferences in force, as of the last `languageChanged()`; a list is a value, so it can be tested.
    public static func resolvedLanguage(_ language: String? = nil, preferences: [String]? = nil) -> String {
        if let language { return match([language]) }
        if let preferences { return match(preferences) }
        // A page reads hundreds of keys: the preferences are read once, not once a key. The reading itself
        // stays outside the lock — it asks the defaults and the bundle, and every word of every page waits
        // on this lock in `bundle(for:)` — so a language change landing mid-read is caught by the
        // generation instead: `languageChanged()` moves it on, and a result worked out for the language
        // before is neither kept nor answered with, only read again.
        while true {
            lock.lock()
            let known = current
            let started = generation
            lock.unlock()
            if let known { return known }
            let resolved = match(languagePreferences())
            lock.lock()
            if generation == started {
                current = resolved
                lock.unlock()
                return resolved
            }
            lock.unlock()
        }
    }

    /// Forgets the language worked out, so the next lookup reads the preferences again and answers for the language in
    /// force now. Called when the language may have changed — Settings saving a choice, the app returning to the front,
    /// the system saying its language did (#9171) — before the new language is read.
    public static func languageChanged() {
        // Known before anything can change it.
        _ = launchedLanguage
        lock.lock()
        current = nil
        generation &+= 1
        lock.unlock()
    }

    /// The language the app was opened in: what the system draws in the app (the Mac's menu bar, a search field's
    /// Cancel) stays in it until the app is opened again.
    public static let launchedLanguage = match(languagePreferences())

    /// Dates, counts and the names of languages and countries, in the language the app is shown in. `Locale.current`
    /// keeps the one the app was opened in, so a language chosen since takes its place there; the region and the
    /// device's clock and calendar stay (#9171).
    public static var locale: Locale {
        let language = resolvedLanguage()
        return language == launchedLanguage ? .autoupdatingCurrent : locale(language, like: .current)
    }

    static func locale(_ language: String, like current: Locale) -> Locale {
        var components = Locale.Components(locale: current)
        components.languageComponents = Locale.Language.Components(identifier: language)
        components.languageComponents.region = current.region
        return Locale(components: components)
    }

    /// One of `supportedLanguages` for a list of wanted languages: the first that matches, region names resolved
    /// (`zh-TW` is `zh-Hant`, `zh-CN` is `zh-Hans`), and English when none does.
    public static func match(_ preferences: [String]) -> String {
        guard !preferences.isEmpty else { return "en" }
        let match = Bundle.preferredLocalizations(from: supportedLanguages, forPreferences: preferences).first ?? "en"
        return supportedLanguages.contains(match) ? match : "en"
    }

    public static func text(_ key: String, _ arguments: CVarArg..., language: String? = nil) -> String {
        let selected = resolvedLanguage(language)
        let format = bundle(for: selected).localizedString(forKey: key, value: key, table: "Localizable")
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: Locale(identifier: selected), arguments: arguments)
    }

    /// The `.lproj` of `language` in TVCore's resources. Read once each: a page of text looks up hundreds of keys.
    private static func bundle(for language: String) -> Bundle {
        lock.lock()
        defer { lock.unlock() }
        if let known = bundles[language] { return known }
        let found = Bundle.module.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? Bundle.module
        bundles[language] = found
        return found
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var bundles: [String: Bundle] = [:]
    /// The language worked out last; nil again once `languageChanged()` says to read the preferences.
    nonisolated(unsafe) private static var current: String?
    /// Moved on by every `languageChanged()`, so a reading of the preferences that straddles one is
    /// recognised as answering for the language before it and thrown away. Guarded by `lock`, as `current` is.
    nonisolated(unsafe) private static var generation = 0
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
