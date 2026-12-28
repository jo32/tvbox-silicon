import SwiftUI
import TVCore

// MARK: Recaps
// A web page of what the viewer watched, played and read (Recap.swift): their year, in December and January, and a
// personal recap at any time. Both start on their own profile, and the year in a tab too while festivals.json has one.
// The year's page is made and shown the first time they open it, and they choose what it shows after that; a personal
// recap leaves the device only once they make its page. Every year plays as a film; a
// personal recap does for Pro members, and is a set of printed sheets for everyone else. Apple TV, which can neither open
// nor share a web page, draws the year itself (RecapTV.swift) and has no personal recap.

@MainActor @Observable final class RecapStore {
    static let shared = RecapStore()
    private(set) var pages: [Recap.Page] = []
    private(set) var material: [Recap.Kind: Recap.Material] = [:]

    /// The year to look back on: this one in December, the last one in January.
    static func season(_ date: Date = Date(), calendar: Calendar = .current) -> Int? {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "qaRecapSeason") { return calendar.component(.year, from: date) }
        #endif
        let year = calendar.component(.year, from: date)
        return switch calendar.component(.month, from: date) { case 12: year; case 1: year - 1; default: nil }
    }

    /// The year of the website's tab, which the feed alone turns on and off.
    static var tabYear: Int { season() ?? Calendar.current.component(.year, from: Date()) }

    func page(_ kind: Recap.Kind, year: Int?) -> Recap.Page? { pages.first { $0.kind == kind && (kind == .profile || $0.year == year) } }
    func loadPages() async { if let found = try? await AccountStore.shared.recaps() { pages = found } }

    func load(_ kind: Recap.Kind, year: Int?) async {
        let logs = YearLogStore.shared
        // The app fills the log in only a while after its launch: a year opened before that was empty.
        logs.seedFromHistories()
        let years = kind == .year ? [logs.log(year ?? 0)] : logs.years.map(logs.log)
        var made = await Recap.material(years) { await RecapTitles.shared.resolve($0) }
        if let year { made.year = year }
        // What they watched on their other devices, or this one couldn't match, is on their account.
        if let id = AccountStore.shared.account?.social?.id {
            var watched: [Audience.Profile.Watched] = [], next: Int? = 0
            while let offset = next, watched.count < 200, let page = try? await Audience.history(id, offset: offset), !page.items.isEmpty {
                watched += page.items
                next = page.next
            }
            await Recap.add(watched, years: kind == .year ? year.map { $0...$0 } : nil, to: &made) { item in
                guard let work = item.title else { return nil }
                return await RecapTitles.shared.details(work.type, work.id)
            }
        }
        if kind == .profile, let id = AccountStore.shared.account?.social?.id,
           let list = try? await Audience.recommendations(id, fresh: true).items {
            for item in list.prefix(20) {
                guard let work = Audience.title(of: item.work), var title = await RecapTitles.shared.details(work.type, work.id) else { continue }
                title.note = item.note.isEmpty ? nil : item.note
                made.recommended.append(title)
            }
        }
        if material[kind] != made { material[kind] = made }
    }

    func share(_ body: Recap.Body) async throws -> Recap.Page {
        let page = try await AccountStore.shared.shareRecap(body)
        pages.removeAll { $0.id == page.id }
        pages.append(page)
        return page
    }
    func remove(_ page: Recap.Page) async throws {
        try await AccountStore.shared.removeRecap(page.id)
        pages.removeAll { $0.id == page.id }
    }

    /// Whether this device has shown a year's page.
    static func wasSeen(_ year: Int?) -> Bool { UserDefaults.standard.integer(forKey: "recapYearSeen") >= year ?? 0 }
    static func markSeen(_ year: Int?) { UserDefaults.standard.set(year ?? 0, forKey: "recapYearSeen") }

    // The person's choices, kept between visits.
    private static func key(_ kind: Recap.Kind) -> String { "recapDraft-\(kind.rawValue)" }
    static func draft(_ kind: Recap.Kind) -> Recap.Draft {
        UserDefaults.standard.data(forKey: key(kind)).flatMap { try? JSONDecoder().decode(Recap.Draft.self, from: $0) } ?? Recap.Draft()
    }
    static func keep(_ draft: Recap.Draft, _ kind: Recap.Kind) {
        if let data = try? JSONEncoder().encode(draft) { UserDefaults.standard.set(data, forKey: key(kind)) }
    }
}

