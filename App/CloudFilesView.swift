import SwiftUI
import TVCore

/// Cloud Files: the Quark, UC, 115 and Baidu Netdisk drives signed in under Cloud Drive Accounts and the saved AList
/// servers, WebDAV shares, Emby or Jellyfin servers, and the 极影视 media server on ZSpace NAS devices. Open folders
/// and play their videos; the rest of the folder plays after the one chosen.
struct CloudFilesView: View {
    @State private var drives: [CloudFilesDrive] = []
    /// The server being added (a blank one) or edited.
    @State private var editing: AListServer?
    @State private var removing: AListServer?
    @State private var error: String?

    private var signedIn: [CloudFilesDrive] { drives.filter { $0.isAccount } }
    private var servers: [AListServer] { drives.compactMap { if case .alist(let server) = $0 { server } else { nil } } }
    /// Emby, Jellyfin, Plex and fnOS libraries get a section of their own, apart from the file servers (#3934).
    private var mediaServers: [AListServer] { servers.filter(\.isMediaLibrary) }
    private var fileServers: [AListServer] { servers.filter { !$0.isMediaLibrary } }

    var body: some View {
        CloudFilesGuard { filesPage }
    }

    private var filesPage: some View {
        FilesList {
            FilesSection(title: L10n.text("Cloud Drives"),
                         footer: signedIn.count < 4 ? L10n.text("Sign in to Quark, UC, 115 or Baidu Netdisk under Cloud Drive Accounts to browse their files here.") : nil) {
                ForEach(signedIn) { drive in
                    FolderLink(drive: drive, folder: drive.root, name: drive.name) {
                        FileRowLabel(symbol: drive.symbol, tint: drive.tint, title: drive.name, chevron: true)
                    }
                }
                if signedIn.count < 4 {
                    RouteLink { CloudDriveView() } label: {
                        FileRowLabel(symbol: "person.crop.circle.badge.plus", tint: .gray, title: L10n.text("Cloud Drive Accounts"), chevron: true)
                    }
                    .glassRow()
                }
            }
            if !mediaServers.isEmpty {
                FilesSection(title: L10n.text("Media Servers"), footer: nil) {
                    ForEach(mediaServers) { serverRow($0) }
                }
            }
            // With the media servers in their own section, this one is named for what is left in it; the footer still
            // says Emby, Jellyfin, Plex and 极影视 are added here.
            FilesSection(title: mediaServers.isEmpty ? "AList · WebDAV · SMB · Emby · Plex" : "AList · WebDAV · SMB",
                         footer: L10n.text("Add an AList or OpenList server, a NAS's WebDAV or SMB share, an Emby, Jellyfin or Plex server, or an fnOS NAS's media library, by the address you open it at. Pasting an AList address, or a TVBox AList configuration, in Add Subscription adds servers too.")) {
                ForEach(fileServers) { serverRow($0) }
                Button { editing = AListServer(name: "", address: "") } label: {
                    FileRowLabel(symbol: "plus", tint: .green, title: L10n.text("Add Server"))
                }
                .glassRow()
                .accessibilityIdentifier("files.addServer")
            }
            FilesSection(title: nil, footer: L10n.text("Asks for the app passcode before showing Cloud Files and your drives' pages in Sources. Watch Now, search, favorites, history, comics and music can still show files from a drive.")) {
                let on = AppLock.shared.settings.isCloudFilesLocked, title = L10n.text("Require Passcode for Cloud Files")
                #if os(tvOS)
                Button { Task { await AppLock.shared.setCloudFilesLock(!on) } } label: {
                    FileRowLabel(symbol: "lock.fill", tint: .indigo, title: title, subtitle: L10n.text(on ? "On" : "Off"))
                }
                .glassRow()
                .accessibilityIdentifier("files.requirePasscode")
                #else
                Toggle(isOn: Binding(get: { on }, set: { value in Task { await AppLock.shared.setCloudFilesLock(value) } })) {
                    FileRowLabel(symbol: "lock.fill", tint: .indigo, title: title)
                }
                .toggleStyle(.switch).settingsSwitch()
                #if os(macOS)
                .padding(.trailing, 10)
                #endif
                .accessibilityIdentifier("files.requirePasscode")
                #endif
            }
            if let error { StatusNotice(text: error) }
        }
        .screenBackdrop()
        .tabTitle(L10n.text("Cloud Files"))
        .onAppear(perform: reload)
        .filesModal(item: $editing) { AListServerForm(server: $0, saved: reload) }
    }

    private func reload() { drives = CloudFiles.drives() }

    private func serverRow(_ server: AListServer) -> some View {
        FolderLink(drive: .alist(server), folder: server.root, name: server.name) {
            FileRowLabel(symbol: CloudFilesDrive.alist(server).symbol, tint: .teal, title: server.name,
                         subtitle: server.address + (server.root == "/" ? "" : server.root), chevron: true)
        }
        .contextMenu {
            Button(L10n.text("Edit Server"), menuIcon: "pencil") { editing = server }
            Button(L10n.text("Remove Server"), menuIcon: "trash", role: .destructive) { removing = server }
        }
        #if os(iOS)
        .swipeActions {
            Button(L10n.text("Remove Server"), systemImage: "trash", role: .destructive) { removing = server }
            Button(L10n.text("Edit Server"), systemImage: "pencil") { editing = server }
        }
        #endif
        // On the row, not the page, so the iPad's popover points at the server being removed (#7236).
        .confirmationDialog(L10n.text("Remove %@ from Cloud Files?", server.name),
                            isPresented: Binding(get: { removing == server }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button(L10n.text("Remove Server"), role: .destructive) {
                do { try AListServers.remove(server.id) } catch { self.error = error.localizedDescription }
                removing = nil
                reload()
            }
        }
    }
}

/// A page of a drive's files, behind the passcode while Require Passcode for Cloud Files is on (#2442).
struct CloudFilesGuard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        if AppLock.shared.hidesCloudFiles {
            FilesMessage(symbol: "lock.fill", title: L10n.text("Cloud Files Is Locked"),
                         message: L10n.text("Enter the app passcode to browse your cloud drives.")) {
                Button(L10n.text("Unlock")) { Task { await AppLock.shared.unlockCloudFiles() } }
                    .controlButton(prominent: true)
                    .accessibilityIdentifier("files.unlock")
            }
            .screenBackdrop()
            .tabTitle(L10n.text("Cloud Files"))
        } else {
            content()
        }
    }
}

/// One folder of a drive: its folders, then its files. Videos and songs play; the others are listed
/// so the folder reads as it does on the drive.
struct CloudFolderView: View {
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    #if os(tvOS)
    @Environment(\.dismiss) private var dismiss
    #endif
    let drive: CloudFilesDrive
    let folder: String
    let name: String
    /// The show's name when this folder is only a season ("Season 1", "第一季"), so its episode files still find posters.
    var parentTitle: String? = nil
    /// Opened from a poster layout: shows posters too, until the viewer picks the list here (#880).
    var inheritsPosters = false
    @State private var files: [CloudFile]?
    /// When this folder last listed successfully, so a page left open overnight refreshes itself (#6592).
    @State private var loadedAt: Date?
    @State private var loading = false
    @State private var failure: Error?
    @State private var posters: Bool?
    #if !os(tvOS)
    @State private var asksPassword = false
    @State private var password = ""
    #endif
    /// The AList server being edited from the folder failure screen (#3426).
    @State private var editingServer: AListServer?
    /// The card being matched by hand, and how often each was, so its card looks again (#6232).
    @State private var matching: CloudPosterMatch?
    @State private var matches: [String: Int] = [:]
    /// A comic archive or folder of pictures being opened in the comic reader.
    @State private var comicRequest: CloudComicRequest?
    /// The book being imported from this folder (#3428), and what the last import said: an alert, on Apple TV the
    /// line under the file's name.
    @State private var importingBook: String?
    /// A file with an unknown ending whose first bytes are being read (`CloudFile.mayBeVideo`).
    @State private var identifying: String?
    @State private var bookNotice: (file: String, text: String)?
    #if !os(tvOS)
    /// The list's search text, and the kind of file its tabs show (nil for all).
    @State private var query = ""
    @State private var kindFilter: CloudFile.Kind?
    /// The order picked for Cloud Files (#1515), kept for the open profile: RootView is rebuilt when another opens.
    @StoredSetting(CloudFileSort.storageKey, store: Profiles.shared.currentDefaults) private var sort = CloudFileSort.standard
    @State private var sorting = CloudFileSorting()
    #endif

