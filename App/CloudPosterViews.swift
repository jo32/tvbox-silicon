import SwiftUI
import TVCore

/// A drive's folder or video as a poster (#880, #1465): the drive's own artwork, else the TMDB poster its name finds. One
/// that names a title opens that title's page, where its videos play with TMDB's episode names, stills and cast (#1220);
/// a folder that only sorts titles (电影, Season 1) opens as a folder, and a video nothing was found for plays.
struct CloudPosterLink<Folder: View>: View {
    let file: CloudFile
    /// The drive's source, which the title's page asks for its videos.
    let client: CatalogClient
    /// The folder holding it: a season folder's or an episode file's title is that folder's.
    var parent: String? = nil
    /// Plays a video that found no title; nil opens its page all the same.
    var play: (() -> Void)? = nil
    var localFolderID: String? = nil
    /// Goes up when the viewer matched this card by hand (Match This Title…), so it looks again.
    var matches = 0
    @ViewBuilder let folder: () -> Folder
    @Environment(Store.self) private var store
    @State private var localFrame: (LocalVideoThumbnails.Request, CGImage)?
    @State private var work: CloudPosters.Work?
    @AppStorage(MediaBadgeSetting.key) private var showsMediaBadges = true

    private var name: MediaName { Self.name(file, parent: parent) }
    /// A folder that names a title, or a video that found one.
    private var opensTitle: Bool {
        if file.isFolder { return work != nil && !MediaName(file.name, isFile: false).isSeasonOnly }
        return work != nil || play == nil
    }

    private var thumbnailRequest: LocalVideoThumbnails.Request? {
        guard !Incognito.shared.covers(.video), work?.poster == nil else { return nil }
        return LocalVideoThumbnails.Request(profileID: store.profile.id, folderID: localFolderID, file: file)
    }

    var body: some View {
        let request = thumbnailRequest
        let thumbnail = localFrame?.0 == request ? localFrame?.1 : nil
        let label = PosterCard(name: Self.caption(file), poster: file.artwork ?? work?.poster, remarks: remarks,
                               symbol: file.isFolder ? "folder.fill" : "film", badges: showsMediaBadges ? MediaTags(file.name).badges : [], localThumbnail: thumbnail)
        Group {
            if opensTitle {
                RouteLink { CloudTitlePage(file: file, poster: work?.poster, client: client) } label: { label }
            } else if file.isFolder {
                RouteLink { folder() } label: { label }
            } else {
                Button { play?() } label: { label }
            }
        }
        .cardButton()
        .accessibilityIdentifier("files.poster." + file.name)
        // Only cards on screen ask; one scrolled away before its turn gives the turn up.
        .task(id: LookUp(file: file.id, matches: matches)) { await lookUp() }
        .task(id: request) {
            localFrame = nil
            guard let request, let frame = await LocalVideoThumbnails.shared.image(for: request),
                  !Task.isCancelled, thumbnailRequest == request else { return }
            localFrame = (request, frame)
        }
    }

    private struct LookUp: Hashable { let file: String; let matches: Int }

