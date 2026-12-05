import SwiftUI
import TVCore
import UniformTypeIdentifiers

#if !os(tvOS)
/// Watch Now's Local Files row: Play a File…, and the folders on this device.
///
/// The Sources tab keeps the same places (#2755), but a viewer who has a video in Files or on a drive attached to the
/// Mac starts in Watch Now, so the way to it belongs here too: a folder opens in Cloud Files, and the file picked plays
/// at once and stays in Continue Watching, as a file opened with the app does. Nothing is copied.
struct WatchNowLocalFiles: View {
    @Environment(Store.self) private var store
    /// The folders to show, read again when the page comes on screen: one added in Sources is here on the way back.
    @State private var folders: [LocalFolder] = LocalFolders.folders()
    @State private var picking = false

    var body: some View {
        LazyVGrid(columns: Layout.cardColumns, spacing: Layout.cardSpacing) {
            Button { picking = true } label: {
                ConnectTile(title: L10n.text("Play a File"), status: "", connected: false, tint: .cyan) {
                    GlyphTile(symbol: "k-play-cyan", tint: .cyan, size: LibraryMetrics.tileIcon)
                }
            }
            .tileButton()
            .accessibilityIdentifier("home.localFiles.play")
            ForEach(folders) { folder in
                let drive = CloudFilesDrive.local(folder)
                RouteLink { CloudFolderView(drive: drive, folder: drive.root, name: folder.name) } label: {
                    ConnectTile(title: folder.name, status: Self.place(of: folder), connected: false, tint: drive.tint) {
                        GlyphTile(symbol: folder.bookmark == nil ? "k-smartphone-blue" : "k-folder-blue", tint: drive.tint, size: LibraryMetrics.tileIcon)
                    }
                }
                .tileButton()
                .accessibilityIdentifier("home.localFiles." + folder.name)
            }
        }
        .task { folders = LocalFolders.folders() }
        // What the Sources tab's Play a File picks: anything it may play, which includes MKV, AVI and disc images
        // (CloudFilesDrive.local decides, and says why a file it can't play didn't open).
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audiovisualContent, .data]) { result in
            guard case .success(let url) = result else { return }
            store.playLocalFile(url)
        }
    }

    /// Where a folder is, under its name, as the Sources tab says it.
    private static func place(of folder: LocalFolder) -> String {
        #if os(iOS)
        // A sandbox path means nothing to the viewer; iCloud Drive's does have a name.
        if folder.bookmark == nil { return L10n.text("On This Device") }
        return folder.path.contains("/Mobile Documents/") ? L10n.text("iCloud Drive") : ""
        #else
        return (folder.path as NSString).abbreviatingWithTildeInPath
        #endif
    }
}
#endif
