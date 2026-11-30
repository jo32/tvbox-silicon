import SwiftUI
import TVCore

struct TelegramSettingsRow: View {
    @ObservedObject private var account = TelegramAccount.shared
    var body: some View {
        // Builds without Telegram credentials have no sign-in to offer.
        if TelegramAccount.isAvailable { row }
    }
    @ViewBuilder private var row: some View {
        #if os(tvOS)
        TVSettingsLink(title: L10n.text("Telegram"), value: L10n.text(account.signedIn ? "Signed In" : "Not Signed In")) { TelegramAccountView() }
        #else
        FormLink(symbol: "paperplane.fill", tint: .blue, title: L10n.text("Telegram"),
                 value: L10n.text(account.signedIn ? "Signed In" : "Not Signed In")) { TelegramAccountView() }
        #endif
    }
}

/// Logs the viewer into Telegram itself; independent of Yingxia's feedback account.
struct TelegramAccountView: View {
    @ObservedObject private var account = TelegramAccount.shared
    @State private var phone = ""
    @State private var code = ""
    @State private var password = ""
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        SettingsPage(title: L10n.text("Telegram"), symbol: "paperplane") {
            SettingsGroup(footer: L10n.text("Your Telegram session stays on this device. Add a public channel address under Subscriptions after signing in.")) {
                switch account.state {
                case .ready:
                    Label(L10n.text("Signed In"), systemImage: "checkmark.circle.fill")
                    Button(L10n.text("Sign Out"), role: .destructive) { perform { try await account.signOut() } }.settingsButton()
                case .phone:
                    TextField(L10n.text("Phone number with country code"), text: $phone)
                        .textContentType(.telephoneNumber)
                    Button(L10n.text("Continue")) { perform { try await account.phone(phone) } }.settingsButton(prominent: true)
                        .disabled(phone.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                    Button(L10n.text("Sign in with QR code")) { perform { try await account.qr() } }.settingsButton()
                case .code:
                    SecureField(L10n.text("Telegram login code"), text: $code).textContentType(.oneTimeCode)
                    Button(L10n.text("Continue")) { perform { try await account.code(code); code = "" } }.settingsButton(prominent: true)
                        .disabled(code.isEmpty || busy)
                case .password(let hint):
                    SecureField(L10n.text("Two-step verification password"), text: $password)
                    if !hint.isEmpty { Text(hint).foregroundStyle(.secondary) }
                    Button(L10n.text("Sign In")) { perform { try await account.password(password); password = "" } }.settingsButton(prominent: true)
                        .disabled(password.isEmpty || busy)
                case .qr(let link):
                    if let image = QRCode.image(link) { Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit().frame(width: 220, height: 220) }
                    Text(L10n.text("In Telegram, open Settings → Devices → Link Desktop Device and scan this code."))
                    TextField(L10n.text("Phone number with country code"), text: $phone)
                        .textContentType(.telephoneNumber)
                    Button(L10n.text("Use phone number")) { perform { try await account.phone(phone) } }.settingsButton()
                        .disabled(phone.isEmpty || busy)
                case .unavailable:
                    Text(L10n.text("Telegram sign-in is unavailable in this build."))
                case .other(let message): Text(L10n.text(message))
                case .stopped:
                    Button(L10n.text("Sign In")) { account.start() }.settingsButton(prominent: true)
                case .starting, .closing: ProgressView()
                }
                if busy { ProgressView() }
                if let error = failure ?? account.error {
                    Text(error).foregroundStyle(.red)
                    #if !os(tvOS)
                        .textSelection(.enabled)
                    #endif
                }
            }
        }
        .task { account.start() }
    }
    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        busy = true; failure = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await operation() }
            catch { failure = L10n.text(error.localizedDescription) }
        }
    }
}