    private var remarks: String {
        if !file.isFolder, file.size > 0 { return ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file) }
        return (work?.year ?? name.year).map(String.init) ?? ""
    }

    /// One write, once everything was asked: a lookup the card has since replaced (another file, a match made by hand)
    /// was cancelled, and leaves the poster alone.
    private func lookUp() async {
        guard name.isTitle else { return }
        let found = await foundWork()
        if !Task.isCancelled { work = found }
    }

    private func foundWork() async -> CloudPosters.Work? {
        let name = name
        // What the viewer chose, here or on the title's page, comes first, then what that page found.
        let key = CloudPosterMatch.key(file, client: client)
        let kept = await TMDBMatchStore.shared.kept(for: key)?.details
        if let choice = await TMDBMatchStore.shared.choice(for: key) {
            guard case .work(let type, let id, let season) = choice else { return nil }
            if let kept, kept.mediaType == type, kept.id == id { return CloudPosters.Work(kept) }
            return await CloudPosters.shared.work(chosen: type, id: id, season: season)
        }
        if let kept { return CloudPosters.Work(kept) }
        if case .some(let kept) = await CloudPosters.shared.kept(name) { return kept }
        // An Emby or Jellyfin server's items come with their own artwork.
        guard file.artwork == nil else { return nil }
        return await CloudPosters.shared.work(for: name)
    }

    /// The name looked up: a season folder's or an episode file's is the title of the folder holding it.
    static func name(_ file: CloudFile, parent: String?) -> MediaName {
        var name = MediaName(file.name, isFile: !file.isFolder)
        guard name.title.isEmpty, !name.isCategory, name.isSeries, let parent else { return name }
        let above = MediaName(parent, isFile: false)
        guard above.isTitle else { return name }
        name.title = above.title
        name.year = name.year ?? above.year
        name.season = name.season ?? above.season
        return name
    }

    /// By the title its name gives: "The Silent Storm · Season 1" for The.Silent.Storm.2026.S01.2160p, 消失的她 for
    /// [电影天堂www.dytt89.com]消失的她-2023_HD国语中字.mp4.
    static func caption(_ file: CloudFile) -> String {
        let name = MediaName(file.name, isFile: !file.isFolder)
        // A film's file by its title; an episode's by its name, which tells it from the others.
        guard file.isFolder || name.episode == nil else { return (file.name as NSString).deletingPathExtension }
        guard name.isTitle else { return file.isFolder ? file.name : (file.name as NSString).deletingPathExtension }
        return [name.title, name.season.map { L10n.text("Season %@", String($0)) }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A drive's folder or video to match by hand (#6232): a folder nothing was found for opens as a folder, so it never
/// reached the title page, where a match is corrected.
struct CloudPosterMatch: Identifiable {
    let file: CloudFile
    /// The key the title's page and its card keep the choice by.
    let key: String
    let title: String
    let season: Int?
    var id: String { key }

    static func key(_ file: CloudFile, client: CatalogClient) -> String {
        TMDBMatchStore.key(source: client.site.key, video: CloudFilesSource.titleVideo(file).id)
    }

    /// Nil for what isn't a title of its own: a folder that sorts others (电影), a season's folder, an episode's file, or
    /// what comes with its server's artwork.
    @MainActor init?(_ file: CloudFile, client: CatalogClient) {
        let name = MediaName(file.name, isFile: !file.isFolder)
        guard TMDBLookup.applies(to: client.site), file.artwork == nil, name.isTitle, !name.isSeasonOnly,
              file.isFolder || name.episode == nil else { return nil }
        self.file = file
        key = Self.key(file, client: client)
        title = name.title
        season = name.season
    }
}

/// The title page's picker, for a card: ready once it knows what was chosen before. On Apple TV it is
/// the poster page the title page uses there (#6232).
struct CloudPosterMatchSheet: View {
    let match: CloudPosterMatch
    let didChoose: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var lookup = TMDBLookup()
    @State private var prepared = false

    var body: some View {
        if prepared {
            #if os(tvOS)
            TMDBTVPicker(lookup: lookup, title: match.title, didChoose: didChoose)
            #else
            TMDBPicker(lookup: lookup, title: match.title, didChoose: didChoose)
            #endif
        } else {
            NavigationStack {
                VStack(spacing: 20) {
                    ProgressView()
                    #if os(tvOS)
                    Button(L10n.text("Cancel")) { dismiss() }.controlButton()
                    #endif
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #if !os(tvOS)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } } }
                #endif
            }
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 520)
            #endif
            .task {
                lookup.namedSeason = match.season
                _ = await lookup.prepare(key: match.key)
                if !Task.isCancelled { prepared = true }
            }
        }
    }
}

/// Which Cloud Files folders show their contents as posters: the viewer's choice for each, and for a folder never chosen,
/// the one it was opened from.
enum CloudFilesLayout {
    static let key = "cloudFilesPosterFolders"
    private static let limit = 400

    static func posters(_ drive: CloudFilesDrive, folder: String, defaults: UserDefaults = .standard) -> Bool? {
        (defaults.dictionary(forKey: key) as? [String: Bool])?[drive.key + "|" + folder]
    }

    static func set(_ posters: Bool, _ drive: CloudFilesDrive, folder: String, defaults: UserDefaults = .standard) {
        var choices = defaults.dictionary(forKey: key) as? [String: Bool] ?? [:]
        choices[drive.key + "|" + folder] = posters
        if choices.count > limit { for extra in choices.keys.prefix(choices.count - limit) where extra != drive.key + "|" + folder { choices[extra] = nil } }
        defaults.set(choices, forKey: key)
    }
}

// MARK: Emby and Jellyfin libraries (#7237, #6322, #5154, #3448)

/// An Emby or Jellyfin server's home, as the server's own apps open: its libraries as tiles with their pictures, and the
/// server's own search over all of them, on Apple TV too (#6797). A film or series library opens as a poster wall
/// (`MediaLibraryView`); another kind (home videos, mixed folders) as its folders, as before.
struct MediaServerHome: View {
    @State var server: AListServer
    @State private var libraries: [MediaLibrary]?
    @State private var failure: Error?
    @State private var query = ""
    /// The server being edited from the failure screen, as a folder's failure offers (#3426).
    @State private var editing: AListServer?
    #if DEBUG
    @Environment(\.openRoute) private var openRoute
    #endif

    /// Libraries' pictures are wide, as the servers make them.
    static let tileShape = 16.0 / 9.0

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        Group {
            if !term.isEmpty {
                MediaTitleWall(server: server, library: nil, term: term)
            } else if let libraries, !libraries.isEmpty {
                ScrollView {
                    LazyVGrid(columns: Layout.coverColumns(Self.tileShape), spacing: Layout.gridRowSpacing) {
                        ForEach(libraries) { MediaLibraryLink(server: server, library: $0) }
                    }
                    .levelsPosterTitles()
                    .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
                    .padding(.horizontal, Layout.gutter).padding(.vertical, 16)
                }
                #if os(iOS)
                .refreshable { await load() }
                #endif
            } else if let failure {
                EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Couldn't Open This Folder"), message: failure.localizedDescription,
                             fills: true) {
                    Button(L10n.text("Retry")) { Task { await load() } }.controlButton(prominent: true)
                    Button(L10n.text("Edit Server")) { editing = server }.controlButton()
                }
            } else if libraries != nil {
                // A button all the same: on Apple TV a page with nothing to focus can't be left with the remote.
                EmptyResults(symbol: "film", title: L10n.text("No Libraries"), message: L10n.text("This account sees no libraries on the server."),
                             action: L10n.text("Retry"), fills: true) { Task { await load() } }
            } else {
                ProgressView().appControlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
                    #if os(tvOS)
                    .focusable()
                    #endif
            }
        }
        .screenBackdrop()
        .screenTitle(server.name)
        .browseSearchable(text: $query, prompt: L10n.text("Search %@", server.name))
        .task { if libraries == nil { await load() } }
        .filesModal(item: $editing) { edited in
            AListServerForm(server: edited, saved: {
                // The saved server carries what the form changed: list with it, not with this page's copy.
                if case .alist(let saved) = CloudFiles.drives().first(where: { $0.id == CloudFilesDrive.alist(server).id }) { server = saved }
                Task { await load() }
            })
        }
    }

    private func load() async {
        do {
            libraries = try await Emby.shared.mediaLibraries(server)
            failure = nil
            #if DEBUG
            // `-qaLibrarySearch <text>` searches the server, which Apple TV's keyboard can't be typed into from a test;
            // `-qaOpenLibrary <name>` opens that library's wall.
            let defaults = UserDefaults.standard
            if let text = defaults.string(forKey: "qaLibrarySearch"), query.isEmpty { query = text }
            if let name = defaults.string(forKey: "qaOpenLibrary"), let library = libraries?.first(where: { $0.name == name }) {
                let server = server
                openRoute?(Route { AnyView(MediaLibraryView(server: server, library: library)) })
            }
            #endif
        } catch {
            guard !(error is CancellationError) else { return }
            Diagnostics.shared.failure("files", "emby libraries", error)
            if libraries == nil { failure = error }
        }
    }
}

