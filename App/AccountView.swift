import AuthenticationServices
import SwiftUI
import TVCore
#if os(iOS)
import PhotosUI
#endif

/// Settings › Account: sign in with Apple or Telegram. Signed in, a member card leads (black and gold for Pro), then the
/// redeem code field in supported builds, how points are earned as tiles, the person's feedback and merged pull
/// requests, their account ID for pull requests, the ways they sign in, Sign Out and Delete Account. On Apple TV the
/// card takes the left column.
struct AccountView: View {
    @State private var accounts = AccountStore.shared
    @State private var error: String?
    @State private var notice: String?
    @State private var code = ""
    @State private var confirmsDeletion = false
    #if os(tvOS)
    /// Moving off Delete Account takes the second press's question back, as Offline Cache's Delete All does.
    @FocusState private var deletionFocused: Bool
    #endif
    @State private var showsAllPullRequests = false
    /// The name being typed; nil shows the account's.
    @State private var newName: String?
    /// Why the name wasn't kept, under the field: the page's own messages are above it, out of sight while typing.
    @State private var nameFailure: String?
    @FocusState private var namesFocused: Bool
    @State private var appleRequest = AppleSignInRequest()
    #if DEBUG
    @MainActor private static var qaAppleWebStarted = false
    #endif
    #if !os(tvOS)
    @State private var appleWebSheet = AppleWebSignInSheet()
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @StoredSetting(AudienceFaces.key) private var showFaces = true
    @StoredSetting(AudienceFaces.titlePageKey) private var showOnTitlePages = true
    @StoredSetting(MusicHotShelvesSetting.key) private var showPopularShelves = true
    #if !os(tvOS)
    /// The viewer's own picture (#4038): asked for as the reader asks for its background.
    @State private var choosingPhoto = false
    @State private var avatar: CGImage?
    #if os(iOS)
    @State private var pickedPhoto: PhotosPickerItem?
    #endif
    #endif

    var body: some View {
        page {
            if let account = accounts.account {
                cardSection(account)
                messages
                if account.renames == true { nameSection(account) }
                if accounts.proAvailable, !accounts.isLifetime { redeemSection(account) }
                #if !os(tvOS)
                // Not on Apple TV: TestFlight invitations are opened on iPhone, iPad or Mac.
                if accounts.proAvailable, accounts.isPro { testFlightSection }
                #endif
                earnSection(account)
                // Without the tiles (a server from before points; Apple TV lists rules as rows), a row of its own.
                #if os(tvOS)
                guideSection
                #else
                if account.points == nil { guideSection }
                #endif
                feedbackSection(account)
                contributeSection(account)
                if accounts.proAvailable, account.supporter?.paid == true { supporterSection(account) }
                if accounts.proAvailable, let leaderboard = account.leaderboard { leaderboardSection(leaderboard) }
                if let social = account.social { sharingSection(social) }
                #if !os(tvOS)
                // On the profile while there is one.
                if account.social?.sharing != true {
                    Section { RecapCards(name: Audience.Person.me?.shownName ?? account.name).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                }
                #endif
                if accounts.telegramLogin != nil { telegramSection } else if accounts.appleWebLogin != nil { appleWebSection } else { methodsSection(account) }
                endSection
            } else {
                if accounts.telegramLogin != nil { telegramSection } else if accounts.appleWebLogin != nil { appleWebSection } else { signedOutSection }
                SettingsGroup(title: L10n.text("Audience"), footer: L10n.text("Shows the faces of people who watched a title on Discover covers. Turn off to hide them there; a title's own page still lists who watched.") + " " + L10n.text("Turn off Show Who Watched on Title Pages to hide them on a title's own page too.")) {
                    showFacesRow
                    titlePageFacesRow
                    popularShelvesRow
                }
                guideSection
                messages
            }
        }
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            await accounts.refresh(force: true)
            await accounts.markActiveDay()
        }
        .task { await accounts.checkAppTransaction() }
        .task {
            await accounts.checkAppleWeb()
            #if DEBUG
            // `-qaAccountTelegram 1`: starts a Telegram sign-in without a tap (and without leaving for Telegram).
            if UserDefaults.standard.bool(forKey: "qaAccountTelegram"), !accounts.signedIn, accounts.telegramLogin == nil {
                do { try await accounts.startTelegram() } catch { show(error) }
            }
            // `-qaAccountAppleWeb 1` (with `-qaAppleWeb 1` where the system's sheet works): taps Sign in with Apple, which
            // here opens Apple's web page (QR code on Apple TV).
            if UserDefaults.standard.bool(forKey: "qaAccountAppleWeb"), !Self.qaAppleWebStarted, !accounts.signedIn, accounts.appleSignIn == .web {
                Self.qaAppleWebStarted = true // once per launch: the page's task can run twice as it opens
                #if os(macOS)
                // The web sheet only opens in the active app; an isolated QA launch may start in the background.
                for _ in 0..<60 where !NSApplication.shared.isActive { try? await Task.sleep(for: .milliseconds(500)) }
                #endif
                signInWithApple()
            }
            #endif
        }
        // Sign in with Apple on the web: wait for the person to finish on Apple's page, then close the web sheet.
        .task(id: accounts.appleWebLogin?.code) {
            guard accounts.appleWebLogin != nil else { return }
            do { try await accounts.waitForAppleWeb() } catch is CancellationError {} catch { show(error) }
            #if !os(tvOS)
            if accounts.appleWebLogin == nil { appleWebSheet.close() }
            #endif
        }
        // Again when the app comes back (from Telegram, after tapping Start): check at once.
        .task(id: "\(accounts.telegramLogin?.code ?? "")|\(scenePhase == .active)") {
            guard accounts.telegramLogin != nil else { return }
            do { try await accounts.waitForTelegram() } catch is CancellationError {} catch { show(error) }
        }
        #if !os(tvOS)
        .confirmationDialog(L10n.text("Delete your Yingxia account?"), isPresented: $confirmsDeletion, titleVisibility: .visible) {
            Button(L10n.text("Delete Account"), role: .destructive) { deleteAccount() }
        } message: {
            Text(L10n.text("Your feedback points and Pro time are deleted with it, and can't be brought back."))
        }
        .task {
            let id = Profiles.shared.current.id
            avatar = await Task.detached(priority: .userInitiated) { ProfileAvatar.load(profileID: id) }.value
        }
        #if os(iOS)
        .photosPicker(isPresented: $choosingPhoto, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            Task {
                setAvatar(try? await item.loadTransferable(type: Data.self))
                pickedPhoto = nil
            }
        }
        #elseif os(macOS)
        .fileImporter(isPresented: $choosingPhoto, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            let data = try? Data(contentsOf: url)
            if scoped { url.stopAccessingSecurityScopedResource() }
            setAvatar(data)
        }
        #endif
        #endif
    }