/// The pages' own colours.
enum RecapInk {
    static let red = Color(red: 1, green: 0.29, blue: 0.11), sun = Color(red: 1, green: 0.78, blue: 0.18)
    static let paper = Color(red: 1, green: 0.95, blue: 0.85), ink = Color(red: 0.09, green: 0.075, blue: 0.06)
}

#if !os(tvOS)
/// A recap to open, as a sheet.
struct RecapRequest: Identifiable, Hashable {
    let kind: Recap.Kind
    var year: Int?
    var id: String { "\(kind.rawValue)\(year ?? 0)" }
}

// MARK: On the profile

/// The viewer's own profile: their year while it is in season, and their personal recap.
struct RecapCards: View {
    let name: String
    @State private var opened: RecapRequest?

    var body: some View {
        HStack(spacing: 12) {
            if let year = RecapStore.season() {
                card(RecapRequest(kind: .year, year: year), title: String(year), caption: L10n.text("Year in Review"), back: .black, front: RecapInk.red)
            }
            card(RecapRequest(kind: .profile), title: name, caption: L10n.text("My Recap"),
                 back: AccountStore.shared.isPro ? RecapInk.red : RecapInk.sun, front: AccountStore.shared.isPro ? RecapInk.paper : RecapInk.ink)
        }
        .sheet(item: $opened) { RecapEditor(request: $0) }
        .task {
            await RecapStore.shared.loadPages()
            #if DEBUG
            // QA: `-qaRecap year` or `-qaRecap profile` opens that recap's editor.
            switch UserDefaults.standard.string(forKey: "qaRecap") {
            case "year": opened = RecapRequest(kind: .year, year: RecapStore.season())
            case "profile": opened = RecapRequest(kind: .profile)
            default: break
            }
            #endif
        }
    }

    private func card(_ request: RecapRequest, title: String, caption: String, back: Color, front: Color) -> some View {
        Button { opened = request } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 54, weight: .black)).tracking(-2.5).lineLimit(1).minimumScaleFactor(0.35)
                    .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Text(caption).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right").imageScale(.small)
                }
                .font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(front)
            .padding(16)
            .frame(maxWidth: .infinity).frame(height: 138)
            .background(back)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay { if back == .black { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.14)) } }
            .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("recap.\(request.kind.rawValue)")
    }
}

// MARK: Putting one together