/// A library's tile: its picture and name.
private struct MediaLibraryLink: View {
    let server: AListServer
    let library: MediaLibrary
    var body: some View {
        let label = PosterCard(name: library.name, poster: library.artwork, symbol: Self.symbol(library.kind), shape: MediaServerHome.tileShape)
        Group {
            if library.listsTitles {
                RouteLink { MediaLibraryView(server: server, library: library) } label: { label }
            } else {
                RouteLink { CloudFolderView(drive: .alist(server), folder: library.id, name: library.name) } label: { label }
            }
        }
        .cardButton()
        .accessibilityIdentifier("files.library." + library.name)
    }

    /// Shown while the library has no picture.
    static func symbol(_ kind: String) -> String {
        switch kind {
        case "movies": "film"
        case "tvshows": "tv"
        case "musicvideos": "music.note.tv"
        case "homevideos": "video"
        default: "folder"
        }
    }
}

/// A film or series library as a poster wall (#7237, #6322, #5154, #3448), a page at a time, in the order the viewer picks:
/// name, date added, the latest episode's date (series), release date, year or rating, either way (#7118, #6014, #2336,
/// #4303). Each library keeps its order. A title opens the app's own title page, where it plays.
struct MediaLibraryView: View {
    let server: AListServer
    let library: MediaLibrary
    @State private var order: MediaLibraryOrder
    #if !os(tvOS)
    /// The server's search, in this library.
    @State private var query = ""
    #endif