    var body: some View {
        CloudFilesGuard {
            // An Emby or Jellyfin server opens on its libraries as tiles, as the server's own apps do (#7237).
            if case .alist(let server) = drive, server.isEmby, folder == "/" {
                MediaServerHome(server: server)
            } else {
                folderPage
            }
        }
    }

    private var asksInline: Bool {
        #if os(tvOS)
        (failure as? CloudFilesError) == .passwordRequired
        #else
        false
        #endif
    }

    private var folderPage: some View {
        Group {
            if let files, !files.isEmpty, showsPosters, Self.hasTitles(files, drive) {
                posterGrid(files, shown: ordered(files))
            } else if let files, !files.isEmpty {
                #if !os(tvOS)
                browser(files)
                #else
                FilesList {
                    FilesSection(title: nil, footer: nil) {
                        #if os(tvOS)
                        CloudComicsContinue(drive: drive, folder: folder) { comicRequest = CloudComicRequest(comic: $0) }
                        if CloudComics.reads(files) {
                            Button { readFolder() } label: {
                                FileRowLabel(symbol: "book.fill", tint: .orange, title: L10n.text("Read as Comic"))
                            }
                            .glassRow()
                        }
                        if Self.hasTitles(files, drive) { layoutButton.glassRow() }
                        #endif
                        // Pinned items first; playback still steps through the drive's own order (#1715).
                        ForEach(CloudPins.shared.arrange(files, drive: drive)) { row($0, in: files) }
                    }
                }
                #if os(iOS)
                .refreshable { await load() }
                #endif
                #endif
            } else if files != nil {
                #if os(tvOS)
                // A text-only page has no focused control to receive the remote's Back press.
                FilesMessage(symbol: "folder", title: L10n.text("This Folder Is Empty")) {
                    Button(L10n.text("Back")) { dismiss() }.controlButton(prominent: true)
                }
                #else
                FilesMessage(symbol: "folder", title: L10n.text("This Folder Is Empty"))
                #endif
            } else if let failure {
                // A drive that refused its saved sign-in shows the same state here as on its source page (#8208):
                // Sign In Again leads, and signing in again reloads the folder behind Cloud Drive Accounts.
                // A drive this device's accounts page doesn't list (China Mobile Cloud on Apple TV) gets no
                // sign-in row there, so it keeps the plain failure instead of a link that leads nowhere.
                let expired = (failure as? CloudFilesError).flatMap { error -> CloudProvider? in
                    if case .signInRequired = error { return CloudProvider.expired(drive, store) }
                    return nil
                }
                if asksInline {
                    CloudFolderPassword(name: name) { password in await load(password: password) }
                } else if let expired {
                    ErrorState(
                        title: L10n.text("Sign-In Expired"),
                        message: L10n.text("%@ no longer accepts the saved sign-in. Sign in again to keep browsing its files.", expired.name),
                        details: failure.localizedDescription,
                        symbol: "person.crop.circle.badge.exclamationmark.fill",
                        retry: { Task { await load() } },
                        signInAgain: expired
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onReceive(NotificationCenter.default.publisher(for: CloudFiles.drivesChanged)) { _ in
                        Task { await load() }
                    }
                } else {
                    FilesMessage(symbol: "exclamationmark.triangle", title: L10n.text("Couldn't Open This Folder"), message: failure.localizedDescription) {
                        Button(L10n.text("Retry")) { Task { await load() } }.controlButton(prominent: true)
                        if case .alist(let server) = drive {
                            // A server adopted from another device arrives without its password (#2884),
                            // and this page offered no way to add one (#3426): the only path was backing
                            // out to edit the server. Offer it here instead, for any failure.
                            Button(L10n.text("Edit Server")) { editingServer = server }.controlButton()
                        }
                    }
                }
            } else {
                ProgressView().appControlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
                    #if os(tvOS)
                    .focusable()
                    #endif
            }
        }
        .screenBackdrop()
        .screenTitle(name)
        #if os(macOS)
        // The page's own header names the folder once its files are in.
        .hidesToolbarTitle(files?.isEmpty == false)
        #endif
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #elseif os(iOS)
        .toolbar {
            if let files, CloudComics.reads(files) {
                ToolbarItem(placement: .primaryAction) {
                    Button(L10n.text("Read as Comic"), systemImage: "book") { readFolder() }.accessibilityIdentifier("files.readComic")
                }
            }
            if let files, !files.isEmpty { ToolbarItem(placement: .primaryAction) { sortMenu } }
            if let files, Self.hasTitles(files, drive) { ToolbarItem(placement: .primaryAction) { layoutButton } }
            if let files, case let songs = MusicCloudFiles.tracks(files, in: drive), !songs.isEmpty {
                ToolbarItem(placement: .primaryAction) { MusicPlaylistMenu(tracks: songs).accessibilityIdentifier("files.addSongs") }
            }
        }
        #endif
        .task { if files == nil { await load() } }
        // Coming back to a folder listed hours ago (transferred to yesterday, opened today) shows
        // what is there now, without a manual pull-to-refresh (#6592). A quick return from a
        // subfolder keeps its list and scroll position.
        .onAppear(perform: refreshIfOld)
        // Left on screen while the app was away: nothing appears again then.
        .onChange(of: scenePhase) { _, phase in if phase == .active { refreshIfOld() } }
        .cloudComicReader($comicRequest)
        #if !os(tvOS)
        .alert(L10n.text("Import Books"), isPresented: Binding(get: { bookNotice != nil }, set: { if !$0 { bookNotice = nil } })) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: { Text(bookNotice?.text ?? "") }
        .alert(L10n.text("Folder Password"), isPresented: $asksPassword) {
            SecureField(L10n.text("Password"), text: $password)
            Button(L10n.text("Cancel"), role: .cancel) {}
            Button(L10n.text("Open")) { Task { await load(password: password) } }
        } message: { Text(L10n.text("Enter the password for %@.", name)) }
        #endif
        .filesModal(item: $editingServer) { server in
            AListServerForm(server: server, saved: {
                // The saved server carries the password this page's copy lacks, so list
                // with the stored drive, not the stale one (#3426).
                Task { await load(drive: CloudFiles.drives().first { $0.id == drive.id } ?? drive) }
            })
        }
    }

    /// The folder as shown: in the order picked (#1515), with pinned items still first. The standard order is the one
    /// `CloudFiles.list` gives already, so that list shows untouched. Playback still steps through it (#1715).
    private func ordered(_ files: [CloudFile]) -> [CloudFile] {
        #if os(tvOS)
        CloudPins.shared.arrange(files, drive: drive)
        #else
        CloudPins.shared.arrange(sort == .standard ? files : sorting.arranged(files, by: sort), drive: drive)
        #endif
    }

    // MARK: Posters (#880, #1465)

    private var showsPosters: Bool { posters ?? CloudFilesLayout.posters(drive, folder: folder) ?? inheritsPosters }
    private var posterParent: String { MediaName(name, isFile: false).isSeasonOnly ? (parentTitle ?? name) : name }

    /// Whether the folder holds anything a poster suits: a folder, a video that plays here, or a comic archive.
    static func hasTitles(_ files: [CloudFile], _ drive: CloudFilesDrive) -> Bool {
        files.contains { $0.isFolder || $0.isComicArchive || ($0.kind == .video && drive.plays($0)) }
    }

    private var layoutButton: some View {
        let shown = showsPosters
        return Button {
            posters = !shown
            CloudFilesLayout.set(!shown, drive, folder: folder)
        } label: {
            #if os(tvOS)
            FileRowLabel(symbol: shown ? "list.bullet" : "square.grid.2x2", tint: .indigo,
                         title: L10n.text(shown ? "Show as List" : "Show as Posters"))
            #else
            Label(L10n.text(shown ? "Show as List" : "Show as Posters"), systemImage: shown ? "list.bullet" : "square.grid.2x2")
            #endif
        }
        .accessibilityIdentifier("files.layout")
    }

    private var localFolderID: String? {
        if case .local(let local) = drive { return local.id }
        return nil
    }

    /// The folder's folders, videos and comic archives as posters; its other files stay in the list.
    private func posterGrid(_ files: [CloudFile], shown arranged: [CloudFile]) -> some View {
        let shown = arranged.filter { $0.isFolder || $0.isComicArchive || ($0.kind == .video && drive.plays($0)) }
        let client = CloudFilesSource.client(drive, origin: store.subscription?.origin ?? URL(string: "\(CloudFiles.scheme)://\(drive.key)")!)
        let parent = posterParent
        return ScrollView {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                #if os(tvOS)
                layoutButton.controlButton()
                #elseif os(macOS)
                macHeader(count: files.count, search: false, layouts: true)
                #endif
                LazyVGrid(columns: Layout.posterColumns, spacing: Layout.gridRowSpacing) {
                    ForEach(shown) { file in
                        if file.isComicArchive {
                            // A comic archive's poster is its first page; tapping reads it, as its row does.
                            Button { comicRequest = CloudComicRequest(comic: ComicFiles.comic(archive: file, in: drive, folder: folder)) } label: {
                                CloudComicPoster(file: file, drive: drive, folder: folder)
                            }
                            .cardButton()
                            .accessibilityIdentifier("files.poster." + file.name)
                        } else {
                            CloudPosterLink(file: file, client: client, parent: parent, play: file.isFolder ? nil : { play(file, in: files) }, localFolderID: localFolderID,
                                            matches: matches[file.id, default: 0]) {
                                CloudFolderView(drive: drive, folder: file.id, name: file.name, parentTitle: parent, inheritsPosters: true)
                            }
                            .contextMenu {
                                if file.isFolder {
                                    FavoriteMenuButton(item: favorite(file), name: file.name)
                                    // A folder of comics met among the posters (#10446): the list row offers
                                    // Read as Comic, and without it here a manga folder matched as a show
                                    // could only be opened further into the poster grid, never read.
                                    Button(L10n.text("Read as Comic"), menuIcon: "book") {
                                        comicRequest = CloudComicRequest(comic: ComicFiles.comic(folder: file.id, name: file.name, in: drive, parent: folder))
                                    }
                                    comicLibraryButton(file)
                                    homeFolderButton(file)
                                }
                                if let match = CloudPosterMatch(file, client: client) {
                                    Button { matching = match } label: { Label(L10n.text("Match This Title…"), menuIcon: "magnifyingglass") }
                                }
                            }
                        }
                    }
                }
                .levelsPosterTitles()
            }
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
            .padding(.horizontal, Layout.gutter).padding(.vertical, 16)
        }
        #if os(tvOS)
        // A page of posters, as the title page's picker is on Apple TV (#6232).
        .fullScreenCover(item: $matching) { match in
            CloudPosterMatchSheet(match: match) { matches[match.file.id, default: 0] += 1 }
        }
        #else
        .sheet(item: $matching) { match in
            CloudPosterMatchSheet(match: match) { matches[match.file.id, default: 0] += 1 }
        }
        #endif
        #if os(iOS)
        .refreshable { await load() }
        #endif
    }

