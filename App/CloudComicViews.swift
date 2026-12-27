import SwiftUI
import TVCore

/// A comic of Cloud Files to open in the comic reader: an archive, or a folder of pictures (at one of them, when a
/// picture was tapped). The reader starts where it was left, as a comic of the Manga section does.
struct CloudComicRequest: Identifiable, Equatable {
    let comic: MangaComic
    var picture: CloudFile? = nil
    var id: String { comic.identity + "#" + (picture?.id ?? "") }
}

extension View {
    /// Opens `request`'s comic in the reader: its table of contents is read first, with a spinner over the page.
    func cloudComicReader(_ request: Binding<CloudComicRequest?>) -> some View { modifier(CloudComicReader(request: request)) }
}

private struct CloudComicReader: ViewModifier {
    @Binding var request: CloudComicRequest?
    @State private var reading: MangaReading?
    @State private var opening = false
    @State private var failure: String?
    @Environment(\.openRoute) private var openRoute

    func body(content: Content) -> some View {
        content
            .overlay {
                if opening {
                    VStack(spacing: 12) {
                        ProgressView().appControlSize(.large)
                        Text(L10n.text("Opening Comic…")).font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(28)
                    .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
            }
            .task(id: request?.id) { await open() }
            #if os(macOS)
            .onChange(of: reading?.id) { _, _ in
                if let reading { openRoute?(Route { AnyView(MangaReaderView(reading: reading)) }); self.reading = nil }
            }
            #else
            .fullScreenCover(item: $reading) { MangaReaderView(reading: $0) }
            #endif
            #if os(tvOS)
            .safeAreaInset(edge: .bottom) {
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.callout).multilineTextAlignment(.center).padding()
                }
            }
            #else
            .alert(L10n.text("Unable to Open"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button(L10n.text("OK"), role: .cancel) {}
            } message: { Text(failure ?? "") }
            #endif
    }

    private func open() async {
        guard let request, !opening else { return }
        failure = nil
        opening = true
        defer { opening = false; self.request = nil }
        do {
            let details = try await MangaRuntime.shared.details(request.comic.sourceKey, id: request.comic.id)
            guard !Task.isCancelled else { return }
            var chapter = 0, page = 0
            if let picture = request.picture, let start = await ComicFiles.start(at: picture, in: details) {
                (chapter, page) = start
            } else if let progress = MangaStore.shared.progress(details.comic) {
                chapter = details.chapters.firstIndex { $0.id == progress.chapterID } ?? 0
                page = progress.page
            }
            reading = MangaReading(comic: details.comic, chapters: details.chapters, chapter: chapter, page: page, groupEnds: details.groupEnds)
        } catch is CancellationError {
        } catch {
            Diagnostics.shared.failure("comics", "open", error)
            failure = error.mangaMessage
        }
    }
}

/// The comics of this folder read lately, newest first, to pick up where they were left.
struct CloudComicsContinue: View {
    let drive: CloudFilesDrive
    let folder: String
    let open: (MangaComic) -> Void
    @State private var store = MangaStore.shared

    static func reading(_ store: MangaStore, drive: CloudFilesDrive, folder: String) -> [MangaLibrary.Progress] {
        Array(store.history.filter { progress in
            ComicFiles.location(of: progress.comic).map { $0.drive == drive.key && $0.parent == folder } ?? false
        }.prefix(4))
    }

    var body: some View {
        let items = Self.reading(store, drive: drive, folder: folder)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                #if !os(tvOS)
                Text(L10n.text("Continue Reading")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                #endif
                ForEach(items) { progress in
                    Button { open(progress.comic) } label: { CloudComicRow(progress: progress) }
                        #if os(tvOS)
                        .glassRow()
                        #else
                        .buttonStyle(.plain)
                        #endif
                        .accessibilityIdentifier("files.continueComic")
                }
            }
        }
    }
}

/// A comic being read: its cover, title and where reading stopped.
private struct CloudComicRow: View {
    let progress: MangaLibrary.Progress
    #if os(tvOS)
    private let width: CGFloat = 56, titleFont = Font.system(size: 29, weight: .medium), detailFont = Font.system(size: 23)
    #elseif os(macOS)
    private let width: CGFloat = 38, titleFont = Font.system(size: 14), detailFont = Font.system(size: 12)
    #else
    private let width: CGFloat = 46, titleFont = Font.system(size: 17), detailFont = Font.system(size: 14)
    #endif