    /// Settings' page; on Apple TV, once signed in, with the member card on the left.
    @ViewBuilder private func page<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        #if os(tvOS)
        if let account = accounts.account {
            TVSettingsSubpage(title: L10n.text("Account"), hero: { memberCard(account) }, content: content)
        } else {
            SettingsPage(title: L10n.text("Account"), symbol: "person.crop.circle", subtitle: L10n.text("Sign in to count your feedback"), content: content)
        }
        #else
        SettingsPage(title: L10n.text("Account"), symbol: "person.crop.circle",
                     subtitle: accounts.account?.displayName ?? L10n.text("Sign in to count your feedback"),
                     glassCards: true, content: content)
        #endif
    }

    private func show(_ failure: Error) {
        notice = nil
        error = failure.localizedDescription
    }

    #if !os(tvOS)
    private func setAvatar(_ data: Data?) {
        guard let data, let jpeg = ProfileAvatar.prepare(data) else { return }
        let id = Profiles.shared.current.id
        guard (try? ProfileAvatar.save(jpeg, profileID: id)) != nil else { return }
        Task { avatar = await Task.detached(priority: .userInitiated) { ProfileAvatar.load(profileID: id) }.value }
        // Saved for others too: their audiences show it (yingxia-accounts src/social.ts). The main profile's only,
        // as the account is the main profile's.
        guard Profiles.shared.current.isMain else { return }
        Task {
            do { try await accounts.uploadAvatar(jpeg) } catch { show(error) }
        }
    }
    #endif

    // MARK: Signed out

    @ViewBuilder private var signedOutSection: some View {
        SettingsGroup(footer: accounts.proAvailable
                      ? L10n.text("Feedback you send counts toward points, more for each message the developer adopts, and you can redeem Pro codes. Feedback this device sent in the last 30 days counts too.")
                      : L10n.text("Feedback you send counts toward points, more for each message the developer adopts. Feedback this device sent in the last 30 days counts too.")) {
            #if os(tvOS)
            if accounts.offersApple {
                TVSettingsAction(title: L10n.text("Sign in with Apple"), busy: accounts.busy) { signInWithApple() }
            }
            TVSettingsAction(title: L10n.text("Sign in with Telegram"), busy: accounts.busy) { startTelegram() }
            #else
            signInButtons(apple: accounts.offersApple, telegram: true)
            #endif
        }
    }

    #if !os(tvOS)
    /// Apple and Telegram in one look, in one row (no line between them).
    private func signInButtons(apple: Bool, telegram: Bool) -> some View {
        VStack(spacing: 12) {
            if apple { SignInButton(kind: .apple, title: L10n.text("Sign in with Apple")) { signInWithApple() } }
            if telegram { SignInButton(kind: .telegram, title: L10n.text("Sign in with Telegram")) { startTelegram() } }
        }
        .padding(.vertical, 4)
        .disabled(accounts.busy)
    }
    #endif

    /// The system's sheet where the build has the entitlement; else Apple's web page: in a web sheet on iPhone, iPad and
    /// Mac, as a QR code on Apple TV (and on the others too, for signing in on another device).
    private func signInWithApple() {
        guard accounts.appleSignIn == .web else {
            Task {
                do { await signIn(try await appleRequest.run()) } catch { if !AppleCredential.cancelled(error) { show(error) } }
            }
            return
        }
        error = nil
        Task {
            do {
                try await accounts.startAppleWeb()
                #if !os(tvOS)
                if let url = accounts.appleWebLogin?.url { appleWebSheet.open(url) }
                #endif
            } catch {
                show(error)
            }
        }
    }

    private func signIn(_ credential: AppleCredential) async {
        error = nil
        do {
            try await accounts.signInWithApple(credential)
        } catch {
            show(error)
        }
    }

    private func startTelegram() {
        error = nil
        Task {
            do {
                try await accounts.startTelegram()
                #if !os(tvOS)
                if let url = accounts.telegramLogin?.url { openURL(url) }
                #endif
            } catch {
                show(error)
            }
        }
    }

    #if !os(tvOS)
    @Environment(\.openURL) private var openURL
    #endif

    // MARK: Telegram, waiting

    @ViewBuilder private var telegramSection: some View {
        if let login = accounts.telegramLogin {
            #if os(tvOS)
            let hint = L10n.text("Scan with your iPhone, then tap Start in Telegram.")
            #else
            let hint = L10n.text("Tap Start in Telegram to finish. On another device, scan the code instead.")
            #endif
            waitingSection(login, title: L10n.text("Sign in with Telegram"), hint: hint, waiting: L10n.text("Waiting for Telegram…"),
                           open: (symbol: "paperplane.fill", title: L10n.text("Open Telegram"))) { accounts.cancelTelegram() }
        }
    }

    // MARK: Sign in with Apple on the web, waiting

    @ViewBuilder private var appleWebSection: some View {
        if let login = accounts.appleWebLogin {
            #if os(tvOS)
            let hint = L10n.text("Scan with your iPhone, then sign in with Apple on the page that opens.")
            #else
            let hint = L10n.text("Sign in on Apple's page to finish. On another device, scan the code instead.")
            #endif
            waitingSection(login, title: L10n.text("Sign in with Apple"), hint: hint, waiting: L10n.text("Waiting for Apple…"),
                           open: (symbol: "apple.logo", title: L10n.text("Open Sign-In Page"))) { accounts.cancelAppleWeb() }
        }
    }

    /// A sign-in finished elsewhere: its QR code, what to do, and (not on Apple TV) a button that opens it here.
    private func waitingSection(_ login: AccountService.PendingLogin, title: String, hint: String, waiting: String,
                                open: (symbol: String, title: String), cancel: @escaping () -> Void) -> some View {
        SettingsGroup(title: title) {
            HStack(alignment: .center, spacing: 24) {
                if let image = QRCode.image(login.url.absoluteString) {
                    Image(image, scale: 1, label: Text(L10n.text("Sign-in code"))).interpolation(.none).resizable().scaledToFit()
                        .padding(codeSize / 12)
                        .frame(width: codeSize, height: codeSize)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 12) {
                    #if os(tvOS)
                    Text(hint).font(.system(size: 26))
                    #else
                    Text(hint).font(.callout)
                    #endif
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(waiting).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            #if os(tvOS)
            .padding(.horizontal, 28).padding(.vertical, 12)
            #else
            .padding(.vertical, 8)
            #endif
            #if !os(tvOS)
            Button { openWaiting(login) } label: { FormActionLabel(symbol: open.symbol, title: open.title) }.formRowButton()
            #endif
            SettingsActionRow(symbol: "xmark.circle", tint: .gray, title: L10n.text("Cancel")) { cancel() }
        }
    }

    #if !os(tvOS)
    /// Telegram's link opens Telegram; Apple's web page opens in the web sign-in sheet again.
    private func openWaiting(_ login: AccountService.PendingLogin) {
        if login == accounts.appleWebLogin { appleWebSheet.open(login.url) } else { openURL(login.url) }
    }
    #endif

    private var codeSize: CGFloat {
        #if os(tvOS)
        260
        #else
        132
        #endif
    }

    // MARK: Signed in

    private func memberCard(_ account: Account) -> MemberCard {
        let tier: MemberCard.Tier = accounts.isPro ? .pro(until: accounts.isLifetime ? nil : accounts.proUntil)
            : accounts.isCore ? .core(until: accounts.isCoreLifetime ? nil : accounts.coreUntil) : .member
        return MemberCard(name: account.displayName, providers: account.identities.map(\.provider),
                          points: account.points?.total ?? account.feedback.points, tier: tier,
                          memberSince: account.identities.map(\.created).min().map { Date(timeIntervalSince1970: $0) },
                          avatarURL: account.social?.avatar ?? account.telegramAvatar, customAvatar: customAvatar, avatarActions: avatarActions)
    }

    /// Long-pressing the card's picture sets the viewer's own (#4038); not on Apple TV, which has no photos to pick.
    private var avatarActions: MemberCard.AvatarActions? {
        #if os(tvOS)
        nil
        #else
        MemberCard.AvatarActions(choose: { choosingPhoto = true },
                                 remove: avatar == nil ? nil : {
                                     ProfileAvatar.remove(profileID: Profiles.shared.current.id)
                                     avatar = nil
                                     if Profiles.shared.current.isMain {
                                         Task { do { try await accounts.removeAvatar() } catch { show(error) } }
                                     }
                                 })
        #endif
    }

    private var customAvatar: CGImage? {
        #if os(tvOS)
        nil
        #else
        avatar
        #endif
    }

    @ViewBuilder private func cardSection(_ account: Account) -> some View {
        #if !os(tvOS)
        Section {
            memberCard(account)
                .frame(maxWidth: .infinity)
                #if os(macOS)
                // The Mac's grouped form draws its plate behind every row and takes neither `listRowBackground` nor
                // `listRowInsets`, so the card sat 10 pt inside a plate that showed all around it (#5512). It lies over
                // the plate instead, edge to edge with the rows below.
                .padding(-10)
                #else
                .padding(.vertical, 8)
                #endif
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
        }
        #endif
    }

    private func identityText(_ identity: Account.Identity) -> String {
        identity.provider == "apple" ? L10n.text("Apple") : L10n.text("Telegram")
    }

    private func identityDetail(_ identity: Account.Identity) -> String? {
        identity.label.isEmpty || identity.label == "Apple" ? nil : identity.label
    }

    /// The name others see (#6304, #4498): what Apple or Telegram gave until the person writes their own.
    @ViewBuilder private func nameSection(_ account: Account) -> some View {
        let text = Binding(get: { newName ?? account.name }, set: { newName = $0; nameFailure = nil })
        let changed = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) != account.name && !text.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty
        SettingsGroup(title: L10n.text("Your Name"),
                      footer: L10n.text("Other Yingxia viewers see this name on your profile, in audiences and in rankings. Signing in again doesn't change it.")) {
            #if os(tvOS)
            TVSettingsField(title: L10n.text("Your Name"), text: text, prose: true)
            if changed {
                TVSettingsAction(title: L10n.text("Save"), busy: accounts.busy) { rename(text.wrappedValue) }
            }
            #else
            HStack(spacing: 12) {
                SettingsIcon(symbol: "pencil", tint: .gray)
                TextField(L10n.text("Your Name"), text: text)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .focused($namesFocused)
                    .onSubmit { if changed { rename(text.wrappedValue) } }
                    .accessibilityIdentifier("account.name")
                if changed {
                    Button(L10n.text("Save")) { rename(text.wrappedValue) }
                        .buttonStyle(.borderless).fontWeight(.semibold)
                        .disabled(accounts.busy)
                        .transition(.opacity)
                        .accessibilityIdentifier("account.name.save")
                }
            }
            .animation(.smooth(duration: 0.2), value: changed)
            #endif
            if let nameFailure {
                Label { Text(nameFailure) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.amber) }
                    #if os(tvOS)
                    .font(.system(size: 26)).padding(.horizontal, 28).padding(.vertical, 12)
                    #else
                    .font(.callout)
                    #endif
                    .accessibilityIdentifier("account.name.failure")
            }
        }
    }

    private func rename(_ name: String) {
        nameFailure = nil
        Task {
            do {
                try await accounts.setName(name.trimmingCharacters(in: .whitespacesAndNewlines))
                // The card above shows it at once.
                newName = nil
                namesFocused = false
            } catch {
                nameFailure = error.localizedDescription
            }
        }
    }

    /// A code adds Pro time; in gold, the page's one way to Pro. The notes under it sell Pro to someone who
    /// hasn't got it (#6358): once Pro, they go, and the field alone stays so a code can still add time.
    @ViewBuilder private func redeemSection(_ account: Account) -> some View {
        SettingsGroup(title: L10n.text("Redeem Code"),
                      footer: accounts.isPro ? nil : [L10n.text("Bought Pro on ifdian? Enter the order number (订单号) here instead of a code."),
                               account.feedback.rewardDays > 0
                                ? L10n.text("Each message the developer adopts also gives %lld days of Pro.", account.feedback.rewardDays) : nil]
                        .compactMap { $0 }.joined(separator: " ")) {
            #if os(tvOS)
            TVSettingsField(title: L10n.text("Redeem Code"), text: $code, emptyValue: L10n.text("Enter a code"))
            if !code.isEmpty {
                TVSettingsAction(title: L10n.text("Redeem"), busy: accounts.busy) { redeem() }
            }
            #else
            HStack(spacing: 12) {
                Image(systemName: "ticket.fill").foregroundStyle(MemberCard.gold).font(.system(size: 17))
                TextField(L10n.text("Redeem Code"), text: $code, prompt: Text(verbatim: "XXXX-XXXX-XXXX-XXXX"))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.characters)
                    #endif
                    .font(.body.monospaced())
                    .onSubmit(redeem)
                Button(L10n.text("Redeem"), action: redeem)
                    .buttonStyle(GoldButtonStyle())
                    .disabled(code.trimmingCharacters(in: .whitespaces).count < 6 || accounts.busy)
            }
            .padding(.vertical, 2)
            #endif
        }
    }

    private func redeem() {
        let entered = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entered.isEmpty else { return }
        error = nil
        notice = nil
        // An ifdian order number is only digits, 10 or more; a redeem code has letters and dashes.
        let order = entered.filter { !$0.isWhitespace }
        if order.count >= 10, order.allSatisfy({ $0.isASCII && $0.isNumber }) {
            Task {
                do {
                    let gifts = try await accounts.attachOrder(order)
                    code = ""
                    let added = L10n.text("Order added: Pro for life.")
                    notice = gifts.isEmpty ? added : added + " " + L10n.text("The order also has codes to give away: %@", gifts.joined(separator: ", "))
                } catch {
                    show(error)
                }
            }
            return
        }
        Task {
            do {
                let days = try await accounts.redeem(entered)
                code = ""
                notice = days.map { L10n.text("Code redeemed: %lld days of Pro added.", $0) } ?? L10n.text("Code redeemed: Pro for life.")
            } catch {
                show(error)
            }
        }
    }

    #if !os(tvOS)
    /// Pro members: Yingxia Pro on TestFlight by email invitation, as the Telegram bot's /pro gives it.
    private var testFlightSection: some View {
        SettingsGroup {
            SettingsLinkRow(symbol: "airplane", tint: MemberCard.goldGlow, title: L10n.text("Join Yingxia Pro on TestFlight"),
                            subtitle: L10n.text("The Pro edition, invited by email")) { ProTestFlightView() }
        }
    }
    #endif

    /// Paid for Pro: listed under Settings › Supporters unless they turn it off.
    @ViewBuilder private func supporterSection(_ account: Account) -> some View {
        let shown = Binding(get: { account.supporter?.shown ?? true }, set: { on in setSupporterShown(on) })
        SettingsGroup(title: L10n.text("Supporters"),
                      footer: L10n.text("Your name and Telegram picture appear in Settings › Supporters, for everyone who uses Yingxia.")) {
            #if os(tvOS)
            TVSettingsToggle(title: L10n.text("Show Me in Supporters"), isOn: shown)
            #else
            Toggle(isOn: shown) {
                Label { Text(L10n.text("Show Me in Supporters")) } icon: { SettingsIcon(symbol: "heart.fill", tint: MemberCard.goldGlow) }
            }
            .settingsSwitch()
            .disabled(accounts.busy)
            #endif
        }
    }

    /// Ranked on Settings › Points Leaderboard (#6855) unless they turn it off; on by default, as Supporters is.
    @ViewBuilder private func leaderboardSection(_ status: Account.LeaderboardStatus) -> some View {
        let shown = Binding(get: { status.shown }, set: { on in setLeaderboardShown(on) })
        SettingsGroup(title: L10n.text("Points Leaderboard"),
                      footer: L10n.text("Your name, picture and points appear on Settings › Points Leaderboard, for everyone who uses Yingxia.")) {
            #if os(tvOS)
            TVSettingsToggle(title: L10n.text("Show Me on Leaderboards"), isOn: shown)
            #else
            Toggle(isOn: shown) {
                Label { Text(L10n.text("Show Me on Leaderboards")) } icon: { SettingsIcon(symbol: "trophy.fill", tint: Brand.amber) }
            }
            .settingsSwitch()
            .disabled(accounts.busy)
            .accessibilityIdentifier("account.leaderboard.shown")
            .id("account.leaderboard") // `-qaScrollTo account.leaderboard`
            #endif
        }
    }

    /// Whether the titles they watch show them in those titles' audiences (Discover's covers, the Audience page), and
    /// whether their profile lists them (only while sharing: off already hides everything).
    @ViewBuilder private func sharingSection(_ social: Account.Social) -> some View {
        let sharing = Binding(get: { social.sharing }, set: { on in setSharing(on) })
        let history = Binding(get: { social.showsHistory }, set: { on in setHistoryShown(on) })
        let shelf = Binding(get: { social.shelf == true }, set: { on in setShelfShown(on) })
        let footer = L10n.text("Titles you play that match TMDB show your name and picture in their audience on Discover. Turning this off also removes what you shared.")
            + " " + L10n.text("Songs you play from music catalogs count toward Popular Songs on Yingxia on the Music page, with your name and picture on their covers.")
            + " " + L10n.text("Songs, novels and comics are listed on your profile only after you turn that on. Imported files and your own servers are never shared.")
            + (social.sharing ? "\n\n" + L10n.text("People who open your profile see the titles you watched. With this off they don't, though you still show in each title's audience.") : "")
        SettingsGroup(title: L10n.text("Audience"), footer: footer + "\n\n" + L10n.text("Shows the faces of people who watched a title on Discover covers. Turn off to hide them there; a title's own page still lists who watched.") + " " + L10n.text("Turn off Show Who Watched on Title Pages to hide them on a title's own page too.")) {
            showFacesRow
            titlePageFacesRow
            popularShelvesRow
            #if os(tvOS)
            TVSettingsToggle(title: L10n.text("Share What I Watch"), isOn: sharing)
            if social.sharing { TVSettingsToggle(title: L10n.text("Show History on My Profile"), isOn: history) }
            if social.sharing, social.showsHistory, social.shelf != nil { TVSettingsToggle(title: L10n.text("Show Songs and Books on My Profile"), isOn: shelf) }
            if social.sharing, let id = social.id { myProfileRow(id) }
            #else
            Toggle(isOn: sharing) {
                Label { Text(L10n.text("Share What I Watch")) } icon: { SettingsIcon(symbol: "person.2.fill", tint: .teal) }
            }
            .settingsSwitch()
            .disabled(accounts.busy)
            if social.sharing {
                Toggle(isOn: history) {
                    Label { Text(L10n.text("Show History on My Profile")) } icon: { SettingsIcon(symbol: "clock.arrow.circlepath", tint: .indigo) }
                }
                .settingsSwitch()
                .disabled(accounts.busy)
                .accessibilityIdentifier("account.audience.history")
                if social.showsHistory, social.shelf != nil {
                    Toggle(isOn: shelf) {
                        Label { Text(L10n.text("Show Songs and Books on My Profile")) } icon: { SettingsIcon(symbol: "music.note", tint: .pink) }
                    }
                    .settingsSwitch()
                    .disabled(accounts.busy)
                    .accessibilityIdentifier("account.audience.shelf")
                }
            }
            if social.sharing, let id = social.id { myProfileRow(id) }
            #endif
        }
    }

    /// Show Who Watched: the faces on Discover's covers, on this device only (#5976).
    @ViewBuilder private var showFacesRow: some View {
        #if os(tvOS)
        TVSettingsToggle(title: L10n.text("Show Who Watched"), isOn: $showFaces)
        #else
        Toggle(isOn: $showFaces) {
            Label { Text(L10n.text("Show Who Watched")) } icon: { SettingsIcon(symbol: "person.crop.circle.badge.checkmark", tint: .orange) }
        }
        .settingsSwitch()
        .accessibilityIdentifier("account.audience.showFaces")
        #endif
    }

    /// Show Who Watched on Title Pages: a title's own Audience row, on this device only (#6311, #6312). On by default.
    @ViewBuilder private var titlePageFacesRow: some View {
        #if os(tvOS)
        TVSettingsToggle(title: L10n.text("Show Who Watched on Title Pages"), isOn: $showOnTitlePages)
        #else
        Toggle(isOn: $showOnTitlePages) {
            Label { Text(L10n.text("Show Who Watched on Title Pages")) } icon: { SettingsIcon(symbol: "person.2.fill", tint: .orange) }
        }
        .settingsSwitch()
        .accessibilityIdentifier("account.audience.showOnTitlePages")
        #endif
    }

    /// Show Popular Songs and Albums: the Music page's two Popular on Yingxia shelves, on this device only (#8357).
    @ViewBuilder private var popularShelvesRow: some View {
        #if os(tvOS)
        TVSettingsToggle(title: L10n.text("Show Popular Songs and Albums"), isOn: $showPopularShelves)
            .accessibilityIdentifier("account.audience.showPopularShelves")
        #else
        Toggle(isOn: $showPopularShelves) {
            Label { Text(L10n.text("Show Popular Songs and Albums")) } icon: { SettingsIcon(symbol: "music.note.list", tint: .pink) }
        }
        .settingsSwitch()
        .accessibilityIdentifier("account.audience.showPopularShelves")
        #endif
    }

    /// The profile others open, as they see it, with its Share button (the link to its web page, or a picture).
    private func myProfileRow(_ id: String) -> some View {
        SettingsLinkRow(symbol: "person.crop.circle.fill", tint: .blue, title: L10n.text("View My Profile")) {
            AudienceProfileView(id: id, person: .me ?? Audience.Person(id: id, name: "", avatar: nil))
        }
        .accessibilityIdentifier("account.audience.profile")
    }

    private func setHistoryShown(_ shown: Bool) {
        error = nil
        notice = nil
        Task {
            do { try await accounts.setHistoryShown(shown) } catch { show(error) }
        }
    }

    private func setShelfShown(_ shown: Bool) {
        error = nil
        notice = nil
        Task {
            do { try await accounts.setShelfShown(shown) } catch { show(error) }
        }
    }

    private func setSharing(_ sharing: Bool) {
        error = nil
        notice = nil
        Task {
            do { try await accounts.setSharing(sharing) } catch { show(error) }
        }
    }

    private func setLeaderboardShown(_ shown: Bool) {
        error = nil
        notice = nil
        Task {
            do { try await accounts.setLeaderboardShown(shown) } catch { show(error) }
        }
    }

    private func setSupporterShown(_ shown: Bool) {
        error = nil
        notice = nil
        Task {
            do { try await accounts.setSupporterShown(shown) } catch { show(error) }
        }
    }

    // MARK: Points

    /// The way to the whole explanation, signed in or not, and whatever the server sent.
    private var guideSection: some View {
        SettingsGroup {
            #if os(tvOS)
            SettingsLinkRow(symbol: "star.circle.fill", tint: Brand.amber, title: L10n.text("How Points Work")) { PointsGuideView(offersSignIn: false) }
            #else
            SettingsLinkRow(symbol: "star.circle.fill", tint: Brand.amber, title: L10n.text("How Points Work"),
                            subtitle: pointsSummary()) { PointsGuideView(offersSignIn: false) }
            #endif
        }
    }

    /// The total, then each way to earn with its rule and what it brought, so people see what's worth doing: adopted
    /// feedback and merged code count far more than volume.
    @ViewBuilder private func earnSection(_ account: Account) -> some View {
        #if os(tvOS)
        pointsSection(account)
        #else
        if let points = account.points {
            let rules = points.rules
            let tiles = [
                EarnTile(symbol: "calendar", tint: .orange, artwork: "k-calendar-orange", title: L10n.text("Daily Use"),
                         detail: L10n.text("+%lld a day you open Yingxia · %lld days", rules.daily, points.days), earned: points.days * rules.daily),
                EarnTile(symbol: "paperplane.fill", tint: Color(red: 0.45, green: 0.55, blue: 1), artwork: "k-send-violet", title: L10n.text("Feedback Sent"),
                         detail: L10n.text("+%lld each, up to %lld a day · %lld counted", rules.sent, rules.sentPerDay, points.sent),
                         earned: points.sent * rules.sent),
                EarnTile(symbol: "checkmark.seal.fill", tint: .green, artwork: "k-badge-verified-green", title: L10n.text("Feedback Adopted"),
                         detail: L10n.text("Bug fixed +%lld, idea +%lld · %lld fixed · %lld adopted", rules.fixed, rules.adopted, points.fixed, points.adopted),
                         earned: points.feedbackEarned),
                EarnTile(symbol: "arrow.triangle.merge", tint: Color(red: 0.75, green: 0.5, blue: 1), artwork: "k-merge-purple", title: L10n.text("Merged Pull Requests"),
                         detail: L10n.text("+%lld each, less for easy ones · %lld merged", rules.pullRequest, points.merged),
                         earned: points.pullRequestsEarned),
            ]
            Section {
                // Four across where they fit (iPad, Mac), otherwise two by two.
                ViewThatFits(in: .horizontal) {
                    Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                        GridRow { ForEach(0..<4, id: \.self) { tiles[$0] } }
                    }
                    .frame(minWidth: 620)
                    Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                        GridRow { tiles[0]; tiles[1] }
                        GridRow { tiles[2]; tiles[3] }
                    }
                }
                #if os(iOS)
                // The tiles' glass shadow spreads past the row's edges; a plain cell clips it off in a hard line (#6228).
                .settingsCardRow()
                #else
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                #endif
            } header: {
                // The whole explanation, one tap from the tiles.
                HStack {
                    Text(L10n.text("How You Earn Points"))
                    Spacer()
                    RouteLink { PointsGuideView(offersSignIn: false) } label: {
                        HStack(spacing: 3) {
                            Text(L10n.text("How Points Work"))
                            Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(MemberCard.goldGlow)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if points.recaps != 0 {
                SettingsGroup {
                    pointsRow(symbol: "square.and.arrow.up", tint: .blue, title: L10n.text("Year in Review Shared"), rule: L10n.text("+%lld a year, when someone opens your link", rules.recapOpened), earned: points.recaps)
                }
            }
            if points.sold != 0 || points.spent != 0 { SettingsGroup { traded(points) } }
            if points.adjusted != 0 {
                SettingsGroup {
                    pointsRow(symbol: "slider.horizontal.3", tint: .gray, title: L10n.text("Set by the Developer"), rule: nil, earned: points.adjusted)
                }
            }
        }
        #endif
    }

    #if os(tvOS)
    @ViewBuilder private func pointsSection(_ account: Account) -> some View {
        if let points = account.points {
            let rules = points.rules
            SettingsGroup(title: L10n.text("Points"),
                          footer: L10n.text("Duplicate or invalid feedback earns nothing. Feedback with your device, build, the source and clear steps is the most likely to be adopted. Feedback sent with /feedback in the Telegram group counts too, for the Telegram account you sign in with.")) {
                pointsRow(symbol: "calendar.circle.fill", tint: .orange, title: L10n.text("Daily Use"),
                          rule: L10n.text("+%lld a day you open Yingxia · %lld days", rules.daily, points.days), earned: points.days * rules.daily)
                pointsRow(symbol: "paperplane.circle.fill", tint: Brand.indigo, title: L10n.text("Feedback Sent"),
                          rule: L10n.text("+%lld each, up to %lld a day · %lld counted", rules.sent, rules.sentPerDay, points.sent),
                          earned: points.sent * rules.sent)
                pointsRow(symbol: "checkmark.seal.fill", tint: .green, title: L10n.text("Feedback Adopted"),
                          rule: L10n.text("Bug fixed +%lld, idea +%lld · %lld fixed · %lld adopted", rules.fixed, rules.adopted, points.fixed, points.adopted),
                          earned: points.feedbackEarned)
                pointsRow(symbol: "arrow.triangle.merge", tint: .purple, title: L10n.text("Merged Pull Requests"),
                          rule: L10n.text("+%lld each, less for easy ones · %lld merged", rules.pullRequest, points.merged),
                          earned: points.pullRequestsEarned)
                if points.recaps != 0 {
                    pointsRow(symbol: "square.and.arrow.up", tint: .blue, title: L10n.text("Year in Review Shared"), rule: L10n.text("+%lld a year, when someone opens your link", rules.recapOpened), earned: points.recaps)
                }
                if points.sold != 0 || points.spent != 0 { traded(points) }
                if points.adjusted != 0 {
                    pointsRow(symbol: "slider.horizontal.3", tint: .gray, title: L10n.text("Set by the Developer"), rule: nil, earned: points.adjusted)
                }
            }
        }
    }
    #endif

    /// Layouts sold and bought, and what can still be spent.
    @ViewBuilder private func traded(_ points: Account.Points) -> some View {
        if points.sold != 0 { pointsRow(symbol: "paintpalette.fill", tint: .purple, title: L10n.text("Layouts Sold"), rule: nil, earned: points.sold) }
        if points.spent != 0 { pointsRow(symbol: "bag.fill", tint: .orange, title: L10n.text("Layouts Bought"), rule: nil, earned: -points.spent) }
        SettingsRow(symbol: "star.circle.fill", tint: Brand.amber, title: L10n.text("Points to Spend"), subtitle: nil) { Text(points.balance.formatted()).monospacedDigit().foregroundStyle(.secondary) }
    }

    private func pointsRow(symbol: String, tint: Color, title: String, rule: String?, earned: Int) -> some View {
        SettingsRow(symbol: symbol, tint: tint, title: title, subtitle: rule) {
            Text(verbatim: earned > 0 ? "+\(earned.formatted())" : earned.formatted()).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func feedbackSection(_ account: Account) -> some View {
        if !account.feedback.issues.isEmpty {
            // One summary row: the list of messages opens on its own page, so a member with many
            // feedback items doesn't scroll past the whole list to reach the rest of the account (#2419).
            SettingsGroup {
                SettingsLinkRow(symbol: "paperplane.fill", title: L10n.text("Your Feedback"),
                                subtitle: L10n.text("%lld sent · %lld adopted", account.feedback.sent, account.feedback.used)) {
                    feedbackPage(account.feedback)
                }
            }
        }
    }

    /// Not private: `-qaPage account-feedback` (QAAccountFeedback) opens it by itself.
    func feedbackPage(_ feedback: Account.Feedback) -> some View {
        let sent = Feedback.sent().filter { $0.key != nil }
        return SettingsPage(title: L10n.text("Your Feedback"), symbol: "paperplane.fill",
                     subtitle: L10n.text("%lld sent · %lld adopted", feedback.sent, feedback.used), glassCards: true) {
            SettingsGroup(footer: feedbackNote(feedback)) {
                ForEach(feedback.issues) { issue in
                    issueRow(issue, sent: sent.first { $0.number == issue.number })
                }
            }
        }
    }

    /// What the Pro and Core tags on the list mean, when it has any.
    private func feedbackNote(_ feedback: Account.Feedback) -> String? {
        let kinds = Set(feedback.issues.compactMap { MemberTag.Kind(tier: $0.tier) })
        if kinds.count > 1 { return L10n.text("Feedback from Pro and Core members is handled first.") }
        return kinds.first?.note
    }

    /// Merged pull requests that count, and the account ID to put in a pull request's description.
    @ViewBuilder private func contributeSection(_ account: Account) -> some View {
        let rules = account.points?.rules ?? .standard
        SettingsGroup(title: L10n.text("Contribute Code"),
                      footer: L10n.text("Put “Yingxia account: %@” in the description of your pull request on GitHub, or your Telegram @username. Each one merged earns %lld points; easy ones earn fewer.",
                                        account.id, rules.pullRequest)) {
            let pulls = account.pullRequests ?? []
            ForEach(showsAllPullRequests ? pulls : Array(pulls.prefix(5))) { pull in
                pullRequestRow(pull, rules: rules)
            }
            if pulls.count > 5 {
                Button { showsAllPullRequests.toggle() } label: {
                    SettingsRow(symbol: showsAllPullRequests ? "chevron.up" : "chevron.down", tint: .gray,
                                title: L10n.text(showsAllPullRequests ? "Show Less" : "Show All"))
                }
                .buttonStyle(.plain)
            }
            SettingsRow(symbol: "number.circle.fill", tint: .gray, title: L10n.text("Account ID")) {
                HStack(spacing: 10) {
                    Text(verbatim: account.id).font(.footnote.monospaced()).foregroundStyle(.secondary)
                    #if !os(tvOS)
                    Button { copyAccountID(account.id) } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L10n.text("Copy Account ID"))
                    #endif
                }
            }
        }
    }

    #if !os(tvOS)
    private func copyAccountID(_ id: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(id, forType: .string)
        #else
        UIPasteboard.general.string = id
        #endif
        error = nil
        notice = L10n.text("Account ID copied.")
    }
    #endif

    @ViewBuilder private func pullRequestRow(_ pull: Account.PullRequest, rules: Account.Points.Rules) -> some View {
        let small = pull.small == true
        let points = pull.points ?? (small ? rules.pullRequestSmall : rules.pullRequest)
        // A small one says why it earned less.
        let subtitle = ["#\(pull.number)", L10n.text("Pull request: merged"),
                        small ? L10n.text("Pull request: easy") : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let label = SettingsRow(symbol: "arrow.triangle.merge", tint: .purple, title: pull.title.isEmpty ? "#\(pull.number)" : pull.title,
                                subtitle: subtitle) {
            StatusPill(text: "+\(points.formatted())", tint: Color(red: 0.75, green: 0.5, blue: 1))
        }
        #if os(tvOS)
        // A page with nothing focusable strands the remote and Back leaves the app: make the row
        // focusable, as the Licenses and How Points Work pages do (TVReadingRowStyle).
        Button {} label: { label }.buttonStyle(TVReadingRowStyle())
        #else
        if let url = URL(string: "https://github.com/jo32/tvbox-silicon/pull/\(pull.number)") {
            Link(destination: url) { label.contentShape(Rectangle()) }.buttonStyle(.plain)
        } else {
            label
        }
        #endif
    }

    @ViewBuilder private func issueRow(_ issue: Account.Feedback.Issue, sent: Feedback.Sent?) -> some View {
        let day = Date(timeIntervalSince1970: issue.sent).formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: L10n.locale))
        // No title yet (GitHub not asked): the number leads, so it isn't said twice.
        let label = SettingsRow(symbol: Self.statusSymbol(issue.status), tint: Self.statusTint(issue.status),
                                title: issue.title.isEmpty ? L10n.text("Feedback #%lld", issue.number) : issue.title,
                                subtitle: issue.title.isEmpty ? day : "#\(issue.number) · \(day)", tag: MemberTag.Kind(tier: issue.tier)) {
            StatusPill(text: Self.statusText(issue.status), tint: Self.statusTint(issue.status))
        }
        #if os(tvOS)
        // A page with nothing focusable strands the remote and Back leaves the app: make the row
        // focusable, as the Licenses and How Points Work pages do (TVReadingRowStyle).
        Button {} label: { label }.buttonStyle(TVReadingRowStyle())
        #else
        if let sent {
            DisclosureGroup {
                AccountFeedbackThread(item: sent)
                    .padding(.vertical, 8)
            } label: {
                label
            }
        } else if let url = URL(string: "https://github.com/jo32/tvbox-silicon/issues/\(issue.number)") {
            Link(destination: url) { label.contentShape(Rectangle()) }.buttonStyle(.plain)
        } else {
            label
        }
        #endif
    }

    /// How a message is doing; Send Feedback lists the account's other devices' with the same words (#9435).
    static func statusText(_ status: String) -> String {
        switch status {
        case "fixed": L10n.text("Fixed")
        case "adopted": L10n.text("Adopted")
        case "declined": L10n.text("Not planned")
        case "duplicate": L10n.text("Duplicate")
        case "closed": L10n.text("Feedback status: closed")
        default: L10n.text("Feedback status: open")
        }
    }
    static func statusSymbol(_ status: String) -> String {
        switch status {
        case "fixed", "adopted": "checkmark.circle.fill"
        case "declined", "duplicate": "minus.circle.fill"
        case "closed": "checkmark.circle"
        default: "circle.dotted"
        }
    }
    static func statusTint(_ status: String) -> Color {
        switch status {
        case "fixed", "adopted": .green
        case "declined", "duplicate", "closed": .gray
        default: .blue
        }
    }

    @ViewBuilder private func methodsSection(_ account: Account) -> some View {
        let addsApple = !account.has("apple") && accounts.offersApple
        let addsTelegram = !account.has("telegram")
        SettingsGroup(title: L10n.text("Sign-in Methods"),
                      footer: addsApple || addsTelegram ? L10n.text("Add another way to sign in, so the same account works on every device.") : nil) {
            ForEach(account.identities) { identity in
                SettingsRow(symbol: identity.provider == "apple" ? "apple.logo" : "paperplane.fill",
                            tint: identity.provider == "apple" ? .gray : AccountColors.telegram,
                            title: identityText(identity), subtitle: identityDetail(identity)) {
                    Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            if addsApple || addsTelegram {
                #if os(tvOS)
                if addsApple { TVSettingsAction(title: L10n.text("Add Sign in with Apple"), busy: accounts.busy) { signInWithApple() } }
                if addsTelegram { TVSettingsAction(title: L10n.text("Add Telegram"), busy: accounts.busy) { startTelegram() } }
                #else
                signInButtons(apple: addsApple, telegram: addsTelegram)
                #endif
            }
        }
    }

    @ViewBuilder private var messages: some View {
        if error != nil || notice != nil {
            SettingsGroup {
                if let error {
                    SettingsRow(symbol: "exclamationmark.triangle.fill", tint: .orange, title: error)
                }
                if let notice {
                    SettingsRow(symbol: "checkmark.circle.fill", tint: .green, title: notice)
                }
            }
        }
    }

    @ViewBuilder private var endSection: some View {
        SettingsGroup(footer: deletionWarning) {
            SettingsActionRow(symbol: "rectangle.portrait.and.arrow.right", title: L10n.text("Sign Out")) {
                Task { await accounts.signOut() }
            }
            #if os(tvOS)
            // A second press confirms: dialogs on pushed tvOS pages can hang (#272). While it waits for that press, the
            // note under the row says what goes with the account, as the dialog on iPhone, iPad and Mac does.
            // TVSettingsAction's row, with the focus watched on the button itself.
            Button {
                if confirmsDeletion { deleteAccount() } else { confirmsDeletion = true }
            } label: {
                TVSettingsRowLabel(title: L10n.text(confirmsDeletion ? "Press Again to Delete Account" : "Delete Account"), busy: accounts.busy)
                    .foregroundStyle(Brand.rose)
            }
            .glassRow()
            .focused($deletionFocused)
            .onChange(of: deletionFocused) { _, focused in if !focused { confirmsDeletion = false } }
            .accessibilityIdentifier("account.delete")
            #else
            SettingsActionRow(symbol: "person.crop.circle.badge.xmark", title: L10n.text("Delete Account"), destructive: true) { confirmsDeletion = true }
            #endif
        }
    }

    /// Apple TV's note under Delete Account while it waits for the second press; the other platforms say it in the dialog.
    private var deletionWarning: String? {
        #if os(tvOS)
        confirmsDeletion ? L10n.text("Your feedback points and Pro time are deleted with it, and can't be brought back.") : nil
        #else
        nil
        #endif
    }

    private func deleteAccount() {
        confirmsDeletion = false
        Task {
            do { try await accounts.delete() } catch { show(error) }
        }
    }
}

#if !os(tvOS)
/// A sign-in button: Apple and Telegram share the shape, height, type and icon layout. Apple's keeps what its
/// guidelines ask of a custom button (the Apple logo, "Sign in with Apple", black on a light page and white on a dark
/// one); Telegram's is Telegram blue.
private struct SignInButton: View {
    enum Kind { case apple, telegram }
    let kind: Kind
    let title: String
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: kind == .apple ? "apple.logo" : "paperplane.fill")
                    .font(.system(size: kind == .apple ? 19 : 16, weight: .semibold))
                    .frame(width: 22)
                Text(title).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.system(size: Self.fontSize, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: Self.height)
            .background(background, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(Pressed())
        .opacity(isEnabled ? 1 : 0.5)
    }

    #if os(macOS)
    private static let height: CGFloat = 40, fontSize: CGFloat = 15
    #else
    private static let height: CGFloat = 50, fontSize: CGFloat = 17
    #endif

    private var background: Color {
        switch kind {
        case .apple: colorScheme == .dark ? .white : .black
        case .telegram: AccountColors.telegram
        }
    }

    private var foreground: Color {
        kind == .apple && colorScheme == .dark ? .black : .white
    }

    private struct Pressed: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
        }
    }
}
#endif

