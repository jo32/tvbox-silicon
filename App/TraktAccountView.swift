import SwiftUI
import TVCore

/// Settings › Trakt (#2957): sign in with a code, see which account is signed in, sign out. While signed in, the movies
/// and episodes that matched TMDB are checked in on Trakt as they play (Sources/TVCore/TraktScrobble.swift).
/// Apple TV shows the code on the page (a sheet over a pushed tvOS page can loop forever); elsewhere it is a sheet.
struct TraktAccountView: View {
    @State private var tokens: TraktTokens?
    @State private var loaded = false
    #if !os(tvOS)
    @State private var signingIn = false
    #endif

    var body: some View {
        SettingsPage(title: L10n.text("Trakt"), symbol: "list.and.film", glassCards: true) {
            if let tokens {
                SettingsGroup(footer: TraktNote.signedIn) {
                    SettingsRow(symbol: "person.crop.circle.fill", tint: .red, title: tokens.username ?? L10n.text("Signed In"),
                                subtitle: L10n.text("Signed in to Trakt")) {
                        Button(L10n.text("Sign Out")) { signOut() }
                        .settingsButton()
                        .accessibilityIdentifier("trakt.signOut")
                    }
                    .settingsCardRow()
                }
            } else if loaded {
                #if os(tvOS)
                TraktCodeSignIn { tokens = $0 }
                #else
                SettingsGroup(footer: TraktNote.signedOut) {
                    SettingsRow(symbol: "person.crop.circle.badge.questionmark", tint: .gray, title: L10n.text("Not Signed In"),
                                subtitle: L10n.text("Sign in to keep what you watch on Trakt.")) {
                        Button(L10n.text("Sign In")) { signingIn = true }.settingsButton(prominent: true)
                            .accessibilityIdentifier("trakt.signIn")
                    }
                    .settingsCardRow()
                }
                #endif
            }
            #if os(iOS)
            SettingsGroup {
                Text(L10n.text("Yingxia uses Trakt but is not endorsed or certified by Trakt."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .settingsCardRow()
            }
            #else
            SettingsGroup(footer: L10n.text("Yingxia uses Trakt but is not endorsed or certified by Trakt.")) {
                EmptyView()
            }
            #endif
        }
        .task {
            tokens = await TraktAccount.shared.tokens
            loaded = true
            #if DEBUG
            #if !os(tvOS)
            // `-qaTraktSignIn 1` opens the sign-in sheet at once, for screenshots.
            if tokens == nil, UserDefaults.standard.bool(forKey: "qaTraktSignIn") { signingIn = true }
            #endif
            // `-qaTraktSignOut <seconds>` presses Sign Out that long after the page opens.
            let delay = UserDefaults.standard.double(forKey: "qaTraktSignOut")
            if tokens != nil, delay > 0, (try? await Task.sleep(for: .seconds(delay))) != nil { signOut() }
            #endif
        }
        #if !os(tvOS)
        .sheet(isPresented: $signingIn) {
            TraktSignInSheet { tokens = $0; signingIn = false }
        }
        #endif
    }

    /// Signed out here at once; Trakt is asked to revoke the tokens in the background.
    private func signOut() {
        tokens = nil
        Task { await TraktAccount.shared.signOut() }
    }
}

enum TraktNote {
    static var signedIn: String {
        L10n.text("Movies and episodes that matched TMDB are checked in on Trakt as they play, and marked watched once you've seen most of one. Nothing is sent while Incognito is on.")
    }
    static var signedOut: String {
        L10n.text("Trakt keeps a list of what you've watched across your apps and devices. Sign-in details stay on this device.")
    }
}

#if !os(tvOS)
/// The code in a sheet, with Cancel.
private struct TraktSignInSheet: View {
    let signedIn: (TraktTokens) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { TraktCodeSignIn(signedIn: signedIn).padding(24) }
                .screenBackdrop()
                .navigationTitle(L10n.text("Sign In to Trakt"))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 420)
        #endif
    }
}
#endif

