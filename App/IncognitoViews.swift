import SwiftUI
import TVCore

// Incognito mode (#3021). The switch is `Incognito` in TVCore, which every history writer asks; here are the places it
// shows besides its tab and sidebar rows: the reminder on section pages, and Apple TV's row in More.

extension Incognito {
    /// What it does, in one line, for the reminder's menu.
    static var summary: String {
        L10n.text("Nothing you watch, read or search is saved to history.")
    }
}

extension View {
    /// A section's page while incognito is on: a small crossed-out eye at the top, so nobody forgets it is on.
    /// iPhone, iPad and Mac: in the toolbar's leading place, a menu that says what it means and turns it off.
    /// Apple TV, whose pages have no toolbar: a quiet label at the top, which focus passes by.
    func incognitoIndicator() -> some View { modifier(IncognitoIndicator()) }
}

private struct IncognitoIndicator: ViewModifier {
    func body(content: Content) -> some View {
        let on = Incognito.shared.isOn
        #if os(tvOS)
        content.overlay(alignment: .top) {
            if on {
                Label(AppSection.incognito.title, systemImage: "eye.slash.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .glassSurface(.regular, in: Capsule())
                    .padding(.top, 20)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        #else
        content.toolbar {
            if on {
                #if os(macOS)
                ToolbarItem(placement: .navigation) { IncognitoMenu() }
                #else
                ToolbarItem(placement: .topBarLeading) { IncognitoMenu() }
                #endif
            }
        }
        #endif
    }
}

#if !os(tvOS)
/// The reminder's button: says what incognito means, and turns it off.
private struct IncognitoMenu: View {
    var body: some View {
        Menu {
            Text(Incognito.summary)
            Button(L10n.text("Turn Off Incognito"), menuIcon: "eye") { withAnimation(.smooth) { Incognito.shared.isOn = false } }
        } label: {
            Label(L10n.text("Incognito Is On"), systemImage: "eye.slash")
        }
        .accessibilityIdentifier("incognito.indicator")
        #if os(macOS)
        .help(L10n.text("Incognito Is On"))
        #endif
    }
}
#endif

/// The reminder inside a reader, whose own controls replace the section page's toolbar: without it,
/// progress quietly not being kept reads as a bug (#7645). Callers show it only while incognito is on
/// and style it to their bar.
struct IncognitoReaderBadge: View {
    var body: some View {
        #if os(tvOS)
        Image(systemName: "eye.slash.fill")
            .font(.system(size: 22, weight: .semibold))
            .accessibilityLabel(L10n.text("Incognito Is On"))
        #else
        Menu {
            Text(Incognito.summary)
            Button(L10n.text("Turn Off Incognito"), menuIcon: "eye") { withAnimation(.smooth) { Incognito.shared.isOn = false } }
        } label: {
            Image(systemName: "eye.slash")
        }
        .menuStyle(.button)
        .accessibilityLabel(L10n.text("Incognito Is On"))
        .accessibilityIdentifier("incognito.reader")
        #endif
    }
}

#if os(tvOS)
/// Incognito in the More list on tvOS 17 and 18: a row that turns it on or off, as the sidebar item does on tvOS 26.
struct IncognitoTVRow: View {
    var body: some View {
        let on = Incognito.shared.isOn
        Button { Incognito.shared.toggle() } label: {
            HStack {
                Label(AppSection.incognito.title, systemImage: AppSection.incognito.icon)
                Spacer(minLength: 20)
                Text(L10n.text(on ? "On" : "Off")).foregroundStyle(.secondary)
            }
        }
        .accessibilityValue(L10n.text(on ? "On" : "Off"))
    }
}
#endif