/// The row on Settings that opens the Account page: the name when signed in, otherwise what signing in is for.
#if os(iOS)
/// The top of Settings on iPhone and iPad: who is signed in, large, like the account card in the Settings app. Signed out,
/// it says what an account is for.
struct AccountHeaderRow: View {
    @State private var accounts = AccountStore.shared
    @AppStorage(IconStyle.key) private var iconStyle = IconStyle.kubai
    /// The viewer's own picture, when they set one (#4038).
    @State private var customAvatar: CGImage?
    var body: some View {
        RouteLink { AccountView() } label: {
            HStack(spacing: 14) {
                avatar
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(accounts.account?.displayName ?? L10n.text("Sign In"))
                            .font(.title3.weight(.semibold)).foregroundStyle(.primary)
                        if accounts.isPro { MemberTag(kind: .pro) } else if accounts.isCore { MemberTag(kind: .core) }
                    }
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            .padding(.vertical, 8)
        }
        .accessibilityIdentifier("settings.account")
        .task {
            await loadCustomAvatar()
            await accounts.refresh()
        }
        // Set or taken away on the Account page (a long press on the card's picture).
        .onReceive(NotificationCenter.default.publisher(for: ProfileAvatar.changed)) { _ in
            Task { await loadCustomAvatar() }
        }
        .task { await accounts.checkAppTransaction() }
    }

