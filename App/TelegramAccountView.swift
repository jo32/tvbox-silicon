import SwiftUI
import TVCore

struct TelegramSettingsRow: View {
    @ObservedObject private var account = TelegramAccount.shared
    private var summary: String {
        if account.signedIn, let label = account.accountLabel { return label }
        return L10n.text(account.signedIn ? "Signed In" : "Not Signed In")
    }
    var body: some View {
        #if os(tvOS)
        TVSettingsLink(title: L10n.text("Telegram"), value: summary) { TelegramAccountView() }
        #else
        FormLink(symbol: "paperplane.fill", tint: .blue, title: L10n.text("Telegram"),
                 value: summary) { TelegramAccountView() }
        #endif
    }
}

/// Logs the viewer into Telegram itself; independent of Yingxia's feedback account.
struct TelegramAccountView: View {
    @ObservedObject private var account = TelegramAccount.shared
    @State private var apiID = ""
    @State private var apiHash = ""
    @State private var editingAPI = false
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
                    if let label = account.accountLabel { Text(label).foregroundStyle(.secondary) }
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
                    EmptyView()
                case .other(let message): Text(L10n.text(message))
                case .stopped:
                    Button(L10n.text("Sign In")) { account.start() }.settingsButton(prominent: true)
                case .starting, .closing: ProgressView()
                }
                if busy { ProgressView() }
                if !account.signedIn, account.state != .stopped, account.state != .unavailable, account.state != .closing {
                    Button(L10n.text("Cancel")) { account.cancelSignIn() }.settingsButton()
                        .disabled(busy)
                }
                if let error = failure ?? account.error {
                    Text(error).foregroundStyle(.red)
                    #if !os(tvOS)
                        .textSelection(.enabled)
                    #endif
                }
            }
            if account.savedAPIID != nil || account.state == .stopped || account.state == .unavailable {
                SettingsGroup(footer: L10n.text("Get your own API ID and API hash at my.telegram.org. Signing in with a third-party client may trigger Telegram account restrictions. Your API credentials are stored in the Keychain on this device.")) {
                    if let id = account.savedAPIID {
                        Label(L10n.text("API Credentials Saved"), systemImage: "checkmark.circle.fill")
                        LabeledContent(L10n.text("Telegram API ID"), value: String(id))
                    }
                    if account.state == .stopped || account.state == .unavailable {
                        if account.savedAPIID == nil || editingAPI {
                            TextField(L10n.text("Telegram API ID"), text: $apiID)
                            SecureField(L10n.text("Telegram API hash"), text: $apiHash)
                            Button(L10n.text("Save API Credentials")) {
                                editCredentials { try account.saveCredentials(id: apiID, hash: apiHash) }
                            }.settingsButton()
                                .disabled(apiID.isEmpty || apiHash.isEmpty)
                            if editingAPI {
                                Button(L10n.text("Cancel")) { clearCredentialFields() }.settingsButton()
                            }
                        } else if let id = account.savedAPIID {
                            Button(L10n.text("Edit API Credentials")) {
                                apiID = String(id)
                                editingAPI = true
                            }.settingsButton()
                        }
                    }
                    if account.state == .stopped, account.savedAPIID != nil, !editingAPI {
                        Button(L10n.text("Remove API Credentials"), role: .destructive) {
                            editCredentials { try account.removeCredentials() }
                        }.settingsButton()
                    }
                }
            }
        }
        .task {
            account.refreshConfiguration()
            await account.refreshAccountLabel()
        }
    }

    private func editCredentials(_ edit: () throws -> Void) {
        failure = nil
        do {
            try edit()
            clearCredentialFields()
        } catch { failure = L10n.text(error.localizedDescription) }
    }
    private func clearCredentialFields() {
        apiID = ""
        apiHash = ""
        editingAPI = false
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
