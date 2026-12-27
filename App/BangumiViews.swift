import SwiftUI
import TVCore

/// Tells Bangumi how far comics and novels were read and which anime was watched, for someone signed in there. A book counts once
/// it has been open a minute, an episode once most of it was seen; what couldn't be sent waits on the device. Never in Incognito, only from the main profile, and never an imported
/// file or a book from the reader's own server.
@MainActor final class BangumiSync {
    static let shared = BangumiSync()
    private static let key = "bangumi.pending", watchedKey = "bangumi.pendingWatched"
    /// How much of an episode, in percent, counts as watched: its credits may be skipped.
    static let watchedFrom = 80.0
    /// Pages turn every few seconds; one message a while is enough.
    static let pause: Duration = .seconds(8)

    private struct Waiting: Codable { var title: String; var author: String?; var isNovel: Bool; var place: Bangumi.Place }
    private var waiting: [String: Waiting]
    private var watched: [TraktScrobble.Item]
    private var seen: Set<TraktPlayback> = []
    private var told: [String: String] = [:]
    private var opened: [String: Date] = [:]
    private var timer: Task<Void, Never>?
    private var sending = false

    init() {
        waiting = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Waiting].self, from: $0) } ?? [:]
        watched = UserDefaults.standard.data(forKey: Self.watchedKey).flatMap { try? JSONDecoder().decode([TraktScrobble.Item].self, from: $0) } ?? []
    }

    static func covers(_ book: ReadingCommunity.Book) -> Bool {
        book.isPublic && !book.title.isEmpty && Incognito.remembers(book.isNovel ? .novels : .manga)
    }

    /// From the readers, whenever they save their place.
    func read(_ book: ReadingCommunity.Book, part: String, finished: Bool, place found: () -> Bangumi.Place) {
        guard Self.covers(book), Profiles.shared.current.isMain else { return }
        let key = book.key
        guard let since = opened[key] else { opened[key] = Date(); return }
        guard Date().timeIntervalSince(since) >= ReadingReporter.minimumTime else { return }
        // The same chapter, page after page.
        let point = part + (finished ? "|end" : "")
        guard told[key] != point else { return }
        told[key] = point
        let place = found()
        waiting[key] = Waiting(title: book.title, author: book.author, isNovel: book.isNovel, place: place)
        save()
        timer?.cancel()
        timer = Task { try? await Task.sleep(for: Self.pause); if !Task.isCancelled { flush() } }
    }

    /// From the player, when a video of the main profile is paused, ends or closes.
    func watched(_ playback: TraktPlayback, progress: Double) {
        guard progress >= Self.watchedFrom, Incognito.shared.remembers, seen.insert(playback).inserted else { return }
        Task {
            guard await BangumiClient.shared.user != nil else { seen.remove(playback); return }
            var item = playback.item
            if item == nil { item = await TraktScrobbler.lookUp(playback) }
            // Not matched yet: the next pause, or its end, may know.
            guard let item else { seen.remove(playback); return }
            guard !watched.contains(item) else { return }
            watched = Array((watched + [item]).suffix(200))
            save()
            flush()
        }
    }

    /// One episode or film; false when it has to wait.
    private func send(_ item: TraktScrobble.Item) async -> Bool {
        do {
            let details = switch item {
            case .movie(let id): try await TMDBMatch.details(.movie, id: id, season: nil)
            case .episode(let show, let season, _): try await TMDBMatch.details(.tv, id: show, season: season)
            }
            guard let viewing = Bangumi.Viewing(item, details: details) else { return true }
            return try await BangumiClient.shared.watched(viewing)
        } catch BangumiClient.Failure.server(let status) where (400..<500).contains(status) && status != 429 {
            // Bangumi won't take this one, however often it is asked.
            Diagnostics.shared.record(.warning, "bangumi", "episode refused status=\(status)")
            return true
        } catch {
            Diagnostics.shared.record(.debug, "bangumi", "episode not sent: \(Diagnostics.describe(error))")
            return false
        }
    }

    func flush() {
        guard !sending, !(waiting.isEmpty && watched.isEmpty) else { return }
        sending = true
        Task {
            defer { sending = false }
            guard await BangumiClient.shared.user != nil else { waiting = [:]; watched = []; save(); return }
            // An episode may join while another is on its way.
            while let item = watched.first {
                guard await send(item) else { break }
                watched.removeAll { $0 == item }
                save()
            }
            for (key, item) in waiting {
                do {
                    let done = try await BangumiClient.shared.read(.init(title: item.title, author: item.author, isNovel: item.isNovel), place: item.place)
                    // Another page may have been turned meanwhile.
                    if done, waiting[key]?.place == item.place { waiting[key] = nil; save() }
                } catch {
                    Diagnostics.shared.record(.debug, "bangumi", "progress not sent: \(Diagnostics.describe(error))")
                    return
                }
            }
        }
    }

    private func save() {
        if waiting.isEmpty { UserDefaults.standard.removeObject(forKey: Self.key) }
        else { UserDefaults.standard.set(try? JSONEncoder().encode(waiting), forKey: Self.key) }
        if watched.isEmpty { UserDefaults.standard.removeObject(forKey: Self.watchedKey) }
        else { UserDefaults.standard.set(try? JSONEncoder().encode(watched), forKey: Self.watchedKey) }
    }
}