    private func loadCustomAvatar() async {
        let id = Profiles.shared.current.id
        customAvatar = await Task.detached(priority: .userInitiated) { ProfileAvatar.load(profileID: id) }.value
    }

    /// The viewer's own picture when they set one (#4038); else the signed-in person's Telegram picture or
    /// initial; signed out, the account artwork.
    @ViewBuilder private var avatar: some View {
        if let customAvatar {
            Image(decorative: customAvatar, scale: 1).resizable().scaledToFill()
                .frame(width: 58, height: 58).clipShape(Circle())
                .accessibilityHidden(true)
        } else if let account = accounts.account, !account.displayName.trimmingCharacters(in: .whitespaces).isEmpty {
            AccountAvatar(name: account.displayName, url: account.telegramAvatar, size: 58,
                          initialFont: .system(size: 24, weight: .semibold, design: .rounded), foreground: .white,
                          background: LinearGradient(colors: [Color(red: 0.45, green: 0.47, blue: 1),
                                                              Color(red: 0.32, green: 0.3, blue: 0.86)],
                                                     startPoint: .top, endPoint: .bottom))
        } else if iconStyle == .symbols {
            Image(systemName: "person.crop.circle.fill").resizable().scaledToFit()
                .symbolRenderingMode(.hierarchical).foregroundStyle(Brand.indigo)
                .frame(width: 58, height: 58)
                .accessibilityHidden(true)
        } else {
            Image("k-user-round-indigo").resizable().interpolation(.high).scaledToFit()
                .frame(width: 64, height: 64).frame(width: 58, height: 58)
                .accessibilityHidden(true)
        }
    }

