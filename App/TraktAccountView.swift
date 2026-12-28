import SwiftUI
import TVCore

/// A title's name and poster in the viewer's language: Trakt has English ones only. Asked for once a launch, for what is on screen.
@MainActor private enum TraktTitles {
    struct Known { var name: String; var poster: URL? }
    static var known: [String: Known] = [:]
    private static var asking: [String: Task<Known?, Never>] = [:]

    static func find(_ watch: TraktWatch) async -> Known? {
        let key = watch.work
        if let found = known[key] { return found }
        guard let id = watch.tmdb else { return nil }
        if let running = asking[key] { return await running.value }
        let task = Task { () -> Known? in
            guard let details = try? await TMDBMatch.details(watch.isMovie ? .movie : .tv, id: id, season: nil) else { return nil }
            return Known(name: details.name, poster: details.poster)
        }
        asking[key] = task
        let found = await task.value
        asking[key] = nil
        if let found { known[key] = found }
        return found
    }
}

/// Draws a watched title once its own name and poster are known; Trakt's stand in until then.
private struct TraktTitle<Content: View>: View {
    let watch: TraktWatch
    @ViewBuilder let content: (_ name: String, _ poster: URL?) -> Content
    @State private var found: TraktTitles.Known?

    var body: some View {
        let known = found ?? TraktTitles.known[watch.work]
        content(known.map { ContentText.display($0.name) } ?? watch.title, known?.poster ?? watch.poster)
            .task(id: watch.work) {
                guard TraktTitles.known[watch.work] == nil else { return }
                let answer = await TraktTitles.find(watch)
                if !Task.isCancelled { withAnimation(.smooth) { found = answer } }
            }
    }
}

/// Settings › Trakt (#2957). Signed out: what it is for and one button. Signed in: who it is, how much they watched, what they
/// watched last and their whole history, read again each time Trakt was told of something. While signed in, the movies and
/// episodes that matched TMDB are checked in on Trakt as they play (Sources/TVCore/TraktScrobble.swift).
/// Apple TV shows the code on the page (a sheet over a pushed tvOS page can loop forever); elsewhere it is a sheet.
struct TraktAccountView: View {
    @State private var tokens: TraktTokens?
    @State private var overview: TraktOverview?
    @State private var history: [TraktWatch] = []
    @State private var answered = false
    @State private var failed = false
    @State private var page = 1
    @State private var isLast = true
    @State private var loadingMore = false
    @State private var loaded = false
    @State private var changes = 0
    #if !os(tvOS)
    @State private var signingIn = false
    #endif
    private static let red = Color(red: 0.93, green: 0.11, blue: 0.14)

    var body: some View {
        content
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
            // Again after each thing Trakt was told, so what was just watched is there.
            .onReceive(NotificationCenter.default.publisher(for: .traktHistoryChanged).receive(on: RunLoop.main)) { _ in changes += 1 }
            .task(id: "\(tokens != nil) \(changes)") { await load() }
            #if !os(tvOS)
            .sheet(isPresented: $signingIn) {
                TraktSignInSheet { signed in withAnimation(.smooth) { tokens = signed }; signingIn = false }
            }
            #endif
    }

    private func load() async {
        guard tokens != nil else { return }
        async let first = TraktAccount.shared.history()
        async let about = TraktAccount.shared.overview()
        let watched = try? await first, account = try? await about
        // Tokens Trakt no longer takes have signed out meanwhile.
        let still = await TraktAccount.shared.tokens
        guard !Task.isCancelled else { return }
        withAnimation(.smooth) {
            tokens = still
            if let account { overview = account }
            if let watched {
                // Pages loaded further down stay.
                let known = Set(watched.watches.map(\.id))
                if page == 1 { isLast = watched.isLast }
                history = watched.watches + (page == 1 ? [] : history.filter { !known.contains($0.id) })
            }
            failed = watched == nil
            answered = true
        }
    }

    private func loadMore() {
        guard !loadingMore, !isLast else { return }
        loadingMore = true
        Task {
            if let next = try? await TraktAccount.shared.history(page: page + 1), tokens != nil {
                let known = Set(history.map(\.id))
                withAnimation(ContinuousMotion.rows) { history += next.watches.filter { !known.contains($0.id) } }
                page += 1
                isLast = next.isLast
            }
            loadingMore = false
        }
    }