extension Bangumi.Status {
    var title: String {
        switch self {
        case .planned: L10n.text("Plan to Read")
        case .reading: L10n.text("Reading Now")
        case .finished: L10n.text("Finished Reading")
        case .onHold: L10n.text("On Hold")
        case .dropped: L10n.text("Dropped")
        }
    }
    var symbol: String {
        switch self {
        case .planned: "bookmark"
        case .reading: "book"
        case .finished: "checkmark.circle"
        case .onHold: "clock"
        case .dropped: "eye.slash"
        }
    }
    static let listed: [Self] = [.planned, .reading, .finished, .onHold, .dropped]
}

/// On a comic's or a novel's page: its score on Bangumi and, signed in, where the reader is with it there, to change with a
/// tap. Nothing shows for a book Bangumi doesn't have.
struct BangumiLine: View {
    let book: ReadingCommunity.Book
    @State private var subject: Bangumi.Subject?
    @State private var collection: Bangumi.Collection?
    @State private var signedIn = false
    @State private var failed = false
    #if os(tvOS)
    private static let size: CGFloat = 28
    #else
    private static let size: CGFloat = 16
    #endif

    var body: some View {
        // A stack, not a Group: with nothing in it yet, a Group would never start the task.
        ZStack(alignment: .leading) {
            if let subject, score(subject) != nil || signedIn {
                HStack(spacing: Self.size * 0.8) {
                    if let score = score(subject) {
                        HStack(spacing: Self.size * 0.4) {
                            RatingBadge(value: score, size: Self.size)
                            Text(L10n.text("%lld votes", subject.votes)).foregroundStyle(.secondary)
                        }
                        .environment(\.ratingLinkContext, RatingLinkContext(name: book.title, bangumiID: subject.id))
                    }
                    if signedIn { mine(subject) }
                }
                .lineLimit(1)
                #if os(tvOS)
                .font(.callout.weight(.medium))
                #else
                .font(.footnote)
                .frame(height: 26)
                #endif
                .transition(.opacity)
                .accessibilityIdentifier("book.bangumi")
            }
        }
        .task(id: book.key) { await load() }
    }

    private func score(_ subject: Bangumi.Subject) -> RatingValue? { RatingValue.bangumi(subject.score).flatMap { RatingSites.shown([$0]).first } }

    private var state: String {
        guard let collection else { return L10n.text("Add to Bangumi") }
        var parts = [collection.status.title]
        if collection.status != .finished {
            if collection.chapter > 0 { parts.append(L10n.text("Chapter %lld", collection.chapter)) }
            else if collection.volume > 0 { parts.append(L10n.text("Volume %lld", collection.volume)) }
        }
        if collection.rating > 0 { parts.append("★ \(collection.rating)") }
        return parts.joined(separator: " · ")
    }