struct RecapEditor: View {
    let request: RecapRequest
    /// The title of the tab it is the page of (ActivityPage.swift); nil in a sheet.
    private let tab: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openRoute) private var openRoute
    @State private var draft: Recap.Draft
    @State private var working = false
    @State private var error: String?
    @State private var confirmsStop = false
    @State private var shown: Recap.Page?
    /// The first visit to a year goes straight to its page, made with the app's own choices; these controls come after it.
    @State private var first: Bool

    init(request: RecapRequest, tab: String? = nil) {
        self.request = request
        self.tab = tab
        _draft = State(initialValue: RecapStore.draft(request.kind))
        _first = State(initialValue: request.kind == .year && !RecapStore.wasSeen(request.year))
    }

    private var kind: Recap.Kind { request.kind }
    private var store: RecapStore { .shared }
    private var material: Recap.Material? { store.material[kind] }
    private var page: Recap.Page? { store.page(kind, year: request.year) }
    private var name: String { Audience.Person.me?.shownName ?? "" }
    private var film: Bool { kind == .year || AccountStore.shared.isPro }
    private var opening: String { kind == .year ? String(request.year ?? 0) : draft.title.isEmpty ? name : draft.title }
    private var heading: String { L10n.text(kind == .year ? "Year in Review" : "My Recap") }

    var body: some View {
        Group {
            if let tab {
                content.scrollContentBackground(.hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .screenBackdrop()
                    .musicPlayerInset()
                    .screenTitle(tab)
            } else {
                NavigationStack {
                    content
                        .navigationTitle(heading)
                        #if os(iOS)
                        .navigationBarTitleDisplayMode(.inline)
                        #endif
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Close")) { dismiss() }.disabled(working || shown != nil) } }
                }
                .tint(RecapInk.red)  // The profile under it tints everything white.
                .discoverSheetSize(width: 560, height: 780)
                .interactiveDismissDisabled(working)
            }
        }
        .task {
            async let pages: Void = store.loadPages()
            await store.load(kind, year: request.year)
            await pages
            // Again on the way back from signing in.
            if first, !working, shown == nil, AccountStore.shared.account != nil, let material, !Recap.body(kind, material, draft: draft).isEmpty { make(material) }
            #if DEBUG
            // QA: `-qaRecapPage <id>` shows that page of the website (`-qaWebsite`), without an account.
            if let id = UserDefaults.standard.string(forKey: "qaRecapPage") { shown = Recap.Page(id: id, kind: .year, year: request.year ?? 0, updated: 0) }
            // QA: `-qaRecapMake 1` makes the page as soon as there is something to show.
            if UserDefaults.standard.bool(forKey: "qaRecapMake"), let material { make(material) }
            #endif
        }
        .onChange(of: draft) { _, draft in RecapStore.keep(draft, kind) }
        #if os(iOS)
        .fullScreenCover(item: $shown, onDismiss: { first = false }) { page in
            RecapPageView(page: page).task {
                // Once it covers them.
                try? await Task.sleep(for: .seconds(1))
                first = false
            }
        }
        #else
        // In the window, where the controls are: the Mac has no cover over the whole screen.
        .overlay {
            if let page = shown {
                RecapPageView(page: page) { withAnimation(.easeOut(duration: 0.25)) { first = false; shown = nil } }
                    .transition(.opacity)
            }
        }
        .heroUnderToolbar(tab != nil && shown != nil, scheme: .dark)
        #endif
    }

    private var content: some View {
        Group {
            if let material, !(first && AccountStore.shared.account != nil && !Recap.body(kind, material, draft: draft).isEmpty) {
                if material.isEmpty {
                    ContentUnavailableView(L10n.text("Nothing to Show Yet"), systemImage: "sparkles.tv",
                                           description: Text(L10n.text("Watch, listen or read something, and it appears here.")))
                } else {
                    form(material)
                }
            } else {
                VStack(spacing: 14) {
                    ProgressView()
                    Text(L10n.text("Looking back…")).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func form(_ material: Recap.Material) -> some View {
        let offered = Recap.Section.allCases.filter { offers($0, material) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                RecapStage(film: film, title: opening, posters: stagePosters(material), numbers: numbers(material))
                if kind == .year, let rules = AccountStore.shared.account?.points?.rules {
                    // The sheet's stack takes no routes (as for the pickers below), so the guide offers none of its own there.
                    let guide = PointsGuideView(offersFeedback: false, offersSignIn: false)
                    let hint = pointsHint(rules.recapOpened, earned: page?.opened == 1)
                    Group { if tab != nil { RouteLink { guide } label: { hint } } else { NavigationLink { guide } label: { hint } } }
                        .buttonStyle(.plain).accessibilityIdentifier("recap.points")
                }
                if kind == .profile {
                    header("In Your Words")
                    VStack(spacing: 0) {
                        TextField(L10n.text("Opening Words"), text: limited(\.title, Recap.Draft.titleLimit), prompt: Text(name))
                            .accessibilityIdentifier("recap.title").padding(.vertical, 14)
                        Divider()
                        TextField(L10n.text("Closing Words"), text: limited(\.message, Recap.Draft.messageLimit), prompt: Text(L10n.text("Watch with me")))
                            .accessibilityIdentifier("recap.message").padding(.vertical, 14)
                    }
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 16).recapCard()
                    Text(L10n.text("The big words your recap opens and ends with.")).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
                }
                header("What It Shows")
                // What there is to choose from has a card each; the rest are plain switches, together.
                ForEach(offered.filter { $0.limit != nil }) { section in card(section, material) }
                let plain = offered.filter { $0.limit == nil }
                VStack(spacing: 0) {
                    ForEach(plain) { section in
                        if section != plain.first { Divider().padding(.leading, 54) }
                        toggle(section).padding(.vertical, 11)
                    }
                }
                .padding(.horizontal, 16).recapCard()
                if let page {
                    Button(role: .destructive) { confirmsStop = true } label: {
                        Text(L10n.text("Delete Page")).font(.subheadline.weight(.medium)).foregroundStyle(.red).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(working)
                    .confirmationDialog(L10n.text("Delete this page?"), isPresented: $confirmsStop, titleVisibility: .visible) {
                        Button(L10n.text("Delete Page"), role: .destructive) { run { try await store.remove(page) } }
                    } message: {
                        Text(L10n.text("Its link stops working for everyone within a few minutes."))
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 20)
            .frame(maxWidth: 600).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { actions(material) }
    }
    /// What sharing the year earns, or that it did; opens How Points Work.
    private func pointsHint(_ points: Int, earned: Bool) -> some View {
        HStack(spacing: 14) {
            KubaiArt(artwork: earned ? "k-badge-verified-green" : "k-share-blue", side: 36) {
                Image(systemName: earned ? "checkmark.seal.fill" : "square.and.arrow.up").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(earned ? .green : .blue).frame(width: 36, height: 36)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(earned ? L10n.text("You Got %lld Points", points) : L10n.text("Share It, Get %lld Points", points)).font(.subheadline.weight(.semibold))
                Text(L10n.text(earned ? "Someone opened the link to your Year in Review." : "The first time someone opens the link to your Year in Review. Once for each year."))
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .multilineTextAlignment(.leading)
        .padding(16).recapCard()
        .contentShape(.rect(cornerRadius: 22))
    }
    private func header(_ words: String) -> some View {
        Text(L10n.text(words)).font(.title3.bold()).padding(.horizontal, 4).padding(.top, 14).accessibilityAddTraits(.isHeader)
    }

    private func limited(_ path: WritableKeyPath<Recap.Draft, String>, _ most: Int) -> Binding<String> {
        Binding { draft[keyPath: path] } set: { draft[keyPath: path] = String($0.prefix(most)) }
    }

    // MARK: Sections

    private func offers(_ section: Recap.Section, _ material: Recap.Material) -> Bool {
        switch section {
        case .numbers: true
        case .top: !material.titles.isEmpty || !material.recommended.isEmpty
        case .wall: material.titles.count { $0.poster != nil } >= 6
        case .months: material.months.count { $0 > 0 } > 1
        case .songs: !material.songs.isEmpty
        case .books: !material.books.isEmpty
        }
    }

    private func look(_ section: Recap.Section) -> (title: String, symbol: String, tint: Color) {
        switch section {
        case .numbers: (L10n.text("Numbers"), "number", .indigo)
        case .top: (L10n.text(draft.opensWithRecommended ? "Recommended by Me" : "Most Watched"), "film.fill", .blue)
        case .wall: (L10n.text("Poster Wall"), "photo.on.rectangle", .indigo)
        case .months: (L10n.text("Month by Month"), "calendar", .orange)
        case .songs: (L10n.text("Songs"), "music.note", .pink)
        case .books: (L10n.text("Novels and Comics"), "book.fill", .orange)
        }
    }

    private func toggle(_ section: Recap.Section) -> some View {
        let look = look(section)
        return Toggle(isOn: Binding { !draft.hidden.contains(section) } set: { show in withAnimation(.snappy) { if show { draft.hidden.remove(section) } else { draft.hidden.insert(section) } } }) {
            HStack(spacing: 12) {
                SettingsIcon(symbol: look.symbol, tint: look.tint)
                Text(look.title).font(.body.weight(.semibold))
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(.switch).settingsSwitch()
        .accessibilityIdentifier("recap.show.\(section.rawValue)")
    }

    private func card(_ section: Recap.Section, _ material: Recap.Material) -> some View {
        let look = look(section)
        return VStack(alignment: .leading, spacing: 14) {
            toggle(section)
            if !draft.hidden.contains(section) {
                if section == .top, kind == .profile, !material.recommended.isEmpty, !material.titles.isEmpty {
                    Picker(L10n.text("Opens With"), selection: Binding { draft.opensWithRecommended } set: { draft.opensWithRecommended = $0; draft[picked: .top] = nil }) {
                        Text(L10n.text("Most Watched")).tag(false)
                        Text(L10n.text("Recommended by Me")).tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                let picker = RecapPicker(section: section, title: look.title, tiles: tiles(section, material), draft: $draft)
                let strip = RecapStrip(tiles: chosen(section, material), square: section == .songs)
                // A tab's stack only takes routes; the sheet has a stack of its own.
                Group { if tab != nil { RouteLink { picker } label: { strip } } else { NavigationLink { picker } label: { strip } } }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Choose") + " " + look.title)
                    .accessibilityIdentifier("recap.choose.\(section.rawValue)")
            }
        }
        .padding(16).recapCard()
    }

    private func tiles(_ section: Recap.Section, _ material: Recap.Material) -> [RecapTile] {
        switch section {
        case .top: (draft.opensWithRecommended && !material.recommended.isEmpty ? material.recommended : material.titles).map(RecapTile.init)
        case .wall: material.recent.filter { $0.poster != nil }.map(RecapTile.init)
        case .songs: material.songs.prefix(200).map(RecapTile.init)
        case .books: material.books.prefix(200).map(RecapTile.init)
        case .numbers, .months: []
        }
    }
    private func chosen(_ section: Recap.Section, _ material: Recap.Material) -> [RecapTile] {
        switch section {
        case .top, .wall: Recap.titles(section, of: material, draft: draft).map(RecapTile.init)
        case .songs: Recap.songs(of: material, draft: draft).map(RecapTile.init)
        case .books: Recap.books(of: material, draft: draft).map(RecapTile.init)
        case .numbers, .months: []
        }
    }

    // MARK: The stage

    private func stagePosters(_ material: Recap.Material) -> [URL] {
        let titles = (draft.hidden.contains(.top) ? [] : Recap.titles(.top, of: material, draft: draft)) + (draft.hidden.contains(.wall) ? [] : Recap.titles(.wall, of: material, draft: draft))
        var seen: Set<URL> = []
        return titles.compactMap(\.poster).filter { seen.insert($0).inserted }.prefix(5).map { $0 }
    }
    private func numbers(_ material: Recap.Material) -> [(Int, String)] {
        let totals = Recap.body(kind, material, draft: draft).totals
        return [("movies", "Movies"), ("shows", "Series"), ("episodes", "Episodes Watched"), ("songs", "Songs"), ("novels", "Novels"), ("comics", "Comics")]
            .compactMap { key, word in totals[key].map { ($0, L10n.text(word)) } }
    }

    // MARK: The page

    private func actions(_ material: Recap.Material) -> some View {
        let empty = Recap.body(kind, material, draft: draft).isEmpty
        return VStack(spacing: 10) {
            if let error { Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
            HStack(spacing: 10) {
                // Only the tab shows to someone signed out: a page belongs to an account.
                let signedOut = AccountStore.shared.account == nil
                Button { if signedOut { openRoute?(Route { AnyView(AccountView()) }) } else { make(material) } } label: {
                    HStack(spacing: 8) {
                        if working { ProgressView().controlSize(.small) }
                        Text(L10n.text(signedOut ? "Sign In" : page == nil ? "Create Page" : "Update and View")).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                }
                .prominentButton().controlSize(.large)
                .disabled(working || empty)
                .accessibilityIdentifier("recap.make")
                if let page {
                    ShareLink(item: page.url, subject: Text(heading)) { Label(L10n.text("Share Link"), systemImage: "square.and.arrow.up").lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).controlSize(.large).disabled(working)
                        .accessibilityIdentifier("recap.share")
                }
            }
            if page == nil {
                Text(L10n.text("Makes a web page with only what you chose here. Anyone with its link can open it."))
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: 560).frame(maxWidth: .infinity)
        #if os(macOS)
        // Not on under the sidebar, whose glass showed it as a block of another colour.
        .background(.bar, ignoresSafeAreaEdges: .bottom)
        #else
        .background(.bar)
        #endif
    }

    private func make(_ material: Recap.Material) {
        run {
            let made = try await store.share(Recap.body(kind, material, draft: draft))
            if kind == .year { RecapStore.markSeen(request.year) }
            shown = made
        }
    }
    private func run(_ work: @escaping () async throws -> Void) {
        error = nil; working = true
        Task {
            do { try await work() } catch { self.error = error.localizedDescription; first = false }
            working = false
        }
    }
}

/// A small copy of the page's first screen, following the choices under it.
private struct RecapStage: View {
    let film: Bool
    let title: String
    let posters: [URL]
    let numbers: [(Int, String)]
    private static let lean: [Double] = [-7, 4, -3, 6, -5], drop: [CGFloat] = [6, -8, 5, -6, 8]

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.system(size: 92, weight: .black)).tracking(-4).lineLimit(2).minimumScaleFactor(0.3).multilineTextAlignment(.center)
                .foregroundStyle(film ? RecapInk.red : RecapInk.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 18).padding(.top, 14)
                .contentTransition(.opacity)
            if !posters.isEmpty {
                HStack(spacing: film ? 8 : 4) {
                    ForEach(Array(posters.enumerated()), id: \.element) { index, url in
                        PosterImage(url: url).aspectRatio(2 / 3, contentMode: .fit).frame(height: 92)
                            .clipShape(RoundedRectangle(cornerRadius: film ? 7 : 0, style: .continuous))
                            .padding(film ? 0 : 3).background(film ? Color.clear : .white)
                            .rotationEffect(.degrees(film ? 0 : Self.lean[index % 5]))
                            .offset(y: film ? 0 : Self.drop[index % 5])
                            .shadow(color: .black.opacity(film ? 0 : 0.28), radius: 7, y: 5)
                    }
                }
                .padding(.bottom, 16)
            }
            if !numbers.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    ForEach(numbers.prefix(4), id: \.1) { value, word in
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(value.formatted()).font(.system(size: 21, weight: .black)).foregroundStyle(film ? .white : RecapInk.sun)
                                .contentTransition(.numericText())
                            Text(word).font(.system(size: 13)).foregroundStyle(film ? .white.opacity(0.65) : RecapInk.paper)
                        }
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, 14).padding(.vertical, 11)
                .frame(maxWidth: .infinity)
                .background(film ? Color.white.opacity(0.07) : RecapInk.ink)
            }
        }
        .frame(height: 290)
        .background(film ? Color.black : RecapInk.red)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay { if film { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.12)) } }
        .animation(.easeOut(duration: 0.25), value: posters)
        .accessibilityElement(children: .combine)
    }
}

/// One film, song or book to pick.
private struct RecapTile: Identifiable, Hashable {
    let id: String, title: String, detail: String, cover: URL?, symbol: String
    /// Whether the app picks it by itself.
    var automatic = true
    init(_ title: Recap.Title) {
        automatic = !title.partly
        id = title.id; self.title = title.name; cover = title.poster; symbol = "film"
        detail = title.note ?? (title.episodes > 0 ? L10n.text("%lld episodes", title.episodes) : "")
    }
    init(_ song: Recap.Song) { id = song.id; title = song.title; detail = song.artists; cover = song.artwork; symbol = "music.note" }
    init(_ book: Recap.Book) { id = book.id; title = book.title; detail = book.author ?? ""; cover = book.cover; symbol = "book.closed" }
}

private struct RecapCover: View {
    let tile: RecapTile
    let radius: CGFloat
    var body: some View {
        Rectangle().fill(.quaternary)
            .overlay { PosterImage(url: tile.cover, symbol: tile.symbol) }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

private extension View {
    func recapCard() -> some View { background(Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 22, style: .continuous)) }
}

/// What a section will show: four places across, the last of them the way to change it.
private struct RecapStrip: View {
    let tiles: [RecapTile]
    let square: Bool
    private static let across = 4
    var body: some View {
        let whole = tiles.count < Self.across ? tiles.count : Self.across - 1
        HStack(spacing: 10) {
            ForEach(tiles.prefix(whole)) { place(RecapCover(tile: $0, radius: 10)) }
            if tiles.count > whole {
                place(RecapCover(tile: tiles[whole], radius: 10).overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.6))
                    Group { if tiles.count > Self.across { Text("+\(tiles.count - whole)").monospacedDigit() } else { Image(systemName: "pencil") } }
                        .font(.title3.bold()).foregroundStyle(.white)
                })
            } else {
                place(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.07))
                    .overlay { Image(systemName: tiles.isEmpty ? "plus" : "pencil").font(.title3.bold()).foregroundStyle(.secondary) })
                ForEach(0 ..< max(0, Self.across - whole - 1), id: \.self) { _ in place(Color.clear) }
            }
        }
        .contentShape(.rect)
    }
    private func place(_ cover: some View) -> some View { cover.aspectRatio(square ? 1 : 2 / 3, contentMode: .fit).frame(maxWidth: .infinity) }
}

/// Every film, song or book there is; the ones tapped are shown, in that order.
private struct RecapPicker: View {
    let section: Recap.Section
    let title: String
    let tiles: [RecapTile]
    @Binding var draft: Recap.Draft

    private var limit: Int { min(section.limit ?? 0, tiles.count) }
    /// Picked by the person, or what the app would show.
    private var picks: [String] { draft[picked: section]?.filter { id in tiles.contains { $0.id == id } } ?? tiles.filter(\.automatic).prefix(limit).map(\.id) }

    var body: some View {
        let picks = picks
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 130), spacing: 12, alignment: .top)], spacing: 18) {
                ForEach(tiles) { tile in
                    let place = picks.firstIndex(of: tile.id)
                    Button { toggle(tile) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            RecapCover(tile: tile, radius: 10).aspectRatio(section == .songs ? 1 : 2 / 3, contentMode: .fit)
                                .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(RecapInk.red, lineWidth: place == nil ? 0 : 3) }
                                .overlay(alignment: .topTrailing) {
                                    if let place {
                                        Text("\(place + 1)").font(.footnote.bold()).monospacedDigit().foregroundStyle(.white)
                                            .frame(minWidth: 24, minHeight: 24).background(RecapInk.red, in: Capsule()).padding(7)
                                    }
                                }
                                .opacity(place == nil && picks.count >= limit ? 0.45 : 1)
                            Text(tile.title).font(.footnote.weight(.medium)).lineLimit(1)
                            if !tile.detail.isEmpty { Text(tile.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(place == nil && picks.count >= limit)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(place == nil ? [] : .isSelected)
                }
            }
            .padding(20)
            .animation(.easeOut(duration: 0.18), value: picks)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Text(L10n.text("%lld of %lld chosen. They appear in the order you tap them.", picks.count, limit))
                .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                .padding(.horizontal, 20).padding(.vertical, 8).frame(maxWidth: .infinity).background(.bar)
        }
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // Clears first, as starting over by hand is taking each one off.
                if picks.isEmpty { Button(L10n.text("Automatic")) { draft[picked: section] = nil } }
                else { Button(L10n.text("Clear")) { draft[picked: section] = [] } }
            }
        }
    }

    private func toggle(_ tile: RecapTile) {
        var next = picks
        if let place = next.firstIndex(of: tile.id) { next.remove(at: place) } else if next.count < limit { next.append(tile.id) }
        draft[picked: section] = next
    }
}

