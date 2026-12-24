import SwiftUI
import TVCore

/// Sign in to a cloud drive by scanning a code with the drive's phone app; there is no browser
/// on Apple TV. (The Mac uses it for Baidu and Aliyun; iPhone and iPad, to sign in with another
/// phone.) The saved sign-in reaches the plugins on their next request.
struct CloudQRLoginView: View {
    let drive: CloudDriveQRLogin.Drive
    let signedIn: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var login: CloudDriveQRLogin?
    @State private var expired = false
    @State private var error: String?
    @State private var attempt = 0

    private var name: String {
        switch drive {
        case .quark, .quarkTV: L10n.text("Quark")
        case .uc, .ucTV: "UC"
        case .baidu: L10n.text("Baidu Netdisk")
        case .aliyun: L10n.text("Aliyun Drive")
        case .pan115: L10n.text("115 Cloud")
        case .tianyi: L10n.text("Tianyi Cloud")
        case .pan123: L10n.text("123pan")
        case .guangya: L10n.text("Guangya Cloud")
        }
    }
    private var title: String {
        switch drive {
        case .quark: L10n.text("Sign In to Quark")
        case .uc: L10n.text("Sign In to UC")
        case .baidu, .aliyun, .pan115, .tianyi, .pan123, .guangya: L10n.text("Sign In to %@", name)
        case .quarkTV, .ucTV: DriveTVSignIn.title(drive)
        }
    }
    private var scanPrompt: String {
        #if os(iOS)
        "Open the %@ app on another phone, scan this code, and confirm the sign-in."
        #else
        "Open the %@ app on your phone, scan this code, and confirm the sign-in."
        #endif
    }
    var body: some View {
        // Side by side on a TV, iPad or Mac; stacked on a phone.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: codeSpacing) { code; details }
            ScrollView { VStack(alignment: .leading, spacing: codeSpacing) { code; details } }
        }
        .padding(codeSpacing)
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 360)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenBackdrop()
        #endif
        .task(id: attempt) { await run() }
    }
    private var details: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 10) {
                #if !os(iOS)
                // iPhone and iPad show this in the sign-in sheet, under its title.
                Text(title).font(.title2.weight(.bold))
                #endif
                Text(L10n.text(scanPrompt, name))
                    .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if drive.tv != nil {
                    Text(L10n.text(DriveTVSignIn.explanation))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            status
            #if os(iOS)
            // Inside the web sign-in sheet, which has its own Cancel.
            VStack(alignment: .leading, spacing: 14) {
                // A TV code opens in the drive's app on this phone, where the sign-in is approved.
                if let login, !expired, let service = drive.tv, let app = OpenDriveAppButton.target(drive: service.rawValue, page: login.code) {
                    OpenDriveAppButton(target: app)
                }
                if let login, !expired { SaveCodeButton(text: login.code.isEmpty ? nil : login.code, image: login.image, app: name).id(login.code + (login.image?.absoluteString ?? "")) }
                if expired || error != nil {
                    Button(L10n.text("Get New Code")) { attempt += 1 }.settingsButton(prominent: true)
                }
            }
            #else
            HStack(spacing: 16) {
                if expired || error != nil {
                    Button(L10n.text("Get New Code")) { attempt += 1 }.settingsButton(prominent: true)
                }
                Button(L10n.text("Cancel")) { dismiss() }.settingsButton()
            }
            #endif
        }
        .frame(maxWidth: 620, alignment: .leading)
    }
    @ViewBuilder private var code: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.white)
            if let login, let address = login.image {
                // Baidu serves its code as an image.
                AsyncImage(url: address) { phase in
                    if let image = phase.image { image.interpolation(.none).resizable().scaledToFit() }
                    else if phase.error != nil { Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.black.opacity(0.5)) }
                    else { ProgressView().tint(.black) }
                }
                .accessibilityLabel(L10n.text("Sign-in code"))
                .padding(28).opacity(expired ? 0.15 : 1)
            } else if let login, let image = QRCode.image(login.code) {
                Image(image, scale: 1, label: Text(L10n.text("Sign-in code"))).interpolation(.none).resizable().scaledToFit()
                    .padding(28).opacity(expired ? 0.15 : 1)
            } else if error == nil {
                ProgressView().tint(.black)
            }
            if expired {
                Image(systemName: "arrow.clockwise").font(.system(size: 64, weight: .semibold)).foregroundStyle(.black.opacity(0.6))
            }
        }
        .frame(width: codeSize, height: codeSize)
    }
    @ViewBuilder private var status: some View {
        if let error {
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Brand.amber)
        } else if expired {
            Label(L10n.text("This code has expired."), systemImage: "clock.badge.exclamationmark").foregroundStyle(.secondary)
        } else if login != nil {
            HStack(spacing: 12) {
                ProgressView()
                Text(L10n.text("Waiting for you to scan…")).foregroundStyle(.secondary)
            }
        }
    }
    private func run() async {
        login = nil; expired = false; error = nil
        do {
            let login = try await CloudDriveQRLogin.start(drive)
            self.login = login
            var dropped = 0
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(2))
                let status: CloudDriveQRLogin.Status
                do { status = try await login.poll(); dropped = 0 }
                catch let failure as URLError where failure.code != .cancelled && dropped < Self.droppedPolls {
                    // Scanning on this iPhone means leaving for the drive's app (115 has no sign-in page), and
                    // iOS drops the held-open status request while Yingxia is suspended. The code is still good,
                    // and may be approved by now: ask again rather than throw it away (#531).
                    dropped += 1
                    Diagnostics.shared.record(.warning, "cloud.signin", "\(drive.rawValue) code status failed (\(failure.code.rawValue)), asking again")
                    continue
                }
                switch status {
                case .waiting: continue
                case .expired: expired = true; return
                case .signedIn where drive.tv != nil:
                    // `QuarkTV` saved the TV sign-in itself, apart from Cloud Drive Accounts.
                    dismiss()
                    signedIn()
                    return
                case .signedIn(let credentials):
                    var accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
                    switch drive {
                    case .quark:
                        accounts.quarkCookie = credentials.cookie
                        accounts.quarkServiceTicket = credentials.serviceTicket
                    case .uc: accounts.ucCookie = credentials.cookie
                    case .baidu: accounts.baiduCookie = credentials.cookie
                    case .aliyun: accounts.token = credentials.refreshToken ?? ""
                    case .pan115: accounts.pan115Cookie = credentials.cookie
                    case .tianyi: accounts.tianyiToken = credentials.accessToken
                    case .pan123: accounts.pan123Token = credentials.accessToken
                    case .guangya:
                        accounts.guangya = GuangyaAccount(accessToken: credentials.accessToken ?? "", refreshToken: credentials.refreshToken ?? "")
                    case .quarkTV, .ucTV: break
                    }
                    try accounts.save()
                    if drive == .quark { await CloudDriveAccounts.completeQuarkSignIn() }
                    dismiss()
                    signedIn()
                    return
                }
            }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { Diagnostics.shared.failure("cloud.signin", "\(drive.rawValue) code sign-in", error) }
            self.error = error.localizedDescription
        }
    }
    /// Status requests in a row that may fail on the network before the code is given up.
    private static let droppedPolls = 5
    private var codeSize: CGFloat {
        #if os(tvOS)
        440
        #else
        240
        #endif
    }
    private var codeSpacing: CGFloat {
        #if os(tvOS)
        80
        #else
        32
        #endif
    }
}