    private func comicLibraryButton(_ file: CloudFile) -> some View {
        let libraries = MangaStore.shared.cloudLibraries
        return Button(L10n.text(libraries.contains(drive: drive, folder: file.id)
                         ? "Remove Comic Library" : "Add as Comic Library"), menuIcon: "books.vertical") {
            libraries.toggle(drive: drive, folder: file.id, name: file.name)
        }
    }

    /// Chooses this folder for its drive source's home page, or takes it off (#8450, #5070), as a comic
    /// library is chosen above. A drive with no source of its own (a folder on this device) gets no button.
    @ViewBuilder private func homeFolderButton(_ file: CloudFile) -> some View {
        if drive.searches {
            let defaults = Profiles.shared.currentDefaults
            Button(L10n.text(CloudHomeFolders.contains(drive: drive, folder: file.id, defaults: defaults)
                             ? "Remove from Source Home" : "Show on Source Home"), menuIcon: "rectangle.tophalf.inset.filled") {
                CloudHomeFolders.toggle(drive: drive, folder: file.id, name: file.name, defaults: defaults)
            }
        }
    }

    /// Keep only the drive's key and its own folder/file ids, just as with the existing file favorites.
    private func favorite(_ file: CloudFile) -> FavoriteItem {
        .cloud(FavoriteCloudFile(driveKey: drive.key, folderID: folder, folderName: name,
                                fileID: file.id, fileName: file.name, size: file.size,
                                isFolder: file.isFolder ? true : nil))
    }

