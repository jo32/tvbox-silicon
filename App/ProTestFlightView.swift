import SwiftUI
import TVCore

#if !os(tvOS)
/// Settings › Account › Join Yingxia Pro on TestFlight, for Pro members: what the Telegram bot's /pro does, in the app
/// (yingxia-accounts src/tfapp.ts, the same rules). Enter an address, then the 6-digit code emailed to it, and App Store
/// Connect invites it to Yingxia Pro. One address per Pro account; it can change every 90 days. Not on Apple TV: the
/// invitation is opened on iPhone, iPad or Mac.
struct ProTestFlightView: View {
    @State private var accounts = AccountStore.shared
    @State private var status: ProTestFlight?
    @State private var loading = true
    @State private var email = ""
    @State private var code = ""
    /// Asking for a code for another address while one waits to be entered.
    @State private var anotherAddress = false
    @State private var error: String?
    @State private var notice: String?
    @FocusState private var codeFocused: Bool

    var body: some View {
        SettingsPage(title: L10n.text("Yingxia Pro on TestFlight"), symbol: "airplane", glassCards: true) {
            introSection
            messages
            if let status {
                if let invite = status.invite { addressSection(invite, status) }
                if let pending = status.pending, !anotherAddress {
                    codeSection(pending)
                } else if status.canChange {
                    emailSection(status)
                }
            } else if loading {
                SettingsGroup {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("Loading…")).foregroundStyle(.secondary)
                    }
                    .settingsCardRow()
                }
            } else {
                SettingsGroup {
                    SettingsActionRow(symbol: "arrow.clockwise", title: L10n.text("Try Again")) { Task { await load() } }
                        .settingsCardRow()
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            status = try await accounts.proTestFlight()
            error = nil
        } catch {
            show(error)
        }
    }

    private func show(_ failure: Error) {
        notice = nil
        error = failure.localizedDescription
    }

    private func day(_ seconds: Double) -> String {
        // Non-breaking spaces: a footer never splits "27 Feb 2027" over two lines.
        Date(timeIntervalSince1970: seconds).formatted(date: .abbreviated, time: .omitted).replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    // MARK: Sections

    private var introSection: some View {
        SettingsGroup {
            SettingsRow(symbol: "airplane", tint: MemberCard.goldGlow, title: L10n.text("Yingxia Pro"),
                        subtitle: L10n.text("Pro members get Yingxia Pro, the Pro edition on TestFlight. Apple emails the invitation; open it on your iPhone or iPad."))
                .settingsCardRow()
        }
    }

    private func addressSection(_ invite: ProTestFlight.Invite, _ status: ProTestFlight) -> some View {
        SettingsGroup(title: L10n.text("Your Address"),
                      footer: status.canChange
                        ? L10n.text("You can change it now. The old address then leaves Yingxia Pro.")
                        : L10n.text("You can change it every %lld days. Next change: %@.", status.changeDays, day(invite.changeFrom))) {
            SettingsRow(symbol: "envelope.fill", tint: systemAccent, title: invite.email,
                        subtitle: L10n.text("Invited on %@", day(invite.invited))) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
            }
                .settingsCardRow()
        }
    }

    private func emailSection(_ status: ProTestFlight) -> some View {
        SettingsGroup(title: status.invite == nil ? L10n.text("Get an Invitation") : L10n.text("Change Address"),
                      footer: L10n.text("We'll email a 6-digit code to check it's yours. One address per Pro account; it can be changed every %lld days. Addresses at: %@.",
                                        status.changeDays, status.domains.joined(separator: ", "))) {
            HStack(spacing: 12) {
                Image(systemName: "at").foregroundStyle(MemberCard.gold).font(.system(size: 17, weight: .semibold))
                TextField(L10n.text("Email"), text: $email, prompt: Text(verbatim: "name@icloud.com"))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit(sendCode)
                    // The line under this row starts at the field, not at the button's title.
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                Button(L10n.text("Send Code"), action: sendCode)
                    .buttonStyle(GoldButtonStyle())
                    .disabled(!email.contains("@") || accounts.busy)
            }
            .padding(.vertical, 2)
            .settingsCardRow()
            if anotherAddress {
                SettingsCardDivider()
                SettingsActionRow(symbol: "xmark.circle", tint: .gray, title: L10n.text("Cancel")) { anotherAddress = false }
                    .settingsCardRow()
            }
        }
    }

    private func codeSection(_ pending: ProTestFlight.Pending) -> some View {
        SettingsGroup(title: L10n.text("Enter the Code"),
                      footer: L10n.text("We emailed a 6-digit code to %@. It works until %@. Not there? Check the spam folder.",
                                        pending.email, Date(timeIntervalSince1970: pending.expires).formatted(date: .omitted, time: .shortened))) {
            HStack(spacing: 12) {
                Image(systemName: "number").foregroundStyle(MemberCard.gold).font(.system(size: 17, weight: .semibold))
                TextField(L10n.text("6-digit code"), text: $code, prompt: Text(verbatim: "123456"))
                    .font(.body.monospacedDigit())
                    .textContentType(.oneTimeCode)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .focused($codeFocused)
                    .onSubmit(confirm)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    .onChange(of: code) { _, typed in
                        let digits = String(typed.filter(\.isNumber).prefix(6))
                        if digits != typed { code = digits }
                    }
                Button(L10n.text("Join"), action: confirm)
                    .buttonStyle(GoldButtonStyle())
                    .disabled(code.count != 6 || accounts.busy)
            }
            .padding(.vertical, 2)
            .settingsCardRow()
            SettingsCardDivider()
            SettingsActionRow(symbol: "envelope.badge", title: L10n.text("Use Another Address")) {
                email = ""
                anotherAddress = true
            }
            .settingsCardRow()
        }
    }

    @ViewBuilder private var messages: some View {
        if error != nil || notice != nil {
            SettingsGroup {
                if let error {
                    SettingsRow(symbol: "exclamationmark.triangle.fill", tint: .orange, title: error)
                        .settingsCardRow()
                }
                if error != nil && notice != nil { SettingsCardDivider() }
                if let notice {
                    SettingsRow(symbol: "checkmark.circle.fill", tint: .green, title: notice)
                        .settingsCardRow()
                }
            }
        }
    }

    // MARK: Actions

    private func sendCode() {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.contains("@"), !accounts.busy else { return }
        error = nil
        notice = nil
        Task {
            do {
                status = try await accounts.sendTestFlightCode(address)
                anotherAddress = false
                code = ""
                codeFocused = true
            } catch {
                show(error)
            }
        }
    }

    private func confirm() {
        guard code.count == 6, !accounts.busy else { return }
        error = nil
        notice = nil
        Task {
            do {
                let done = try await accounts.confirmTestFlight(code)
                status = done.status
                code = ""
                email = ""
                notice = done.previous.map {
                    L10n.text("Done. Apple will email a TestFlight invitation to Yingxia Pro to %@, and %@ has left Yingxia Pro. Open the invitation on your iPhone or iPad.", done.invited, $0)
                } ?? L10n.text("Done. Apple will email a TestFlight invitation to Yingxia Pro to %@. Open it on your iPhone or iPad, and install TestFlight if asked.", done.invited)
            } catch {
                show(error)
                // A code that ran out, or a change that is no longer allowed: show what the server has now.
                if case AccountService.Failure.testFlight(let reason, _, _) = error, ["none", "current", "too_soon", "taken", "not_pro"].contains(reason) {
                    status = try? await accounts.proTestFlight()
                }
            }
        }
    }
}
#endif