    private func mine(_ subject: Bangumi.Subject) -> some View {
        Menu {
            Section(L10n.text("Bangumi")) {
                ForEach(Bangumi.Status.listed) { status in
                    Button { change(subject) { $0.status = status } send: { try await $0.set(subject.id, status: status) } } label: {
                        Label(status.title, menuIcon: collection?.status == status ? "checkmark" : status.symbol)
                    }
                }
            }
            Menu(L10n.text("My Rating"), menuIcon: "star") {
                ForEach((1...10).reversed(), id: \.self) { rating in
                    Button { change(subject) { $0.rating = rating } send: { try await $0.rate(subject.id, rating) } } label: {
                        if collection?.rating == rating { Label("\(rating)", menuIcon: "checkmark") } else { Text("\(rating)") }
                    }
                }
                if collection?.rating ?? 0 > 0 {
                    Button(L10n.text("Remove Rating"), menuIcon: "trash", role: .destructive) { change(subject) { $0.rating = 0 } send: { try await $0.rate(subject.id, 0) } }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(failed ? L10n.text("Not saved. Try again.") : state).contentTransition(.opacity)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            #if !os(tvOS)
            .fontWeight(.medium).padding(.horizontal, 11).frame(height: 26)
            .background(.primary.opacity(0.08), in: Capsule()).contentShape(Capsule())
            #endif
        }
        #if os(tvOS)
        .controlButton()
        #else
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        #endif
        .accessibilityIdentifier("book.bangumi.mine")
    }

    /// Shown at once; put back, and said so, when Bangumi didn't take it.
    private func change(_ subject: Bangumi.Subject, _ edit: (inout Bangumi.Collection) -> Void, send: @escaping (BangumiClient) async throws -> Void) {
        let old = collection
        var next = old ?? Bangumi.Collection(status: .reading)
        edit(&next)
        withAnimation(.smooth) { collection = next; failed = false }
        Task {
            do { try await send(.shared) } catch {
                Diagnostics.shared.record(.warning, "bangumi", "change not saved: \(Diagnostics.describe(error))")
                let still = await BangumiClient.shared.user != nil
                withAnimation(.smooth) { collection = old; failed = true; signedIn = still }
                try? await Task.sleep(for: .seconds(3))
                withAnimation(.smooth) { failed = false }
            }
        }
    }

    private func load() async {
        guard BangumiSync.covers(book) else { return }
        let isSignedIn = await BangumiClient.shared.user != nil
        guard isSignedIn || RatingSites.isOn(.bangumi) else { return }
        guard let found = try? await BangumiClient.shared.subject(book), !Task.isCancelled else { return }
        var own: Bangumi.Collection?, knows = false
        // Unknown isn't "not collected": without an answer nothing about the reader shows.
        if isSignedIn, let answer = try? await BangumiClient.shared.collection(found.id) { own = answer; knows = true }
        else if isSignedIn, await BangumiClient.shared.user != nil { knows = await isUncollected(found.id) }
        guard !Task.isCancelled else { return }
        withAnimation(.smooth) { subject = found; collection = own; signedIn = knows }
    }
    /// `try?` flattens "no answer" and "not in the collection" into one nil; this tells them apart.
    private func isUncollected(_ id: Int) async -> Bool {
        do { return try await BangumiClient.shared.collection(id) == nil } catch { return false }
    }
}

/// A book's score on Bangumi for its cover, or nil: none there, turned off in Rating Sources, or a book that is never looked up.
@MainActor enum BangumiScore {
    private static var known: [String: Double] = [:]
    static func id(_ book: ReadingCommunity.Book) -> String { "\(book.isNovel)|\(book.title)|\(book.author ?? "")" }
    static func shown(_ book: ReadingCommunity.Book) -> RatingValue? {
        RatingSites.isOn(.bangumi) ? known[id(book)].flatMap(RatingValue.bangumi) : nil
    }
    static func value(_ book: ReadingCommunity.Book) async -> RatingValue? {
        guard BangumiSync.covers(book), RatingSites.isOn(.bangumi) else { return nil }
        // A failure is tried again while the cover is on screen, past the client's rest.
        for wait in [4, 35, 0] where known[id(book)] == nil {
            do { known[id(book)] = try await BangumiClient.shared.score(book) } catch {
                guard wait > 0, (try? await Task.sleep(for: .seconds(wait))) != nil else { return nil }
            }
        }
        return shown(book)
    }
}

/// The score at a cover's lower corner, as on Discover's pictures. Asked for once the cover has stayed on screen a moment, so
/// flinging through a list asks for nothing.
private struct BangumiCoverScore: ViewModifier {
    let book: ReadingCommunity.Book
    @State private var score: RatingValue?
    #if os(tvOS)
    private static let size: CGFloat = 20, inset: CGFloat = 10
    #elseif os(macOS)
    private static let size: CGFloat = 12, inset: CGFloat = 7
    #else
    private static let size: CGFloat = 11, inset: CGFloat = 6
    #endif
    func body(content: Content) -> some View {
        let shown = score ?? BangumiScore.shown(book)
        content
            .coverOverlay(alignment: .bottomLeading) {
                if let shown { RatingBadgeRow(values: [shown], size: Self.size, onPicture: true, plate: 0.62).padding(Self.inset).transition(.opacity) }
            }
            .task(id: BangumiScore.id(book)) {
                score = BangumiScore.shown(book)
                guard score == nil, (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
                if let found = await BangumiScore.value(book), !Task.isCancelled { withAnimation(.easeOut(duration: 0.25)) { score = found } }
            }
    }
}

extension View {
    func bangumiScore(_ book: ReadingCommunity.Book) -> some View { modifier(BangumiCoverScore(book: book)) }
}

/// Settings › Bangumi. Signed out: one button that goes for the token and one field that takes it, signing in as soon as it is
/// pasted. Signed in: who it is, their numbers, and what they are reading.
struct BangumiAccountView: View {
    @State private var user: BangumiUser?
    @State private var overview: BangumiOverview?
    @State private var loaded = false
    @State private var token = ""
    @State private var working = false
    @State private var error: String?
    private static let pink = Color(red: 0.94, green: 0.57, blue: 0.6)
    private static let counted: [Bangumi.Status] = [.reading, .finished, .planned]

    var body: some View {
        page
            .task { user = await BangumiClient.shared.user; loaded = true }
            .task(id: user?.username) {
                guard user != nil else { overview = nil; return }
                let found = try? await BangumiClient.shared.overview()
                // A token Bangumi no longer takes has signed out meanwhile.
                let still = await BangumiClient.shared.user
                guard !Task.isCancelled else { return }
                withAnimation(.smooth) { overview = found; user = still }
            }
    }

    private func signOut() {
        withAnimation(.smooth) { user = nil }
        Task { await BangumiClient.shared.signOut() }
    }

    private func signIn() {
        guard !working, !token.isEmpty else { return }
        working = true; error = nil
        Task {
            do {
                let signed = try await BangumiClient.shared.signIn(token: token)
                token = ""
                withAnimation(.smooth) { user = signed }
            } catch { self.error = error.localizedDescription }
            working = false
        }
    }

    private func avatar(_ user: BangumiUser, size: CGFloat) -> some View {
        AsyncImage(url: overview?.avatar, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
            if let image = phase.image { image.resizable().scaledToFill() }
            else {
                Self.pink.overlay { Text(user.nickname.prefix(1)).font(.system(size: size * 0.42, weight: .semibold, design: .rounded)).foregroundStyle(.white) }
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var numbers: some View {
        HStack(spacing: 0) {
            ForEach(Self.counted) { status in
                VStack(spacing: 3) {
                    Text(overview?.counts[status].map { $0.formatted() } ?? "–").monospacedDigit().contentTransition(.numericText())
                        #if os(tvOS)
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        #else
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        #endif
                    Text(status.title).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private static var note: String { L10n.text("Comics and novels you read are marked as being read on Bangumi, with the last chapter you finished, and anime episodes you watch are marked as watched. Progress there never goes backward. Imported books, your own book servers and Incognito are left out.") }

    #if os(tvOS)
    private var page: some View {
        SettingsPage(title: L10n.text("Bangumi"), symbol: "books.vertical", glassCards: true) {
            if let user {
                SettingsGroup(footer: Self.note) {
                    SettingsRow(symbol: "person.crop.circle.fill", tint: .pink, title: user.nickname, subtitle: L10n.text("Signed in to Bangumi")) {
                        Button(L10n.text("Sign Out"), action: signOut).settingsButton().accessibilityIdentifier("bangumi.signOut")
                    }
                    numbers.padding(.vertical, 24)
                }
            } else if loaded {
                SettingsGroup(title: L10n.text("1. Get a Token"), footer: L10n.text("Sign in on Bangumi's page, create an access token and copy it. It works for up to a year.")) {
                    HStack(spacing: 40) {
                        if let image = QRCode.image(Bangumi.tokenPage.absoluteString) {
                            Image(image, scale: 1, label: Text(L10n.text("QR code of %@", address))).interpolation(.none).resizable().scaledToFit()
                                .padding(16).frame(width: 240, height: 240).background(.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        }
                        Text(address).font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 12)
                }
                SettingsGroup(title: L10n.text("2. Paste It Here"), footer: error ?? L10n.text("The token stays in this device's Keychain. Scores show without signing in.")) {
                    HStack(spacing: 12) {
                        SecureField(L10n.text("Access Token"), text: $token).autocorrectionDisabled().onSubmit(signIn).accessibilityIdentifier("bangumi.token")
                        Button(action: signIn) {
                            Text(L10n.text("Sign In")).opacity(working ? 0 : 1).overlay { if working { ProgressView().appControlSize(.small) } }
                        }
                        .settingsButton(prominent: true)
                        .disabled(working || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("bangumi.signIn")
                    }
                }
            }
        }
    }
    private var address: String { "next.bgm.tv/demo/access-token" }
    #else
    @Environment(\.openURL) private var openURL

    private var page: some View {
        GeometryReader { proxy in
            ScrollView {
                Group {
                    if let user { reader(user).transition(.opacity) }
                    else if loaded { welcome.frame(minHeight: proxy.size.height * 0.88).transition(.opacity) }
                }
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
        }
        .screenBackdrop()
        .navigationTitle(user == nil ? "" : L10n.text("Bangumi"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: Signed out

    private var welcome: some View {
        VStack(spacing: 0) {
            Image(RatingValue.Site.bangumi.asset).resizable().interpolation(.high).scaledToFit().frame(width: 58, height: 58)
                .frame(width: 104, height: 104)
                .background(LinearGradient(colors: [.white, Color(red: 1, green: 0.93, blue: 0.94)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .shadow(color: Self.pink.opacity(0.35), radius: 28, y: 12)
                .accessibilityHidden(true)
            Text(L10n.text("Connect to Bangumi")).font(.system(size: 28, weight: .bold)).padding(.top, 28)
                .accessibilityAddTraits(.isHeader)
            Text(L10n.text("Sync the anime you watch and the books you read, and rate your books."))
                .font(.body).foregroundStyle(.secondary).padding(.top, 8)
            Button { openURL(Bangumi.tokenPage) } label: {
                HStack(spacing: 7) {
                    Text(L10n.text("Get a Token on Bangumi"))
                    Image(systemName: "arrow.up.right").font(.footnote.weight(.bold)).opacity(0.8)
                }
                .font(.body.weight(.semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 50)
                .background(Color(red: 0.86, green: 0.36, blue: 0.45), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain).padding(.top, 34)
            .accessibilityIdentifier("bangumi.getToken")
            field.padding(.top, 12)
            Text(error ?? L10n.text("Sign in on Bangumi's page, create a token and copy it. It is kept only in this device's Keychain."))
                .font(.footnote).foregroundStyle(error == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                .padding(.top, 16)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
        .padding(.horizontal, 28).padding(.vertical, 24)
    }

    /// Empty, it offers to paste, which signs in at once; typed in, it offers to go on.
    private var field: some View {
        HStack(spacing: 8) {
            SecureField(L10n.text("Access Token"), text: $token, prompt: Text(L10n.text("Paste the token here")))
                .labelsHidden().textFieldStyle(.plain).autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .multilineTextAlignment(.leading)
                .onSubmit(signIn)
                .disabled(working)
                .accessibilityIdentifier("bangumi.token")
            Group {
                if working { ProgressView().appControlSize(.small).frame(width: 38) }
                else if token.isEmpty {
                    Button(action: paste) {
                        Text(L10n.text("Paste")).font(.subheadline.weight(.semibold)).padding(.horizontal, 15).frame(height: 38)
                            .background(.primary.opacity(0.1), in: Capsule()).contentShape(Capsule())
                    }
                    .accessibilityIdentifier("bangumi.paste")
                } else {
                    Button(action: signIn) {
                        Image(systemName: "arrow.right").font(.subheadline.weight(.bold)).foregroundStyle(.white).frame(width: 38, height: 38)
                            .background(Color(red: 0.86, green: 0.36, blue: 0.45), in: Circle()).contentShape(Circle())
                    }
                    .accessibilityLabel(L10n.text("Sign In")).accessibilityIdentifier("bangumi.signIn")
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 20).padding(.trailing, 6).frame(height: 50)
        .background(.primary.opacity(0.06), in: Capsule())
        .overlay { Capsule().strokeBorder(.primary.opacity(0.09), lineWidth: 1) }
    }

    private func paste() {
        #if os(macOS)
        let text = NSPasteboard.general.string(forType: .string)
        #else
        let text = UIPasteboard.general.string
        #endif
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        token = text
        signIn()
    }

    // MARK: Signed in

    private func reader(_ user: BangumiUser) -> some View {
        VStack(spacing: 0) {
            avatar(user, size: 92).shadow(color: Self.pink.opacity(0.3), radius: 24, y: 10)
            Text(user.nickname).font(.title2.weight(.bold)).lineLimit(1).padding(.top, 16)
            if user.username != user.nickname { Text("@" + user.username).font(.subheadline).foregroundStyle(.secondary).padding(.top, 3) }
            numbers.padding(.vertical, 18)
                .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.top, 26).padding(.horizontal, 20)
            if let watching = overview?.watching, !watching.isEmpty { shelf(watching, title: L10n.text("Watching Now"), anime: true).padding(.top, 28).transition(.opacity) }
            if let reading = overview?.reading, !reading.isEmpty { shelf(reading, title: Bangumi.Status.reading.title).padding(.top, 28).transition(.opacity) }
            Text(Self.note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 460).padding(.horizontal, 28).padding(.top, 28)
            Button(role: .destructive, action: signOut) {
                Text(L10n.text("Sign Out")).font(.body.weight(.medium)).foregroundStyle(.red).padding(.horizontal, 26).frame(height: 42)
                    .background(.primary.opacity(0.06), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain).padding(.top, 22)
            .accessibilityIdentifier("bangumi.signOut")
        }
        .frame(maxWidth: 680)
        .padding(.vertical, 28)
    }

    private func shelf(_ books: [BangumiOverview.Entry], title: String, anime: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).padding(.horizontal, 20)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(books) { book in
                        Link(destination: Bangumi.page(book.id)) {
                            VStack(alignment: .leading, spacing: 3) {
                                AsyncImage(url: book.cover, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                                    if let image = phase.image { image.resizable().scaledToFill() } else { Color.primary.opacity(0.08) }
                                }
                                .frame(width: 104, height: 146).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                Text(book.title).font(.footnote.weight(.semibold)).lineLimit(1).padding(.top, 5)
                                Text(place(book.collection, anime: anime)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(width: 104, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
            .scrollIndicators(.never)
            // Covers fade out at the edges instead of being cut.
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 20)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 20)
                }
            }
        }
    }
    private func place(_ at: Bangumi.Collection, anime: Bool) -> String {
        if anime { return at.chapter > 0 ? L10n.text("%lld episodes watched", at.chapter) : " " }
        if at.chapter > 0 { return L10n.text("Chapter %lld", at.chapter) }
        return at.volume > 0 ? L10n.text("Volume %lld", at.volume) : " "
    }
    #endif
}
