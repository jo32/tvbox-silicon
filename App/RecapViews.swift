#if !os(tvOS)
import SwiftUI
import TVCore
import WebKit

// MARK: Recaps
// A web page of what the viewer watched, played and read (Recap.swift): their year, in December and January, and a
// personal recap at any time. Both start on their own profile. They choose what it shows, and nothing leaves the device
// until they make the page. Every year plays as a film; a personal recap does for Pro members, and is a set of printed
// sheets for everyone else. Not on Apple TV, which can neither open nor share a web page.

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

    func page(_ kind: Recap.Kind, year: Int?) -> Recap.Page? { pages.first { $0.kind == kind && (kind == .profile || $0.year == year) } }
    func loadPages() async { if let found = try? await AccountStore.shared.recaps() { pages = found } }

    func load(_ kind: Recap.Kind, year: Int?) async {
        let logs = YearLogStore.shared
        let years = kind == .year ? [logs.log(year ?? 0)] : logs.years.map(logs.log)
        var made = await Recap.material(years) { await RecapTitles.shared.resolve($0) }
        if let year { made.year = year }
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
private enum RecapInk {
    static let red = Color(red: 1, green: 0.29, blue: 0.11), sun = Color(red: 1, green: 0.78, blue: 0.18)
    static let paper = Color(red: 1, green: 0.95, blue: 0.85), ink = Color(red: 0.09, green: 0.075, blue: 0.06)
}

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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var draft: Recap.Draft
    @State private var working = false
    @State private var error: String?
    @State private var confirmsStop = false
    @State private var shown: Recap.Page?

    init(request: RecapRequest) {
        self.request = request
        _draft = State(initialValue: RecapStore.draft(request.kind))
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
        NavigationStack {
            Group {
                if let material {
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
            .navigationTitle(heading)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Close")) { dismiss() }.disabled(working) } }
        }
        .tint(RecapInk.red)  // The profile under it tints everything white.
        .discoverSheetSize(width: 560, height: 780)
        .interactiveDismissDisabled(working)
        .task {
            await store.load(kind, year: request.year)
            #if DEBUG
            // QA: `-qaRecapMake 1` makes the page as soon as there is something to show.
            if UserDefaults.standard.bool(forKey: "qaRecapMake"), let material { make(material) }
            #endif
        }
        .task { await store.loadPages() }
        .onChange(of: draft) { _, draft in RecapStore.keep(draft, kind) }
        #if os(iOS)
        .fullScreenCover(item: $shown) { RecapPageView(page: $0) }
        #endif
    }

    private func form(_ material: Recap.Material) -> some View {
        Form {
            Section {
                RecapStage(film: film, title: opening, posters: stagePosters(material), numbers: numbers(material))
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            if kind == .profile {
                Section {
                    TextField(L10n.text("Opening Words"), text: limited(\.title, Recap.Draft.titleLimit), prompt: Text(name))
                        .accessibilityIdentifier("recap.title")
                    TextField(L10n.text("Closing Words"), text: limited(\.message, Recap.Draft.messageLimit), prompt: Text(L10n.text("Watch with me")))
                        .accessibilityIdentifier("recap.message")
                } header: {
                    Text(L10n.text("In Your Words"))
                } footer: {
                    Text(L10n.text("The big words your recap opens and ends with."))
                }
            }
            Section {
                ForEach(Recap.Section.allCases.filter { offers($0, material) }) { section in row(section, material) }
            } header: {
                Text(L10n.text("What It Shows"))
            }
            if let page {
                Section {
                    Button(L10n.text("Delete Page"), role: .destructive) { confirmsStop = true }
                        .disabled(working)
                        .confirmationDialog(L10n.text("Delete this page?"), isPresented: $confirmsStop, titleVisibility: .visible) {
                            Button(L10n.text("Delete Page"), role: .destructive) { run { try await store.remove(page) } }
                        } message: {
                            Text(L10n.text("Its link stops working for everyone within a few minutes."))
                        }
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) { actions(material) }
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

    @ViewBuilder private func row(_ section: Recap.Section, _ material: Recap.Material) -> some View {
        let look = look(section), on = !draft.hidden.contains(section)
        Toggle(isOn: Binding { on } set: { show in withAnimation { if show { draft.hidden.remove(section) } else { draft.hidden.insert(section) } } }) {
            Label { Text(look.title) } icon: { SettingsIcon(symbol: look.symbol, tint: look.tint) }
        }
        .accessibilityIdentifier("recap.show.\(section.rawValue)")
        if on, section == .top, kind == .profile, !material.recommended.isEmpty, !material.titles.isEmpty {
            Picker(L10n.text("Opens With"), selection: Binding { draft.opensWithRecommended } set: { draft.opensWithRecommended = $0; draft[picked: .top] = nil }) {
                Text(L10n.text("Most Watched")).tag(false)
                Text(L10n.text("Recommended by Me")).tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
        }
        if on, section.limit != nil {
            NavigationLink { RecapPicker(section: section, title: look.title, tiles: tiles(section, material), draft: $draft) } label: {
                RecapStrip(tiles: chosen(section, material), square: section == .songs)
            }
            .accessibilityLabel(L10n.text("Choose") + " " + look.title)
            .accessibilityIdentifier("recap.choose.\(section.rawValue)")
        }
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
                Button { make(material) } label: {
                    HStack(spacing: 8) {
                        if working { ProgressView().controlSize(.small) }
                        Text(L10n.text(page == nil ? "Create Page" : "Update and View")).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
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
        .background(.bar)
    }

    private func make(_ material: Recap.Material) {
        run {
            let made = try await store.share(Recap.body(kind, material, draft: draft))
            #if os(iOS)
            shown = made
            #else
            openURL(made.freshURL)
            #endif
        }
    }
    private func run(_ work: @escaping () async throws -> Void) {
        error = nil; working = true
        Task {
            do { try await work() } catch { self.error = error.localizedDescription }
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
    init(_ title: Recap.Title) {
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

/// What a section will show, as a row of small covers.
private struct RecapStrip: View {
    let tiles: [RecapTile]
    let square: Bool
    var body: some View {
        HStack(spacing: 6) {
            ForEach(tiles.prefix(tiles.count > 5 ? 4 : 5)) { RecapCover(tile: $0, radius: 6).frame(width: 36, height: square ? 36 : 54) }
            if tiles.count > 5 { Text("+\(tiles.count - 4)").font(.subheadline.weight(.medium)).foregroundStyle(.secondary).monospacedDigit().padding(.leading, 4) }
            if tiles.isEmpty { Text(L10n.text("None Chosen")).foregroundStyle(.secondary) }
            Spacer(minLength: 8)
            Text(L10n.text("Choose")).foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
        .padding(.vertical, 2)
    }
}

/// Every film, song or book there is; the ones tapped are shown, in that order.
private struct RecapPicker: View {
    let section: Recap.Section
    let title: String
    let tiles: [RecapTile]
    @Binding var draft: Recap.Draft

    private var limit: Int { section.limit ?? 0 }
    /// Picked by the person, or what the app would show.
    private var picks: [String] { draft[picked: section]?.filter { id in tiles.contains { $0.id == id } } ?? tiles.prefix(limit).map(\.id) }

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

#if os(iOS)
/// The page itself, over the whole screen, as whoever gets the link sees it.
struct RecapPageView: View {
    let page: Recap.Page
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var loading = true
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RecapWebView(address: page.freshURL, loading: $loading, failure: $failure) { openURL($0) }
                .id(attempt).opacity(loading || failure != nil ? 0 : 1).ignoresSafeArea()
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
                ShareLink(item: page.url) { icon("square.and.arrow.up") }.accessibilityLabel(L10n.text("Share Link"))
                Button { dismiss() } label: { icon("xmark") }.accessibilityLabel(L10n.text("Close")).accessibilityIdentifier("recap.close")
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

private struct RecapWebView: UIViewRepresentable {
    let address: URL
    @Binding var loading: Bool
    @Binding var failure: String?
    let open: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // The page leaves out its own bar and its invitation to get the app where it finds this.
        configuration.userContentController.addUserScript(WKUserScript(source: "window.yingxia = Object.freeze({});", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.isOpaque = false
        view.backgroundColor = .black
        #if DEBUG
        view.isInspectable = true
        #endif
        view.load(URLRequest(url: address))
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) { context.coordinator.parent = self }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { view.stopLoading() }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: RecapWebView
        init(_ parent: RecapWebView) { self.parent = parent }

        /// Titles on the page link to TMDB; those open in the browser, and the recap stays.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard action.targetFrame?.isMainFrame != false, let url = action.request.url, action.targetFrame == nil || url.host() != parent.address.host() else { return decisionHandler(.allow) }
            if url.scheme == "https", action.navigationType == .linkActivated { parent.open(url) }
            decisionHandler(.cancel)
        }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { parent.loading = false }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            parent.loading = false
            parent.failure = error.localizedDescription
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
    }
}
#endif
#endif