    @ViewBuilder private func row(_ file: CloudFile, in files: [CloudFile]) -> some View {
        #if !os(tvOS)
        let label = FileBrowserRow(file: file, size: size(file), date: dateText(file.modified), localFolderID: localFolderID)
        #else
        let label = FileRowLabel(symbol: file.symbol, tint: file.tint, title: file.name, subtitle: importingBook == file.id ? L10n.text("Importing…") : identifying == file.id ? L10n.text("Checking…") : bookNotice?.file == file.id ? bookNotice?.text ?? "" : subtitle(file),
                                 chevron: file.isFolder, artwork: file.artwork)
        #endif
        if file.isFolder {
            let item = favorite(file)
            FolderLink(drive: drive, folder: file.id, name: file.name, parentTitle: name) {
                HStack(spacing: 8) {
                    label
                    if file.watched == true { WatchedMark() }
                    if store.favorites.contains(item) {
                        Image(systemName: "heart.fill").foregroundStyle(Brand.rose).fixedSize().accessibilityHidden(true)
                    }
                }
            }
                .contextMenu {
                    fileMenu(file) {
                        pinButton(file)
                        FavoriteMenuButton(item: item, name: file.name)
                        Button(L10n.text("Read as Comic"), menuIcon: "book") {
                            comicRequest = CloudComicRequest(comic: ComicFiles.comic(folder: file.id, name: file.name, in: drive, parent: folder))
                        }
                        comicLibraryButton(file)
                        homeFolderButton(file)
                        // The folder's audio files, listed when a playlist is picked (#7896).
                        MusicPlaylistMenu(tracks: [], load: { [drive] in
                            (try? await MusicCloudFiles.tracks(inFolder: file.id, of: drive)) ?? []
                        })
                    }
                }
        } else if file.isComicArchive {
            // A comic archive reads in the comic reader, straight from the drive.
            Button { comicRequest = CloudComicRequest(comic: ComicFiles.comic(archive: file, in: drive, folder: folder)) } label: { label }
                .fileRow()
                .contextMenu { fileMenu(file) { pinButton(file) } }
                .accessibilityIdentifier("files.read." + file.name)
        } else if file.isBook {
            // A TXT/EPUB/PDF on a drive imports to the bookshelf, as a picked local file does (#3428).
            Button { importBook(file) } label: {
                #if os(tvOS)
                label
                #else
                HStack(spacing: 8) {
                    label
                    if importingBook == file.id { ProgressView().appControlSize(.small).fixedSize().accessibilityLabel(L10n.text("Importing…")) }
                }
                #endif
            }
                .fileRow()
                .disabled(importingBook != nil)
                .contextMenu { fileMenu(file) { pinButton(file) } }
                .accessibilityIdentifier("files.book." + file.name)
        } else if file.kind == .image, !drive.plays(file) {
            // A picture opens its folder as a comic, at that picture.
            Button { comicRequest = CloudComicRequest(comic: ComicFiles.comic(folder: folder, name: name, in: drive, parent: folder), picture: file) } label: { label }
                .fileRow()
                .contextMenu { fileMenu(file) { pinButton(file) } }
        } else if drive.plays(file) {
            let item = favorite(file)
            Button { play(file, in: files) } label: {
                HStack(spacing: 8) {
                    label
                    if file.watched == true { WatchedMark() }
                    if store.favorites.contains(item) {
                        Image(systemName: "heart.fill").foregroundStyle(Brand.rose).fixedSize().accessibilityHidden(true)
                    }
                }
            }
            .fileRow()
            .contextMenu {
                fileMenu(file) {
                    pinButton(file); FavoriteMenuButton(item: item, name: file.name)
                    // A song goes into the listener's playlists and plays from the drive from there (#7896).
                    if MusicCloudFiles.isSong(file, in: drive) { MusicPlaylistMenu(tracks: [MusicCloudFiles.track(file, in: drive)]) }
                }
            }
            .accessibilityIdentifier("files.play." + file.name)
        } else if file.mayBeVideo {
            // A video under another ending, perhaps (#9954): its first bytes tell.
            Button { identify(file, in: files) } label: {
                #if os(tvOS)
                label
                #else
                HStack(spacing: 8) {
                    label
                    if identifying == file.id { ProgressView().appControlSize(.small).fixedSize().accessibilityLabel(L10n.text("Checking…")) }
                }
                #endif
            }
                .fileRow()
                .disabled(identifying != nil)
                .contextMenu { fileMenu(file) { pinButton(file) } }
                .accessibilityIdentifier("files.identify." + file.name)
        } else {
            // Focusable on Apple TV all the same, or the remote couldn't scroll past these rows.
            #if os(tvOS)
            Button {} label: { label.opacity(0.55) }.glassRow()
                .contextMenu { fileMenu(file) { pinButton(file) } }
            #else
            label.opacity(0.55)
                .contextMenu { fileMenu(file) { pinButton(file) } }
            #endif
        }
    }

    /// Plays a file with an unknown ending if it is a video, and says so if it isn't.
    private func identify(_ file: CloudFile, in files: [CloudFile]) {
        guard identifying == nil else { return }
        identifying = file.id
        Task {
            defer { identifying = nil }
            do {
                let video = try await CloudFiles.identified(file, in: drive)
                play(video, in: CloudFiles.renamed(files, like: video.name))
            } catch {
                Diagnostics.shared.failure("files", "unknown ending", error)
                store.error = ErrorPresentation.reason(for: error)
            }
        }
    }

    /// Downloads a book from the drive and imports it to the bookshelf (#3428). A failure
    /// leaves the shelf as it was and says why here.
    private func importBook(_ file: CloudFile) {
        guard importingBook == nil else { return }
        importingBook = file.id
        bookNotice = nil
        Task {
            defer { importingBook = nil }
            do {
                let copy = try await CloudFiles.download(file, in: drive)
                defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
                guard let result = await NovelStore.shared.importLocalBooks(urls: [copy]).first else { return }
                bookNotice = (file.id, result.book.map { L10n.text("Added “%@” to the Bookshelf.", $0.name) }
                    ?? L10n.text("Import failed: %@", result.error ?? ""))
            } catch {
                bookNotice = (file.id, L10n.text("Import failed: %@", ErrorPresentation.reason(for: error)))
            }
        }
    }

    /// A long press names the file in full above its menu (#7037): a row cuts a long release name in the middle, and the
    /// middle (resolution, codec, release group) is what tells one version of a film from another.
    private func fileMenu<Items: View>(_ file: CloudFile, @ViewBuilder items: () -> Items) -> some View {
        Section(file.name) { items() }
    }

    /// Keeps a folder or file at the top of the list, or takes the pin off (#1715).
    private func pinButton(_ file: CloudFile) -> some View {
        let pinned = CloudPins.shared.contains(drive: drive, file: file)
        return Button(L10n.text(pinned ? "Unpin" : "Pin to Top"), menuIcon: "pin") {
            CloudPins.shared.toggle(drive: drive, file: file)
        }
    }

    #if !os(tvOS)
    // MARK: The list (iPhone, iPad and Mac)