/// Trakt's device sign-in: a code to enter on Trakt on any phone or computer, and a QR code of that page to
/// get there by scanning. Polls Trakt at the interval it asks for, only while this view is on screen.
struct TraktCodeSignIn: View {
    let signedIn: (TraktTokens) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var flow: TraktDeviceFlow?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: spacing) { qr; details }
            VStack(alignment: .leading, spacing: spacing) { qr; details }
        }
        #if os(tvOS)
        .frame(maxWidth: .infinity)
        #else
        .padding(.vertical, 10)
        #endif
        .task(id: attempt) { await run() }
    }

    private var ended: Bool { flow.map { $0.state != .waiting && $0.state != .approved } ?? false }

    private var details: some View {
        VStack(alignment: .leading, spacing: 20) {
            #if os(tvOS)
            Text(L10n.text("Sign In to Trakt")).font(.title2.weight(.bold))
            #endif
            // A word joiner after each slash, so the address never breaks across lines.
            Text(L10n.text("On your phone or computer, go to %@ and enter this code. Or scan the QR code with your phone's camera.",
                           page.replacingOccurrences(of: "/", with: "/\u{2060}")))
                .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let flow, !ended {
                Text(flow.code.userCode)
                    .font(.system(size: codeFont, weight: .bold, design: .monospaced)).tracking(codeFont / 6)
                    .accessibilityIdentifier("trakt.userCode")
                    #if !os(tvOS)
                    .textSelection(.enabled)
                    #endif
                #if !os(tvOS)
                Link(destination: flow.code.verificationURL) {
                    Label(L10n.text("Open %@", page), systemImage: "safari")
                }
                .settingsButton()
                #endif
            }
            status
            if ended || error != nil {
                Button(L10n.text("Get New Code")) { attempt += 1 }.settingsButton(prominent: true)
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
    }

    /// The page to enter the code on, as Trakt names it, without the scheme.
    private var page: String {
        let url = flow?.code.verificationURL.absoluteString ?? "https://auth.trakt.tv/activate"
        return url.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }

    @ViewBuilder private var qr: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.white)
            if let flow, let image = QRCode.image(flow.code.verificationURL.absoluteString) {
                Image(image, scale: 1, label: Text(L10n.text("QR code of %@", page))).interpolation(.none).resizable().scaledToFit()
                    .padding(qrSize / 12).opacity(ended ? 0.15 : 1)
            } else if error == nil {
                ProgressView().tint(.black)
            }
            if ended {
                Image(systemName: "arrow.clockwise").font(.system(size: qrSize / 6, weight: .semibold)).foregroundStyle(.black.opacity(0.6))
            }
        }
        .frame(width: qrSize, height: qrSize)
        // While waiting there is no button, and Back with nothing focused would leave the app.
        .loadingFocus(takeFocus: true) { dismiss() }
    }

    @ViewBuilder private var status: some View {
        if let error {
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Brand.amber)
        } else if let flow {
            switch flow.state {
            case .waiting, .approved:
                HStack(spacing: 12) {
                    ProgressView()
                    Text(L10n.text("Waiting for you to approve on Trakt…")).foregroundStyle(.secondary)
                }
            case .expired:
                Label(L10n.text("This code has expired."), systemImage: "clock.badge.exclamationmark").foregroundStyle(.secondary)
            case .denied:
                Label(L10n.text("The sign-in was declined on Trakt."), systemImage: "hand.raised.fill").foregroundStyle(.secondary)
            case .invalid:
                Label(L10n.text("This code can't be used any more."), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary)
            }
        }
    }

    private func run() async {
        flow = nil; error = nil
        do {
            var flow = try await TraktAccount.shared.startSignIn()
            self.flow = flow
            // The only polling: at Trakt's interval, until approved or ended, and never once this view is gone.
            while flow.state == .waiting {
                try await Task.sleep(for: .seconds(flow.interval))
                flow = await TraktAccount.shared.poll(flow)
                self.flow = flow
            }
            if flow.state == .approved, let tokens = await TraktAccount.shared.tokens { signedIn(tokens) }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private var qrSize: CGFloat {
        #if os(tvOS)
        320
        #else
        200
        #endif
    }
    private var codeFont: CGFloat {
        #if os(tvOS)
        56
        #else
        34
        #endif
    }
    private var spacing: CGFloat {
        #if os(tvOS)
        72
        #else
        28
        #endif
    }
}