    init(server: AListServer, library: MediaLibrary) {
        self.server = server; self.library = library
        _order = State(initialValue: MediaLibraryOrders.order(server: server.id, library: library.id))
    }

    var body: some View {
        #if os(tvOS)
        // Menus as chips above the wall, as Discover's filters are: the remote moves up to them from the first row.
        MediaTitleWall(server: server, library: library, order: order) {
            HStack(spacing: 24) {
                chip(L10n.text("Sort By"), value: sortChoice, options: library.sorts.map { ($0, L10n.text($0.title)) })
                chip(L10n.text("Order"), value: ascendingChoice, options: [(true, L10n.text("Ascending")), (false, L10n.text("Descending"))])
            }
            .focusSection()
        }
        .screenBackdrop()
        .screenTitle(library.name)
        #else
        MediaTitleWall(server: server, library: library, term: query, order: order)
            .screenBackdrop()
            .screenTitle(library.name)
            .catalogSearchable(text: $query, prompt: L10n.text("Search %@", library.name))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker(L10n.text("Sort By"), selection: sortChoice) {
                            ForEach(library.sorts, id: \.self) { Text(L10n.text($0.title)).tag($0) }
                        }
                        Picker(L10n.text("Order"), selection: ascendingChoice) {
                            Text(L10n.text("Ascending")).tag(true)
                            Text(L10n.text("Descending")).tag(false)
                        }
                    } label: {
                        Label(L10n.text("Sort By"), toolbarIcon: "arrow.up.arrow.down")
                    }
                    .accessibilityIdentifier("files.library.sort")
                }
            }
        #endif
    }

    /// Picking another sort starts it the way it reads best: names from A, the others newest or highest first.
    private var sortChoice: Binding<MediaLibrarySort> {
        Binding(get: { order.sort }, set: { sort in
            guard sort != order.sort else { return }
            pick(MediaLibraryOrder(sort: sort, ascending: sort.ascendsFirst))
        })
    }

    private var ascendingChoice: Binding<Bool> {
        Binding(get: { order.ascending }, set: { pick(MediaLibraryOrder(sort: order.sort, ascending: $0)) })
    }

    private func pick(_ choice: MediaLibraryOrder) {
        guard choice != order else { return }
        order = choice
        MediaLibraryOrders.set(choice, server: server.id, library: library.id)
    }

    #if os(tvOS)
    /// A choice as a chip that opens its menu, as Discover's are.
    private func chip<Value: Hashable>(_ title: String, value: Binding<Value>, options: [(Value, String)]) -> some View {
        Menu {
            Picker(title, selection: value) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }
        } label: {
            let shown = options.first { $0.0 == value.wrappedValue }?.1 ?? ""
            Text(TMDBMatch.language.hasPrefix("zh") ? "\(title)：\(shown)" : "\(title): \(shown)")
        }
        .menuStyle(.button)
        .buttonStyle(DiscoverTVChipStyle(active: false))
    }
    #endif
}

/// An Emby or Jellyfin server's titles as posters, a page at a time as the wall scrolls: a library's in its order, or what
/// the server's search finds. Posters load at the wall's size from the server (`Emby.wallPosterHeight`) through the poster
/// loader, whose memory keeps a bounded few, so a library of thousands scrolls without holding them all.
private struct MediaTitleWall<Header: View>: View {
    @Environment(Store.self) private var store
    #if os(tvOS)
    @Environment(\.dismiss) private var dismiss
    #endif
    let server: AListServer
    let library: MediaLibrary?
    var term = ""
    var order = MediaLibraryOrder.standard
    @ViewBuilder var header: Header
    @State private var titles: [MediaLibraryTitle] = []
    @State private var total = 0
    @State private var loading = false
    @State private var failure: Error?
    /// The request the wall on screen is for. `.task` runs again when the page comes back from a title: the same request
    /// keeps its wall and where it was scrolled to.
    @State private var shown: Request?
    @State private var generation = 0

    struct Request: Hashable {
        var term: String
        var order: MediaLibraryOrder
    }

    private var request: Request { Request(term: term.trimmingCharacters(in: .whitespacesAndNewlines), order: order) }

