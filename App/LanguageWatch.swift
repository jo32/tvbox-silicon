import SwiftUI
import TVCore

/// What language the app is shown in, watched so that changing it shows at once, with no restart (#9171).
///
/// `L10n` reads the language wanted at each lookup, so every word comes out in the right one; nothing would ask it again
/// on its own, though — a view that has drawn itself has no reason to draw itself again, and its text was worked out the
/// last time it did. `RootView` gives the app's pages an `.id` of `language`, so a new language has every page built
/// again, as opening another profile does (`#1456`), and each reads its text in the new one.
///
/// Read whenever the language could have changed:
///   - Settings saved a choice (`AppLanguage.choose`)
///   - the app came back to the front: System Settings changes the device's language while the app is away, and says so
///     only sometimes
///   - the system said its language changed, with the app still open on a Mac or an iPad
@MainActor @Observable final class LanguageWatch {
    static let shared = LanguageWatch()

    /// The language the views are built in; a new one makes them build again.
    private(set) var language = L10n.resolvedLanguage()

    /// Kept only so the system's own word about a language change keeps arriving (`read()` reads it).
    private var systemLanguage: NSObjectProtocol?

    init() {
        _ = L10n.launchedLanguage
        // A Mac, or an iPhone with a second preferred language, can change the device's language under a running app;
        // this notification is the only word of it, and a page left open would otherwise keep the old words (#9171).
        systemLanguage = NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.read() }
        }
    }

    /// Reads the language again, and says so only when it changed. Returns whether it did.
    @discardableResult
    func read() -> Bool {
        // The preferences are read afresh: the language may be another one now (#9171).
        L10n.languageChanged()
        let current = L10n.resolvedLanguage()
        guard current != language else { return false }
        language = current
        Diagnostics.shared.record(.info, "app", "language changed: \(current)")
        #if os(iOS) || os(macOS)
        // A widget says its words in the snapshot's language too, so the snapshot is written again (#9171). A reload
        // every 20 seconds at most (WidgetReloadThrottle); a language change is far rarer than that.
        WidgetPublisher.shared.flush()
        #endif
        return true
    }
}

/// The dates and counts SwiftUI formats itself, in the app's language.
struct AppLocale: ViewModifier {
    @State private var watch = LanguageWatch.shared
    func body(content: Content) -> some View {
        // Reading the language draws this again when it changes.
        let _ = watch.language
        content.environment(\.locale, L10n.locale)
    }
}