    /// The folder as a page: tabs for the kinds of file in it and a row per file, straight on the page. The Mac adds a
    /// large title with a search field and a hairline between rows; iPhone and iPad search from the system's field.
    private func browser(_ files: [CloudFile]) -> some View {
        let kinds = Self.kinds(in: files)
        let shown = ordered(files).filter { file in
            (kindFilter == nil || Self.group(file.kind) == kindFilter)
                && (query.isEmpty || file.name.localizedCaseInsensitiveContains(query))
        }
        let list = ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if os(macOS)
                macHeader(count: files.count, search: true, layouts: Self.hasTitles(files, drive))
                #endif
                CloudComicsContinue(drive: drive, folder: folder) { comicRequest = CloudComicRequest(comic: $0) }
                    .padding(.top, 14)
                if kinds.count > 1 {
                    let tabs = HStack(spacing: 4) {
                        kindTab(nil, L10n.text("All"))
                        ForEach(kinds, id: \.self) { kindTab($0, Self.title(of: $0)) }
                    }
                    #if os(macOS)
                    tabs.padding(.top, 22).padding(.leading, 2)
                    #else
                    ScrollView(.horizontal, showsIndicators: false) { tabs.padding(.horizontal, 8) }
                        .padding(.horizontal, -8).padding(.top, 6)
                    #endif
                }
                // Pinned items first; playback still steps through the drive's own order (#1715).
                LazyVStack(spacing: Self.rowSpacing) { ForEach(shown) { row($0, in: files) } }
                    .padding(.top, 14)
                if shown.isEmpty {
                    Text(L10n.text("No Results")).font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.top, 48)
                }
            }
            .frame(maxWidth: 1000).frame(maxWidth: .infinity)
            .padding(.horizontal, Self.pageMargin).padding(.top, 10).padding(.bottom, 32)
        }
        #if os(macOS)
        return list.mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
                Rectangle()
            }
        }
        #else
        return list
            .refreshable { await load() }
            // Always shown: on a pushed page iOS otherwise tucks the field away until the list is pulled down.
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: L10n.text("Search"))
        #endif
    }

    #if os(macOS)
    private static let pageMargin: CGFloat = 40, rowSpacing: CGFloat = 0
    #else
    private static let pageMargin: CGFloat = 12, rowSpacing: CGFloat = 2
    #endif

    private func macHeader(count: Int, search: Bool, layouts: Bool) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 28, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(count == 1 ? L10n.text("1 item") : L10n.text("%lld items", count))
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            if let files, CloudComics.reads(files) {
                Button { readFolder() } label: {
                    Label(L10n.text("Read as Comic"), systemImage: "book").font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 14).frame(height: 34)
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("files.readComic")
            }
            // This folder's songs, all of them, to a playlist (#7896).
            if let files, case let songs = MusicCloudFiles.tracks(files, in: drive), !songs.isEmpty {
                MusicPlaylistMenu(tracks: songs)
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 14).frame(height: 34)
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                    .accessibilityIdentifier("files.addSongs")
            }
            sortMenu
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 14).frame(height: 34)
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
            if search {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L10n.text("Search"), text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                    }
                }
                .font(.system(size: 13))
                .padding(.horizontal, 12).frame(width: 240, height: 34)
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
            }
            if layouts {
                HStack(spacing: 2) {
                    layoutChoice(posters: true)
                    layoutChoice(posters: false)
                }
            }
        }
        .padding(.horizontal, 2)
    }

    /// Name, date or size, either way, and whether folders stay on top (#1515).
    private var sortMenu: some View {
        Menu {
            Picker(L10n.text("Sort By"), selection: $sort.key) {
                ForEach(CloudFileSort.Key.allCases, id: \.self) { Label($0.title, menuIcon: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
            Picker(L10n.text("Order"), selection: $sort.ascending) {
                Label(L10n.text("Ascending"), menuIcon: "arrow.up").tag(true)
                Label(L10n.text("Descending"), menuIcon: "arrow.down").tag(false)
            }
            .pickerStyle(.inline)
            Toggle(L10n.text("Folders First"), menuIcon: "folder", isOn: $sort.foldersFirst)
        } label: {
            Label(L10n.text("Sort By"), menuIcon: "arrow.up.arrow.down")
        }
        .accessibilityIdentifier("files.sort")
    }

    /// Posters or the list, as a pair of buttons the way Finder's toolbar has its views.
    private func layoutChoice(posters choice: Bool) -> some View {
        let on = showsPosters == choice
        return Button {
            posters = choice
            CloudFilesLayout.set(choice, drive, folder: folder)
        } label: {
            Image(systemName: choice ? "square.grid.2x2" : "list.bullet")
                .font(.system(size: 14, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? .primary : .secondary)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.primary.opacity(on ? 0.07 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L10n.text(choice ? "Show as Posters" : "Show as List"))
        .accessibilityIdentifier(choice ? "files.layout.posters" : "files.layout.list")
    }

    private func kindTab(_ kind: CloudFile.Kind?, _ title: String) -> some View {
        let on = kindFilter == kind
        #if os(macOS)
        let size: CGFloat = 13, height: CGFloat = 32
        #else
        let size: CGFloat = 16, height: CGFloat = 40
        #endif
        return Button { kindFilter = kind } label: {
            Text(title).font(.system(size: size, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? .primary : .secondary)
                .padding(.horizontal, height / 2).frame(height: height)
                .background(Capsule().fill(Color.primary.opacity(on ? 0.07 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// Subtitles count with the other files: a tab of their own would mostly hold one or two.
    private static func group(_ kind: CloudFile.Kind) -> CloudFile.Kind { kind == .subtitle ? .other : kind }
    private static func kinds(in files: [CloudFile]) -> [CloudFile.Kind] {
        let present = Set(files.map { group($0.kind) })
        return [CloudFile.Kind.folder, .video, .audio, .image, .other].filter(present.contains)
    }
    private static func title(of kind: CloudFile.Kind) -> String {
        switch kind {
        case .folder: L10n.text("Folders")
        case .video: L10n.text("Videos")
        case .audio: L10n.text("Audio")
        case .image: L10n.text("Images")
        case .subtitle, .other: L10n.text("Other")
        }
    }

    /// "2 days ago" for the last week, the date before that.
    private func dateText(_ date: Date?) -> String {
        guard let date else { return "" }
        if abs(date.timeIntervalSinceNow) < 7 * 86_400 { return date.formatted(.relative(presentation: .named).locale(L10n.locale)) }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: L10n.locale))
    }
    #endif

    private func size(_ file: CloudFile) -> String {
        file.isFolder || file.size <= 0 ? "" : ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)
    }

    private func subtitle(_ file: CloudFile) -> String {
        var parts: [String] = []
        if !file.isFolder, file.size > 0 { parts.append(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)) }
        if let modified = file.modified { parts.append(modified.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: L10n.locale))) }
        return parts.joined(separator: " · ")
    }

    /// Reads this folder as a comic: its pictures, and its archives and subfolders as volumes.
    private func readFolder() {
        comicRequest = CloudComicRequest(comic: ComicFiles.comic(folder: folder, name: name, in: drive, parent: folder))
    }

    private func play(_ file: CloudFile, in files: [CloudFile]) {
        store.playFile(file, in: CloudFilesFolder(drive: drive, id: folder, name: name, files: files.filter { $0.kind == file.kind && drive.plays($0) },
                                                  subtitles: file.kind == .video ? CloudFiles.subtitles(files, in: drive) : []))
    }

    private func refreshIfOld() {
        guard files != nil, failure == nil, let loadedAt, Date().timeIntervalSince(loadedAt) > 6 * 3600 else { return }
        Task { await load() }
    }

    private func load(password: String? = nil, drive: CloudFilesDrive? = nil) async {
        // A password just typed, or a server just edited, is never dropped for a listing still under way.
        guard !loading || password != nil || drive != nil else { return }
        loading = true
        defer { loading = false }
        let drive = drive ?? self.drive
        do {
            files = try await CloudFiles.list(drive, folder: folder, password: password)
            failure = nil
            loadedAt = Date()
            #if DEBUG
            // `-qaReadComic <name>` opens that archive or subfolder of the folder in the comic reader; "." the folder itself.
            // `-qaMangaMode vertical|leftToRight|rightToLeft` picks the reader's mode first.
            if let name = UserDefaults.standard.string(forKey: "qaReadComic"), comicRequest == nil {
                if let mode = UserDefaults.standard.string(forKey: "qaMangaMode").flatMap(MangaReaderMode.init(rawValue:)) {
                    MangaStore.shared.readerMode = mode
                }
                if name == "." { readFolder() }
                else if let file = files?.first(where: { $0.name == name }) {
                    comicRequest = CloudComicRequest(comic: file.isFolder ? ComicFiles.comic(folder: file.id, name: file.name, in: drive, parent: folder)
                                                                          : ComicFiles.comic(archive: file, in: drive, folder: folder))
                }
            }
            #endif
        } catch CloudFilesError.passwordRequired {
            #if os(tvOS)
            files = nil
            #else
            self.password = ""
            asksPassword = true
            #endif
            failure = CloudFilesError.passwordRequired
        } catch {
            guard !(error is CancellationError) else { return }
            Diagnostics.shared.failure("files", "list \(drive.isAList ? "alist" : drive.key)", error)
            failure = error
        }
    }
}

struct CloudFolderPassword: View {
    let name: String
    let open: (String) async -> Void
    @State private var password = ""
    @State private var working = false

    var body: some View {
        VStack(spacing: 16) {
            Text(L10n.text("Enter the password for %@.", name))
            SecureField(L10n.text("Password"), text: $password)
            Button(L10n.text("Open")) {
                working = true
                let entered = password
                password = ""
                Task { await open(entered); working = false }
            }
            .controlButton(prominent: true)
            .disabled(working)
        }
        .frame(maxWidth: 560).padding()
    }
}

/// A comic archive as a poster: its first page as the cover, asked for only while the card is on screen.
private struct CloudComicPoster: View {
    let file: CloudFile
    let drive: CloudFilesDrive
    let folder: String
    @State private var comic: MangaComic?

    var body: some View {
        MangaCard(comic: comic ?? ComicFiles.comic(archive: file, in: drive, folder: folder),
                  caption: file.size > 0 ? ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file) : "")
            .task(id: file.id) {
                let bare = ComicFiles.comic(archive: file, in: drive, folder: folder)
                if let details = try? await MangaRuntime.shared.details(bare.sourceKey, id: bare.id), !Task.isCancelled {
                    comic = details.comic
                }
            }
    }
}

/// Adding or editing an AList server, a WebDAV or SMB share, an Emby or Jellyfin server, or the 极影视 media server
/// on a ZSpace NAS: its address, and an account for servers that keep guests out. The server is checked before it is saved.
struct AListServerForm: View {
    @Environment(\.dismiss) private var dismiss
    @State private var server: AListServer
    @State private var address: String
    /// The folder browsing starts in, typed on its own so a NAS comic folder is one field away
    /// instead of a path appended to the address by hand.
    @State private var path: String
    @State private var checking = false
    @State private var error: String?
    @State private var showsPassword = false
    @State private var showsToken = false
    /// Signing in with a Plex link code, shown in place of the fields.
    @State private var linking: Bool
    private let isNew: Bool
    private let saved: () -> Void

    init(server: AListServer, saved: @escaping () -> Void, linking: Bool = false) {
        _server = State(initialValue: server)
        _address = State(initialValue: server.address)
        _path = State(initialValue: server.root == "/" ? "" : server.root)
        _linking = State(initialValue: linking)
        isNew = server.address.isEmpty
        self.saved = saved
    }

    var body: some View {
        #if os(tvOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(linking ? L10n.text("Sign In with Plex") : title).font(.system(size: 46, weight: .bold))
                if linking {
                    PlexLinkView(editing: isNew ? nil : server.id, finished: linked)
                    Button(L10n.text("Cancel")) { linking = false }.controlButton()
                } else {
                    if offersPlexLink { plexLinkButton.controlButton() }
                    fields
                    if let error { StatusNotice(text: error) }
                    HStack(spacing: 20) {
                        Button(checking ? L10n.text("Checking…") : L10n.text("Save")) { save() }.controlButton(prominent: true).disabled(!canSave)
                        Button(L10n.text("Cancel")) { dismiss() }.controlButton()
                    }
                }
            }
            .frame(maxWidth: 1100, alignment: .leading)
            .padding(60)
            .frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        #else
        NavigationStack {
            if linking { linkPage } else { form }
        }
        #if os(macOS)
        .frame(width: 520, height: 420)
        #endif
        #endif
    }

    private var offersPlexLink: Bool { isNew || server.isPlex }

    private var plexLinkButton: some View {
        Button { linking = true } label: { Label(L10n.text("Sign In with Plex"), systemImage: "link") }
            .accessibilityIdentifier("plex.link")
    }

    /// The server a Plex link code found, saved like any other.
    private func linked(_ found: AListServer) {
        var found = found
        // Signing in again keeps the server's other address (#2552).
        if !isNew, found.backupAddress == nil { found.backupAddress = AListServers.load().first { $0.id == found.id }?.backupAddress }
        do {
            if isNew { try AListServers.add([found]) } else { try AListServers.update(found) }
            saved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
            linking = false
        }
    }

    #if !os(tvOS)
    private var linkPage: some View {
        ScrollView {
            PlexLinkView(editing: isNew ? nil : server.id, finished: linked).padding(20)
        }
        .navigationTitle(L10n.text("Sign In with Plex"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { linking = false } }
        }
    }

    private var form: some View {
        Form {
            if offersPlexLink {
                Section {
                    plexLinkButton
                } footer: {
                    Text(L10n.text("Sign in at plex.tv with a code and pick one of your servers. Or enter a Plex server's address and paste its access token below."))
                }
            }
            Section {
                fields
            } footer: {
                Text(L10n.text("The server's address, such as http://192.168.1.10:5244 for AList, http://192.168.1.10:8096 for Emby or Jellyfin, http://192.168.1.10:5666 for fnOS, http://192.168.1.10:32400 for Plex, the WebDAV address your NAS shows, or smb://192.168.1.10 for an SMB share. Add a folder after an AList, WebDAV or SMB address to start there. Emby, Jellyfin and fnOS always want the user name; a Plex server wants its access token in place of a password; the others only when they don't let guests browse.") + " " + L10n.text("For a ZSpace NAS, enter the address of its media server, ZSpace Video (极影视), such as http://192.168.1.10:8021, and sign in with your ZSpace Video account."))
            }
            if let error { Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Brand.amber) } }
        }
        .formStyle(.grouped)
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if checking { ProgressView() } else { Button(L10n.text("Save")) { save() }.disabled(!canSave) }
            }
        }
    }
    #endif

    private var title: String { isNew ? L10n.text("Add Server") : L10n.text("Edit Server") }
    private var canSave: Bool { !checking && !address.trimmingCharacters(in: .whitespaces).isEmpty }

    @ViewBuilder private var fields: some View {
        HStack {
            TextField(L10n.text("Address"), text: $address, prompt: Text(verbatim: "http://192.168.1.10:5244"))
                .autocorrectionDisabled()
                #if os(iOS)
                .keyboardType(.URL).textInputAutocapitalization(.never)
                #endif
                .accessibilityIdentifier("alist.address")
            #if os(iOS)
            if address.trimmingCharacters(in: .whitespaces).isEmpty {
                // Filling the address from the pasteboard: a NAS's address arrives inside a message and
                // is picked out of its text, scheme included or a bare "host:port" (#3754).
                Button { pasteAddress() } label: { Image(systemName: "doc.on.clipboard") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(L10n.text("Paste"))
            }
            #endif
        }
        // The same server at another address (#2552): asked when the first doesn't answer. An SMB share has none.
        if SMB.address(address.trimmingCharacters(in: .whitespaces)) == nil {
            TextField(L10n.text("Backup Address (Optional)"), text: Binding(
                get: { server.backupAddress ?? "" },
                set: { server.backupAddress = $0.isEmpty ? nil : $0 }), prompt: Text(verbatim: "http://192.168.1.10:8096"))
                .autocorrectionDisabled()
                #if os(iOS)
                .keyboardType(.URL).textInputAutocapitalization(.never)
                #endif
                .accessibilityIdentifier("alist.backupAddress")
        }
        TextField(L10n.text("Path (Optional)"), text: $path, prompt: Text(verbatim: "/comics"))
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .accessibilityIdentifier("alist.path")
        TextField(L10n.text("Name (Optional)"), text: $server.name)
        if server.isPlex {
            // A Plex server is added with its access token, not an account: the server itself has no
            // sign-in to exchange a user name and password for one.
            HStack {
                if showsToken {
                    TextField(L10n.text("Access Token"), text: $server.password)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                } else {
                    SecureField(L10n.text("Access Token"), text: $server.password)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
                Button { showsToken.toggle() } label: { Image(systemName: showsToken ? "eye.slash" : "eye") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(L10n.text(showsToken ? "Hide Password" : "Show Password"))
            }
            Text(L10n.text("In Plex Web, open an item and choose Get Info, then View XML: the token (X-Plex-Token) is in the address it shows."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            TextField(L10n.text("User Name (Optional)"), text: $server.username)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            HStack {
                if showsPassword {
                    TextField(L10n.text("Password (Optional)"), text: $server.password)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                } else {
                    SecureField(L10n.text("Password (Optional)"), text: $server.password)
                }
                // Pasted passwords arrive with trailing spaces a masked field hides (#3754).
                Button { showsPassword.toggle() } label: { Image(systemName: showsPassword ? "eye.slash" : "eye") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(L10n.text(showsPassword ? "Hide Password" : "Show Password"))
            }
        }
    }

    #if os(iOS)
    /// The server address in what was pasted: an http(s), smb or fnOS address picked out of a longer
    /// message, or a bare "host:port" that came alone.
    private func pasteAddress() {
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        var found: [String] = []
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let range = NSRange(text.startIndex..., in: text)
            for match in detector.matches(in: text, range: range) {
                guard let url = match.url, let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https" || scheme == "smb" else { continue }
                found.append(url.absoluteString)
            }
        }
        if found.isEmpty, !text.contains(where: \.isWhitespace), text.contains(".") { found = [text] }
        if let picked = found.first { address = picked }
    }
    #endif

    private func save() {
        checking = true; error = nil
        Task {
            defer { checking = false }
            do {
                let username = server.username.trimmingCharacters(in: .whitespaces)
                // The path field joins the address as its folder, unless the address already ends in it:
                // probing then saves it as the root browsing starts in, Chinese names included.
                var typed = address.trimmingCharacters(in: .whitespaces)
                let folder = path.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !folder.isEmpty, !typed.hasSuffix("/" + folder) {
                    typed = typed.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + folder
                }
                var probed: AListServer?
                if let smb = SMB.address(typed) {
                    // An SMB share, typed as smb://host/share or \\host\share.
                    probed = try await SMB.shared.probe(smb, username: username, password: server.password)
                } else {
                    let url = try WebAddress.server(typed: typed)
                    // An AList server, else an Emby or Jellyfin server, else a 飞牛 fnOS NAS, else a Plex
                    // server, else a WebDAV share such as a NAS's.
                    probed = await AList.probe(url)
                    if probed?.isOwnWebDAV == true,
                       let share = try? await WebDAV.shared.probe(url, username: username, password: server.password) { probed = share }
                    // The account goes with the probe (#10736): a server that refuses the anonymous
                    // probe is tried signed in once, instead of reading as no server at this address.
                    if probed == nil { probed = await Emby.probe(url, username: username, password: server.password) }
                    if probed == nil { probed = await FnOS.probe(url) }
                    if probed == nil { probed = await Plex.probe(url) }
                    if probed == nil { probed = try await WebDAV.shared.probe(url, username: username, password: server.password) }
                }
                guard var found = probed else {
                    error = L10n.text("No AList, WebDAV, Emby, Jellyfin, Plex, fnOS or ZSpace Video (极影视) server answered at this address.")
                    return
                }
                found.id = server.id
                if !server.name.trimmingCharacters(in: .whitespaces).isEmpty { found.name = server.name.trimmingCharacters(in: .whitespaces) }
                found.username = username
                found.password = server.password
                found.folderPassword = server.folderPassword
                let backup = server.backupAddress?.trimmingCharacters(in: .whitespaces) ?? ""
                if !backup.isEmpty, !found.isSMB {
                    var other = try WebAddress.server(typed: backup).absoluteString
                    while other.hasSuffix("/") { other.removeLast() }
                    found.backupAddress = other
                }
                if found.isPlex, found.password.isEmpty {
                    error = L10n.text("A Plex server doesn't take a password. Enter its access token instead.")
                    return
                }
                if found.isWebDAV { try await WebDAV.shared.check(found) }
                else if found.isSMB { try await SMB.shared.check(found) }
                else if found.isEmby { try await Emby.shared.check(found) }
                else if found.isFnOS { try await FnOS.shared.check(found) }
                else if found.isPlex { try await Plex.shared.check(found) }
                else { try await AList.shared.check(found) }
                if isNew { try AListServers.add([found]) } else { try AListServers.update(found) }
                saved()
                dismiss()
            } catch CloudFilesError.signInRequired(_) where server.username.isEmpty {
                error = L10n.text("This server doesn't let guests browse. Enter a user name and password.")
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: Rows and lists

/// A media server's word that a film, episode or whole series was watched (#3658).
private struct WatchedMark: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.secondary)
            .fixedSize()
            .accessibilityLabel(L10n.text("Watched"))
    }
}

/// A drive's folder, pushed onto the stack.
private struct FolderLink<Label: View>: View {
    let drive: CloudFilesDrive
    let folder: String
    let name: String
    var parentTitle: String? = nil
    @ViewBuilder var label: Label
    var body: some View {
        RouteLink { CloudFolderView(drive: drive, folder: folder, name: name, parentTitle: parentTitle) } label: { label }
            .fileRow()
            .accessibilityIdentifier("files.open." + name)
    }
}

/// The page's rows: the system's grouped list on iPhone, iPad and Mac, and on Apple TV a column
/// of Liquid Glass rows.
private struct FilesList<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        #if os(tvOS)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) { content }
                .glassRowInsets()
                .frame(maxWidth: Layout.settingsWidth).frame(maxWidth: .infinity)
        }
        #elseif os(iOS)
        List { content.listRowBackground(SettingsStyle.rowFill) }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        #else
        // A card of rows in the middle of the page, as Sources has its cards, rather than a list from edge to edge.
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .frame(maxWidth: 1000).frame(maxWidth: .infinity)
                .padding(.horizontal, Layout.gutter).padding(.top, 14).padding(.bottom, 28)
        }
        // No toolbar band: rows fade out just under the title instead of running beneath it.
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
                Rectangle()
            }
        }
        #endif
    }
}