    var body: some View {
        let drive = CloudFilesDrive.alist(server)
        let client = CloudFilesSource.client(drive, origin: store.subscription?.origin ?? URL(string: "\(CloudFiles.scheme)://\(drive.key)")!)
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                header
                if titles.isEmpty, let failure {
                    EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Couldn't Load Results"), message: failure.localizedDescription,
                                 action: L10n.text("Try Again")) { Task { await load(reset: true) } }
                } else if titles.isEmpty, shown == request, !loading {
                    if request.term.isEmpty {
                        EmptyResults(symbol: "film", title: L10n.text("No Videos"))
                    } else {
                        EmptyResults.search(request.term)
                    }
                } else if titles.isEmpty {
                    PosterSkeletonGrid().loadingFocus { dismissPage() }
                }
                LazyVGrid(columns: Layout.posterColumns, spacing: Layout.gridRowSpacing) {
                    ForEach(titles) { title in
                        RouteLink { VideoDetailView(video: CloudFilesSource.titleVideo(title.file), client: client) } label: {
                            PosterCard(name: title.name, poster: title.file.artwork, remarks: remarks(title), symbol: title.file.isFolder ? "tv" : "film")
                        }
                        .cardButton()
                        .accessibilityIdentifier("files.title." + title.name)
                        // The last poster coming on screen appends the next page.
                        .onAppear { if title.id == titles.last?.id { Task { await load(reset: false) } } }
                    }
                }
                .levelsPosterTitles()
                if !titles.isEmpty, let failure {
                    VStack(spacing: 12) {
                        Text(failure.localizedDescription).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button(L10n.text("Try Again")) { self.failure = nil; Task { await load(reset: false) } }.controlButton()
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
                    .tvFocusSection()
                } else if !titles.isEmpty, loading {
                    ProgressView().appControlSize(.large).frame(maxWidth: .infinity).padding(.vertical, 24)
                }
            }
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
            .padding(.horizontal, Layout.gutter).padding(.vertical, 16)
        }
        .task(id: request) { await reload() }
    }

    /// The year under a poster; its rating when the wall is ordered by rating.
    private func remarks(_ title: MediaLibraryTitle) -> String {
        if order.sort == .rating, let rating = title.rating { return String(format: "%.1f", rating) }
        return title.year.map(String.init) ?? ""
    }

    private func dismissPage() {
        #if os(tvOS)
        dismiss()
        #endif
    }

    private func reload() async {
        guard shown != request else { return }
        // A search asks once typing pauses, not at every letter.
        if !request.term.isEmpty {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
        }
        await load(reset: true)
    }

    private func load(reset: Bool) async {
        let request = request
        if reset {
            generation &+= 1
            titles = []; total = 0; failure = nil; shown = request
        } else {
            guard !loading, failure == nil, shown == request, titles.count < total else { return }
        }
        let token = generation
        loading = true
        defer { if token == generation { loading = false } }
        do {
            let page = try await Emby.shared.titles(server, library: library, term: request.term, order: request.order, start: titles.count)
            guard token == generation else { return }
            var seen = Set(titles.map(\.id))
            titles += page.titles.filter { seen.insert($0.id).inserted }
            // A page that brings nothing new ends the wall, whatever count the server gave.
            total = page.titles.isEmpty ? titles.count : max(page.total, titles.count)
        } catch {
            guard token == generation else { return }
            // Left before the first page came: ask again when the page is back.
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                if titles.isEmpty { shown = nil }
                return
            }
            Diagnostics.shared.failure("files", "emby titles", error)
            failure = error
        }
    }
}

extension MediaTitleWall where Header == EmptyView {
    init(server: AListServer, library: MediaLibrary?, term: String = "", order: MediaLibraryOrder = .standard) {
        self.init(server: server, library: library, term: term, order: order) { EmptyView() }
    }
}

/// The page of a title a drive's file or folder names. A folder of comics or books can carry a show's name (火凤燎原) and
/// has nothing to play: it opens as the folder it is, where they read (#10446).
private struct CloudTitlePage: View {
    let file: CloudFile
    let poster: URL?
    let client: CatalogClient
    @State private var opensFolder = false

    var body: some View {
        if opensFolder, let drive = CloudFilesSource.drive(of: client.site) {
            CloudFolderView(drive: drive, folder: file.id, name: file.name, inheritsPosters: true)
        } else {
            VideoDetailView(video: CloudFilesSource.titleVideo(file, poster: poster), client: client, onDetailFailed: file.isFolder ? { lookInside() } : nil)
        }
    }

    /// Only when the folder lists and holds something to read: a drive that doesn't answer keeps the page's error and Retry.
    private func lookInside() {
        guard let drive = CloudFilesSource.drive(of: client.site) else { return }
        Task {
            guard let files = try? await CloudFiles.list(drive, folder: file.id),
                  files.contains(where: { $0.isFolder || $0.isComicArchive || $0.isBook || $0.kind == .image }) else { return }
            opensFolder = true
        }
    }
}
