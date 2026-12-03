#if !os(tvOS)
import PhotosUI
import SwiftUI
import TVCore
import UniformTypeIdentifiers

/// A video picked in Photos (#3847). Photos hands over a copy that is gone once the pick is read, so it is kept in a
/// temporary folder and plays from there as a file opened with the app does: the usual player, with FFmpeg for what
/// AVPlayer can't open. Only the latest pick is kept.
struct PickedVideo: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in PickedVideo(url: try keep(received.file)) }
    }

    static func keep(_ file: URL) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "PhotosVideos", directoryHint: .isDirectory)
        let manager = FileManager.default
        try? manager.removeItem(at: folder)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: file.lastPathComponent)
        // Moved when it can be: a long video is several gigabytes.
        do { try manager.moveItem(at: file, to: copy) } catch { try manager.copyItem(at: file, to: copy) }
        return copy
    }
}

/// From Photos, beside Play a File under Local Files: the system's photo picker, videos only. It runs outside the
/// app, so the app needs no access to the library.
struct PhotosVideoTile: View {
    @Environment(Store.self) private var store
    @Binding var failure: String?
    @State private var item: PhotosPickerItem?
    @State private var copying = false

    var body: some View {
        PhotosPicker(selection: $item, matching: .videos, preferredItemEncoding: .current) {
            ConnectTile(title: L10n.text("From Photos"), status: copying ? L10n.text("Copying…") : "", connected: false, tint: .secondary) {
                GlyphTile(symbol: "k-image-blue", tint: .blue, size: LibraryMetrics.tileIcon)
            }
        }
        .tileButton()
        .disabled(copying)
        .accessibilityIdentifier("sources.playPhotos")
        .onChange(of: item) { _, picked in
            guard let picked else { return }
            item = nil
            copying = true
            Task {
                defer { copying = false }
                do {
                    guard let video = try await picked.loadTransferable(type: PickedVideo.self) else { throw CocoaError(.fileReadNoSuchFile) }
                    failure = nil
                    store.playLocalFile(video.url)
                } catch {
                    Diagnostics.shared.failure("files", "photos video", error)
                    failure = L10n.text("Couldn't read this video from Photos: %@", error.localizedDescription)
                }
            }
        }
    }
}
#endif