    /// Signed out here at once; Trakt is asked to revoke the tokens in the background.
    private func signOut() {
        withAnimation(.smooth) { tokens = nil; overview = nil; history = []; page = 1; isLast = true; answered = false }
        Task { await TraktAccount.shared.signOut() }
    }

    private var numbers: [(label: String, value: Int?)] {
        [(L10n.text("Movies"), overview?.movies), (L10n.text("Series"), overview?.shows), (L10n.text("Episodes Watched"), overview?.episodes)]
    }

    private func episode(_ watch: TraktWatch) -> String? {
        guard let season = watch.season, let number = watch.number else { return nil }
        return L10n.text("S%lld · E%lld", season, number)
    }

    private func item(_ watch: TraktWatch, name: String, poster: URL?) -> TMDBCatalog.Item? {
        watch.tmdb.map {
            TMDBCatalog.Item(id: $0, mediaType: watch.isMovie ? .movie : .tv, name: name, originalName: watch.title, year: watch.year, overview: "",
                             poster: poster, backdrop: nil, rating: nil, genreIDs: [])
        }
    }

    private func title(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return L10n.text("Today") }
        if Calendar.current.isDateInYesterday(day) { return L10n.text("Yesterday") }
        return day.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: L10n.locale))
    }

    private static var disclaimer: String { L10n.text("Yingxia uses Trakt but is not endorsed or certified by Trakt.") }

    /// Why there is no history to show, when there is none.
    private var emptyNote: String? {
        guard answered, history.isEmpty else { return nil }
        return failed ? L10n.text("Trakt didn't answer. Your history will show when it does.")
            : L10n.text("Nothing watched yet. Movies and episodes show up here once you have seen most of one.")
    }

    #if os(tvOS)
    private var content: some View {
        SettingsPage(title: L10n.text("Trakt"), symbol: "list.and.film", glassCards: true) {
            if let tokens {
                SettingsGroup(footer: TraktNote.signedIn) {
                    SettingsRow(symbol: "person.crop.circle.fill", tint: .red, title: tokens.username ?? L10n.text("Signed In"),
                                subtitle: L10n.text("Signed in to Trakt")) {
                        Button(L10n.text("Sign Out")) { signOut() }
                            .settingsButton()
                            .accessibilityIdentifier("trakt.signOut")
                    }
                    WatchAccountNumbers(items: numbers).padding(.vertical, 24)
                }
                if let emptyNote { SettingsGroup(title: L10n.text("Watch History"), footer: emptyNote) { EmptyView() } }
                ForEach(TraktWatch.days(history), id: \.day) { day in
                    TVSettingsSection(title: title(day.day)) {
                        ForEach(day.watches) { watch in
                            TraktTitle(watch: watch) { name, poster in
                                if let item = item(watch, name: name, poster: poster) {
                                    TVSettingsLink(title: name, value: episode(watch)) { DiscoverDetailView(item: item) }
                                } else {
                                    TVSettingsRowLabel(title: name, value: episode(watch))
                                }
                            }
                        }
                    }
                }
                if !isLast { Button(L10n.text("Load More"), action: loadMore).settingsButton().disabled(loadingMore) }
            } else if loaded {
                TraktCodeSignIn { tokens = $0 }
            }
            SettingsGroup(footer: Self.disclaimer) { EmptyView() }
        }
    }
    #else
    private var content: some View {
        GeometryReader { proxy in
            ScrollView {
                Group {
                    if let tokens { viewer(tokens).transition(.opacity) }
                    else if loaded { welcome.frame(minHeight: proxy.size.height * 0.88).transition(.opacity) }
                }
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .screenBackdrop()
        .navigationTitle(tokens == nil ? "" : L10n.text("Trakt"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            Image(RatingValue.Site.trakt.asset).resizable().interpolation(.high).scaledToFit().frame(width: 58, height: 58)
                .frame(width: 104, height: 104)
                .background(LinearGradient(colors: [.white, Color(red: 1, green: 0.93, blue: 0.94)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .shadow(color: Self.red.opacity(0.35), radius: 28, y: 12)
                .accessibilityHidden(true)
            Text(L10n.text("Connect to Trakt")).font(.system(size: 28, weight: .bold)).padding(.top, 28).accessibilityAddTraits(.isHeader)
            Text(L10n.text("Keep what you watch on Trakt, and see your watch history here."))
                .font(.body).foregroundStyle(.secondary).padding(.top, 8)
            Button { signingIn = true } label: {
                Text(L10n.text("Sign In")).font(.body.weight(.semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 50)
                    .background(Color(red: 0.82, green: 0.1, blue: 0.14), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain).padding(.top, 34)
            .accessibilityIdentifier("trakt.signIn")
            Text(TraktNote.signedOut).font(.footnote).foregroundStyle(.secondary).padding(.top, 16)
            Text(Self.disclaimer).font(.caption).foregroundStyle(.tertiary).padding(.top, 14)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
        .padding(.horizontal, 28).padding(.vertical, 24)
    }

    private func viewer(_ tokens: TraktTokens) -> some View {
        let name = tokens.username ?? L10n.text("Signed In")
        return VStack(spacing: 0) {
            WatchAccountAvatar(url: overview?.avatar, name: name, tint: Self.red).shadow(color: Self.red.opacity(0.3), radius: 24, y: 10)
            Text(name).font(.title2.weight(.bold)).lineLimit(1).padding(.top, 16).padding(.horizontal, 20)
            WatchAccountCard(items: numbers).padding(.top, 26)
            if !history.isEmpty {
                WatchAccountShelf(title: L10n.text("Recently Watched"), items: Array(TraktWatch.latest(history).prefix(20))) { watch in
                    open(watch) { name, poster in
                        WatchAccountCover(cover: poster, title: name, detail: episode(watch) ?? watch.year.map(String.init) ?? " ")
                    }
                }
                .padding(.top, 28).transition(.opacity)
                days.padding(.top, 30).transition(.opacity)
            } else if let emptyNote {
                Text(emptyNote).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 360).padding(.horizontal, 28).padding(.top, 34).transition(.opacity)
            }
            Text(TraktNote.signedIn).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 460).padding(.horizontal, 28).padding(.top, 28)
            WatchAccountSignOut(action: signOut).padding(.top, 22).accessibilityIdentifier("trakt.signOut")
            Text(Self.disclaimer).font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center).padding(.horizontal, 28).padding(.top, 18)
        }
        .frame(maxWidth: 680)
        .padding(.vertical, 28)
    }

    /// Opens the title's page in the app; one without a TMDB number just shows.
    @ViewBuilder private func open<Label: View>(_ watch: TraktWatch, @ViewBuilder label: @escaping (String, URL?) -> Label) -> some View {
        TraktTitle(watch: watch) { name, poster in
            if let item = item(watch, name: name, poster: poster) {
                RouteLink { DiscoverDetailView(item: item) } label: { label(name, poster) }.buttonStyle(.plain)
            } else {
                label(name, poster)
            }
        }
    }

    private var days: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("Watch History")).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(TraktWatch.days(history), id: \.day) { day in
                Text(title(day.day)).font(.subheadline).foregroundStyle(.secondary).padding(.top, 8)
                VStack(spacing: 0) {
                    ForEach(day.watches) { watch in
                        open(watch) { name, poster in row(watch, name: name, poster: poster) }
                        if watch.id != day.watches.last?.id { Divider().padding(.leading, 68) }
                    }
                }
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            if !isLast {
                Button(action: loadMore) {
                    Text(L10n.text("Load More")).font(.subheadline.weight(.semibold)).opacity(loadingMore ? 0 : 1)
                        .overlay { if loadingMore { ProgressView().appControlSize(.small) } }
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .background(.primary.opacity(0.06), in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain).disabled(loadingMore).padding(.top, 8)
                .accessibilityIdentifier("trakt.more")
            }
        }
        .padding(.horizontal, 20)
    }

    private func row(_ watch: TraktWatch, name: String, poster: URL?) -> some View {
        HStack(spacing: 12) {
            PosterImage(url: poster).frame(width: 40, height: 58).background(.primary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(episode(watch) ?? watch.year.map(String.init) ?? L10n.text("Movies")).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(watch.date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale)))
                .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 9).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
    #endif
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