private struct FilesSection<Content: View>: View {
    let title: String?
    let footer: String?
    @ViewBuilder var content: Content
    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 4) {
            if let title { Text(title).font(.system(size: 30, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 28).padding(.top, 24) }
            content
            if let footer { Text(footer).font(.system(size: 23)).foregroundStyle(.secondary).padding(.horizontal, 28).padding(.top, 8) }
        }
        #elseif os(macOS)
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.system(size: 15, weight: .semibold)).padding(.leading, 4) }
            LazyVStack(spacing: 1) { content }
                .padding(6)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                    Color.clear.contentPanel(cornerRadius: 18).overlay { shape.strokeBorder(.white.opacity(0.08), lineWidth: 1) }
                }
            if let footer { Text(footer).font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 6) }
        }
        #else
        Section {
            content
        } header: {
            if let title { Text(title) }
        } footer: {
            if let footer { Text(footer) }
        }
        #endif
    }
}

struct FileRowLabel: View {
    let symbol: String
    let tint: Color
    let title: String
    var subtitle: String = ""
    var chevron = false
    /// A media server's poster, in place of the symbol's tile.
    var artwork: URL? = nil
    #if os(tvOS)
    private let tile: CGFloat = 56, glyph: CGFloat = 26, titleFont = Font.system(size: 29, weight: .medium), detailFont = Font.system(size: 23)
    #elseif os(macOS)
    private let tile: CGFloat = 26, glyph: CGFloat = 13, titleFont = Font.body, detailFont = Font.caption
    #else
    private let tile: CGFloat = 32, glyph: CGFloat = 15, titleFont = Font.body, detailFont = Font.caption
    #endif
    var body: some View {
        HStack(spacing: 12) {
            if let artwork {
                PosterImage(url: artwork, symbol: symbol)
                    .frame(width: tile, height: tile * 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: tile * 0.16, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: glyph, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: tile, height: tile)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: tile * 0.26, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(titleFont).foregroundStyle(.primary).lineLimit(2).multilineTextAlignment(.leading)
                if !subtitle.isEmpty { Text(subtitle).font(detailFont).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            #if !os(iOS)
            // iPhone and iPad lists draw their own chevron beside a link.
            if chevron { Image(systemName: "chevron.right").font(detailFont.weight(.semibold)).foregroundStyle(.tertiary) }
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

#if !os(tvOS)
/// A file or folder: its symbol in a rounded square (or a media server's poster) and the name over its date. The Mac
/// gives the size a column of its own and draws a hairline under each row; the phone puts the size after the date.
private struct FileBrowserRow: View {
    let file: CloudFile
    let size: String
    let date: String
    var localFolderID: String? = nil
    @Environment(Store.self) private var store
    @State private var localFrame: (LocalVideoThumbnails.Request, CGImage)?
    private var thumbnailRequest: LocalVideoThumbnails.Request? {
        guard !Incognito.shared.covers(.video) else { return nil }
        return LocalVideoThumbnails.Request(profileID: store.profile.id, folderID: localFolderID, file: file)
    }
    @AppStorage(MediaBadgeSetting.key) private var showsMediaBadges = true
    #if os(macOS)
    private let tile: CGFloat = 38, radius: CGFloat = 9, glyph: CGFloat = 16, nameSize: CGFloat = 14, detailSize: CGFloat = 12
    #else
    private let tile: CGFloat = 46, radius: CGFloat = 12, glyph: CGFloat = 20, nameSize: CGFloat = 17, detailSize: CGFloat = 14
    #endif
    var body: some View {
        HStack(spacing: 14) {
            icon
            VStack(alignment: .leading, spacing: 3) {
                Text(file.name).font(.system(size: nameSize)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                    .help(file.name)
                let badges = showsMediaBadges ? MediaTags(file.name).badges : []
                if !badges.isEmpty {
                    // The date and size keep their room; the badges give way from the end.
                    HStack(spacing: 6) {
                        MediaBadgeRow(badges: badges, size: MediaBadgeMetrics.row)
                        if !detail.isEmpty { Text(detail).font(.system(size: detailSize)).lineLimit(1).fixedSize() }
                    }
                    .foregroundStyle(.secondary)
                } else if !detail.isEmpty {
                    Text(detail).font(.system(size: detailSize)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 16)
            #if os(macOS)
            Text(size).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 200, alignment: .leading)
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary).opacity(file.isFolder ? 1 : 0).frame(width: 14)
            #endif
        }
        #if os(macOS)
        .padding(.horizontal, 14).padding(.vertical, 12)
        #else
        .padding(.horizontal, 8).padding(.vertical, 8)
        #endif
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .task(id: thumbnailRequest) {
            let request = thumbnailRequest
            localFrame = nil
            guard let request, let frame = await LocalVideoThumbnails.shared.image(for: request),
                  !Task.isCancelled, thumbnailRequest == request else { return }
            localFrame = (request, frame)
        }
        #if os(macOS)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1).padding(.horizontal, 14)
        }
        #endif
    }
    private var detail: String {
        #if os(macOS)
        date
        #else
        [date, size].filter { !$0.isEmpty }.joined(separator: " · ")
        #endif
    }
    @ViewBuilder private var icon: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if let artwork = file.artwork {
            PosterImage(url: artwork, symbol: file.symbol)
                .frame(width: tile, height: tile).clipShape(shape)
                .accessibilityHidden(true)
        } else if let request = thumbnailRequest, let localFrame, localFrame.0 == request {
            Image(decorative: localFrame.1, scale: 1).resizable().scaledToFill()
                .frame(width: tile, height: tile).clipShape(shape)
                .accessibilityHidden(true)
        } else {
            Image(systemName: file.symbol)
                .font(.system(size: glyph))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(file.tint)
                .frame(width: tile, height: tile)
                .background(shape.fill(Color.primary.opacity(0.04)))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                .accessibilityHidden(true)
        }
    }
}

/// A row that lights up under the pointer, as a sidebar's do, and while it's pressed.
private struct FileRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { HoverRow(configuration: configuration) }
    private struct HoverRow: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.08 : hovering ? 0.045 : 0)))
                .onHover { hovering = $0 }
        }
    }
}
#endif

