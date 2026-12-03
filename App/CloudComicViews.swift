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
            .alert(L10n.text("Unable to Open"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button(L10n.text("OK"), role: .cancel) {}
            } message: { Text(failure ?? "") }
    }

    private func open() async {
        guard let request, !opening else { return }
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
            reading = MangaReading(comic: details.comic, chapters: details.chapters, chapter: chapter, page: page)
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
                .overlay { MangaCover(source: progress.comic.sourceKey, url: progress.comic.cover) }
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