    var body: some View {
        HStack(spacing: 14) {
            Color.clear.frame(width: width, height: width * 4 / 3)
                .overlay { MangaCover(source: progress.comic.sourceKey, url: progress.comic.cover, title: progress.comic.title) }
                .clipShape(RoundedRectangle(cornerRadius: width * 0.18, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(progress.comic.title).font(titleFont).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                Text(MangaProgressText.short(progress)).font(detailFont).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            Image(systemName: "book.fill").font(detailFont).foregroundStyle(.tint).accessibilityHidden(true)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension CloudFile {
    /// A comic archive, read in the comic reader.
    var isComicArchive: Bool { !isFolder && ComicNames.isArchive(name) }
    /// Named as a comic book: .cbz, .cbr or .cb7.
    var isComicBook: Bool { isComicArchive && (name as NSString).pathExtension.lowercased().hasPrefix("cb") }
}

enum CloudComics {
    /// Whether a folder reads as a comic: it holds pictures, or more than one comic archive (its volumes).
    static func reads(_ files: [CloudFile]) -> Bool {
        files.contains { !$0.isFolder && ComicNames.isImage($0.name) } || files.filter(\.isComicArchive).count > 1
    }
}

/// The folders of Cloud Files kept as comic libraries, on the Manga page: each opens as a shelf of its comics.
/// A library whose drive is no longer in Cloud Files stays listed, so it can still be taken off.
struct CloudComicLibrariesShelf: View {
    let libraries: CloudComicLibraries

    var body: some View {
        if !libraries.libraries.isEmpty {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                SectionHeader(title: L10n.text("Cloud Comic Libraries")).padding(.horizontal, Layout.gutter)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(libraries.libraries) { library in
                        RouteLink { CloudComicLibraryView(library: library) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "books.vertical.fill").foregroundStyle(.orange).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(library.name).lineLimit(1).truncationMode(.middle)
                                    Text(CloudFiles.drive(key: library.drive)?.name ?? library.drive)
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 12)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                            }
                            .padding(.horizontal, Layout.gutter).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        #if os(tvOS)
                        .glassRow()
                        #else
                        .buttonStyle(.plain)
                        #endif
                        .contextMenu {
                            Button(L10n.text("Remove Comic Library"), menuIcon: "trash", role: .destructive) {
                                libraries.remove(library)
                            }
                        }
                        .accessibilityIdentifier("manga.cloudLibrary." + library.name)
                    }
                }
            }
        }
    }
}

/// One kept folder as a comic library: its subfolders and comic archives are the comics, each covered by its
/// first page, and a tap reads it in the comic reader — a subfolder's archives and picture folders are its
/// chapters, as Read as Comic already reads them.
struct CloudComicLibraryView: View {
    let library: CloudComicLibrary
    @State private var files: [CloudFile]?
    @State private var failure: Error?
    @State private var comicRequest: CloudComicRequest?

    private var drive: CloudFilesDrive? { CloudFiles.drive(key: library.drive) }

    /// The library's comics in name order: subfolders and comic archives. Other files are not comics.
    static func comics(_ files: [CloudFile]) -> [CloudFile] {
        files.filter { $0.isFolder || $0.isComicArchive }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            if (failure as? CloudFilesError) == .passwordRequired {
                CloudFolderPassword(name: library.name) { password in await load(password: password) }
            } else if let failure {
                EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"),
                             message: failure.localizedDescription, action: L10n.text("Retry"), fills: files == nil) {
                    Task { await load() }
                }
            }
            if let drive, let files {
                let comics = Self.comics(files)
                if comics.isEmpty {
                    EmptyResults(symbol: "books.vertical", title: L10n.text("No Comics in This Folder"),
                                 message: L10n.text("Put comic archives or folders of pictures in this folder and they show here, covered by their first page."),
                                 fills: true)
                } else {
                    ScrollView {
                        LazyVGrid(columns: MangaLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                            ForEach(comics) { file in
                                Button {
                                    comicRequest = CloudComicRequest(comic: file.isFolder
                                        ? ComicFiles.comic(folder: file.id, name: file.name, in: drive, parent: library.folder)
                                        : ComicFiles.comic(archive: file, in: drive, folder: library.folder))
                                } label: {
                                    CloudComicLibraryCard(file: file, drive: drive, folder: library.folder)
                                }
                                .cardButton()
                                .accessibilityIdentifier("manga.cloudLibrary.comic." + file.name)
                            }
                        }
                        .padding(Layout.gutter)
                        .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
                    }
                    #if os(iOS)
                    .refreshable { await load() }
                    #endif
                }
            } else if failure == nil {
                ProgressView().appControlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background { Backdrop() }
        .screenTitle(library.name)
        .task { if files == nil { await load() } }
        .cloudComicReader($comicRequest)
    }

    private func load(password: String? = nil) async {
        guard let drive else {
            failure = TVError.unsupported(L10n.text("This file's drive is no longer in Cloud Files."))
            return
        }
        do {
            files = try await CloudFiles.list(drive, folder: library.folder, password: password)
            failure = nil
        } catch is CancellationError {
        } catch CloudFilesError.passwordRequired {
            failure = CloudFilesError.passwordRequired
        } catch {
            Diagnostics.shared.failure("comics", "library", error)
            failure = error
        }
    }
}

/// A library comic as a card: its first page as the cover, asked for only while the card is on screen, through
/// the same details the reader opens with, so the cover is the first chapter's first page and nothing is
/// downloaded whole. A comic that cannot be read keeps the plain cover and says why when tapped.
private struct CloudComicLibraryCard: View {
    let file: CloudFile
    let drive: CloudFilesDrive
    let folder: String
    @State private var comic: MangaComic?

    private var bare: MangaComic {
        file.isFolder ? ComicFiles.comic(folder: file.id, name: file.name, in: drive, parent: folder)
                      : ComicFiles.comic(archive: file, in: drive, folder: folder)
    }

    var body: some View {
        MangaCard(comic: comic ?? bare)
            .task(id: file.id) {
                // The cover kept from last time, while the drive still describes
                // the file the same way: its bytes are in the pictures cache, so
                // the card is covered without listing or opening anything.
                if let cover = ComicFiles.keptCover(of: bare, size: file.size, modified: file.modified) {
                    var kept = bare
                    kept.cover = cover
                    comic = kept
                    return
                }
                if let details = try? await MangaRuntime.shared.details(bare.sourceKey, id: bare.id), !Task.isCancelled {
                    comic = details.comic
                    ComicFiles.keepCover(details.comic.cover, of: bare, size: file.size, modified: file.modified)
                }
            }
    }
}