// MARK: Looking at it

/// The page itself, over the whole screen (on the Mac, over the page it was made on), as whoever gets the link sees it.
struct RecapPageView: View {
    let page: Recap.Page
    /// Puts it away where it isn't a cover of its own.
    var close: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var loading = true
    @State private var failure: String?
    @State private var attempt = 0
    /// The iPhone and iPad app draws a film's scenes (App/RecapFilm.swift); where it can't, the page draws them itself.
    private var drawsFilm: Bool {
        #if os(iOS)
        #if DEBUG
        // QA: `-qaRecapWeb 1` leaves them to the page.
        if UserDefaults.standard.bool(forKey: "qaRecapWeb") { return false }
        #endif
        return RecapFilmView.isAvailable
        #else
        return false
        #endif
    }

    /// Under the bars, but beside the Mac's sidebar: under it the middle of the page wasn't the middle of what shows.
    #if os(macOS)
    private static let bleeds = Edge.Set.vertical
    #else
    private static let bleeds = Edge.Set.all
    #endif

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea(edges: Self.bleeds)
            RecapWebView(address: page.freshURL, film: drawsFilm, loading: $loading, failure: $failure) { openURL($0) }
                .id(attempt).opacity(loading || failure != nil ? 0 : 1).ignoresSafeArea(edges: Self.bleeds)
            if let failure {
                ContentUnavailableView { Label(L10n.text("Couldn't open the page."), systemImage: "wifi.exclamationmark") } description: { Text(failure) } actions: {
                    Button(L10n.text("Try Again")) { self.failure = nil; loading = true; attempt += 1 }.buttonStyle(.bordered)
                }
            } else if loading {
                ProgressView().tint(.white)
            }
        }
        .environment(\.colorScheme, .dark)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 10) {
                if page.earns, let points = AccountStore.shared.account?.points?.rules.recapOpened {
                    ShareLink(item: page.url) {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.up").font(.system(size: 16, weight: .semibold))
                            Text(L10n.text("+%lld points", points)).font(.system(size: 14, weight: .semibold)).monospacedDigit()
                        }
                        .foregroundStyle(.white).padding(.horizontal, 14).frame(height: 44)
                        .background(.black.opacity(0.55), in: Capsule()).contentShape(Capsule())
                    }
                    .accessibilityLabel(L10n.text("Share It, Get %lld Points", points))
                } else {
                    ShareLink(item: page.url) { icon("square.and.arrow.up") }.accessibilityLabel(L10n.text("Share Link"))
                }
                Button { if let close { close() } else { dismiss() } } label: { icon("xmark") }.keyboardShortcut(.cancelAction).accessibilityLabel(L10n.text("Close")).accessibilityIdentifier("recap.close")
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16).padding(.top, 8)
        }
    }
    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 44, height: 44).background(.black.opacity(0.55), in: Circle()).contentShape(Circle())
    }
}
#endif