    private var subtitle: String {
        guard let account = accounts.account else {
            return accounts.proAvailable ? L10n.text("Feedback points and Pro codes") : L10n.text("Feedback points")
        }
        return L10n.text("%lld points", account.feedback.points)
    }
}
#endif

struct AccountSettingsRow: View {
    @State private var accounts = AccountStore.shared
    var body: some View {
        Group {
            #if os(tvOS)
            TVSettingsLink(title: L10n.text("Account"), value: accounts.account?.displayName ?? L10n.text("Not signed in")) { AccountView() }
            #else
            SettingsLinkRow(symbol: "person.crop.circle.fill", tint: Brand.indigo, title: accounts.account?.displayName ?? L10n.text("Sign In"),
                            subtitle: subtitle) { AccountView() }
            #endif
        }
        .task { await accounts.refresh() }
        .task { await accounts.checkAppTransaction() }
    }

    private var subtitle: String {
        guard let account = accounts.account else {
            return accounts.proAvailable ? L10n.text("Feedback points and Pro codes") : L10n.text("Feedback points")
        }
        let points = L10n.text("%lld points", account.feedback.points)
        return accounts.isPro ? "\(L10n.text("Pro")) · \(points)" : accounts.isCore ? "\(L10n.text("Core")) · \(points)" : points
    }
}

#if DEBUG
/// `-qaPage account-feedback` (with `-qaAccounts` and `-qaAccountToken`): Settings › Account › Your Feedback by itself,
/// to see its rows (the Pro tag) without a tap.
struct QAAccountFeedback: View {
    @State private var accounts = AccountStore.shared
    var body: some View {
        Group {
            if let account = accounts.account { AccountView().feedbackPage(account.feedback) } else { ProgressView() }
        }
        .task { await accounts.refresh() }
    }
}
#endif