#if os(macOS)
extension View {
    @ViewBuilder fileprivate func hidesToolbarTitle(_ hides: Bool) -> some View {
        if hides { toolbar(removing: .title) } else { self }
    }
}
#endif

extension View {
    /// A row of the file browser: lit under the pointer or finger on iPhone, iPad and Mac, a glass row on Apple TV.
    @ViewBuilder fileprivate func fileRow() -> some View {
        #if !os(tvOS)
        buttonStyle(FileRowStyle())
        #else
        glassRow()
        #endif
    }
}

/// An empty folder or one that didn't open, in the middle of the page.
private struct FilesMessage<Actions: View>: View {
    let symbol: String
    let title: String
    var message: String? = nil
    @ViewBuilder var actions: Actions
    var body: some View {
        EmptyResults(symbol: symbol, title: title, message: message, fills: true, hasActions: Actions.self != EmptyView.self) { actions }
    }
}

extension FilesMessage where Actions == EmptyView {
    init(symbol: String, title: String, message: String? = nil) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}

extension CloudFilesDrive {
    var isAList: Bool { if case .alist = self { true } else { false } }
    /// A drive signed in under Cloud Drive Accounts: not a server, nor a folder on this device.
    var isAccount: Bool {
        switch self {
        case .alist, .local: false
        default: true
        }
    }
    var symbol: String {
        switch self {
        case .quark: CloudProvider.quark.symbol
        case .uc: CloudProvider.uc.symbol
        case .pan115: CloudProvider.pan115.symbol
        case .baidu: CloudProvider.baidu.symbol
        case .tianyi: CloudProvider.tianyi.symbol
        case .pan123: CloudProvider.pan123.symbol
        case .guangya: CloudProvider.guangya.symbol
        case .yun139: CloudProvider.yun139.symbol
        case .aliyun: CloudProvider.aliyun.symbol
        case .xunlei: CloudProvider.xunlei.symbol
        case .alist(let server): server.isEmby || server.isFnOS ? "play.tv" : server.isWebDAV || server.isSMB ? "externaldrive.connected.to.line.below" : "server.rack"
        case .local(let folder): folder.bookmark == nil ? "internaldrive.fill" : folder.isFile ? "doc.fill" : "folder.fill"
        }
    }
    var tint: Color {
        switch self {
        case .quark: CloudProvider.quark.tint
        case .uc: CloudProvider.uc.tint
        case .pan115: CloudProvider.pan115.tint
        case .baidu: CloudProvider.baidu.tint
        case .tianyi: CloudProvider.tianyi.tint
        case .pan123: CloudProvider.pan123.tint
        case .guangya: CloudProvider.guangya.tint
        case .yun139: CloudProvider.yun139.tint
        case .aliyun: CloudProvider.aliyun.tint
        case .xunlei: CloudProvider.xunlei.tint
        case .alist: .teal
        case .local: .blue
        }
    }
}

extension CloudFile {
    var symbol: String {
        switch kind {
        case .folder: "folder.fill"
        case .video: "film.fill"
        case .audio: "music.note"
        case .image: "photo.fill"
        case .subtitle: "captions.bubble.fill"
        // Archives open in the comic reader: CBZ, CBR and CB7 as books, other ZIP, RAR and 7z as archives.
        case .other: isComicBook ? "book.closed.fill" : isComicArchive ? "doc.zipper" : "doc.fill"
        }
    }
    var tint: Color {
        switch kind {
        case .folder: Color(red: 0.25, green: 0.62, blue: 0.98)
        case .video: Brand.amber
        case .audio: Color(red: 1.0, green: 0.34, blue: 0.56)
        case .image: .green
        case .other where isComicBook: .orange
        case .subtitle, .other: .gray
        }
    }
}

extension View {
    /// A sheet, or on Apple TV a full-screen page: tvOS sheets are small.
    @ViewBuilder func filesModal<Item: Identifiable, Content: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        #if os(tvOS)
        fullScreenCover(item: item, content: content)
        #else
        sheet(item: item, content: content)
        #endif
    }
}
