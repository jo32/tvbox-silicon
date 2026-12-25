import SwiftUI
import TVCore

// What Apple Music's catalog adds to the music pages (AppleMusicCatalog): an artist's picture, genres and notes, an
// album's notes, release date, label and genres. Shown only when Apple Music has the artist or album; the pages look
// as before otherwise.

/// Notes a few lines long, the rest on a tap (or a click, or Select on Apple TV).
struct MusicNotes: View {
    let text: String
    @State private var expanded = false
    var body: some View {
        Button { withAnimation(.smooth) { expanded.toggle() } } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    .lineLimit(expanded ? nil : 4)
                    .fixedSize(horizontal: false, vertical: true)
                if text.count > 80 { Text(L10n.text(expanded ? "Show Less" : "More")).font(.callout.weight(.semibold)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Where the facts came from, and the way to Apple Music's own page where a browser can open it.
struct MusicAppleCredit: View {
    let url: URL?
    var body: some View {
        HStack(spacing: 8) {
            Text(L10n.text("Info from Apple Music"))
            #if !os(tvOS)
            if let url { Link(L10n.text("Open in Apple Music"), destination: url) }
            #endif
        }
        .font(.caption).foregroundStyle(.tertiary)
    }
}

/// The artist's genres and notes, after their songs and albums; their picture is at the page's head (#7269).
struct MusicAppleArtistAbout: View {
    let artist: AppleMusicCatalog.Artist

    static func shows(_ artist: AppleMusicCatalog.Artist) -> Bool { artist.notes != nil || !artist.genres.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("About")).font(.title3.weight(.bold))
            if !artist.genres.isEmpty {
                Text(artist.genres.prefix(3).joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
            }
            if let notes = artist.notes { MusicNotes(text: notes) }
            MusicAppleCredit(url: artist.url)
        }
        .padding(.top, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An album's notes and facts, after its songs.
struct MusicAppleAlbumAbout: View {
    let album: AppleMusicCatalog.Album

    static func shows(_ album: AppleMusicCatalog.Album) -> Bool { album.notes != nil || album.label != nil || album.released != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("About")).font(.title3.weight(.bold))
            if let notes = album.notes { MusicNotes(text: notes) }
            ForEach(facts, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
            if let copyright = album.copyright { Text(copyright).font(.footnote).foregroundStyle(.tertiary) }
            MusicAppleCredit(url: album.url)
        }
        .padding(.top, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var facts: [String] {
        [album.released.map { L10n.text("Released %@", Self.date($0)) }, album.label, album.genres.isEmpty ? nil : album.genres.joined(separator: " · ")]
            .compactMap { $0 }
    }

    /// Apple's `2003-07-31` as the viewer writes dates; a year alone stays a year.
    static func date(_ text: String) -> String {
        guard let date = try? Date(text, strategy: Date.ISO8601FormatStyle().year().month().day()) else { return text }
        return date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: L10n.locale))
    }
}

/// A cover drawn large (an album's head, Now Playing), sharpened with Apple Music's copy when its catalog has the same
/// album: Apple serves covers at any size, where QQ Music's stop at 800 pixels and other sources' are smaller (#3184).
/// The source's cover shows at once and Apple's replaces it once loaded, so it never goes blank in between. Rows don't
/// look covers up: that would be a request for every song on the screen.
struct MusicLargeArtwork: View {
    enum Lookup: Hashable {
        /// The cover of the album Apple Music's catalog matched (`AppleMusicCatalog.Album.artwork`).
        case album(String?)
        /// The song's album's cover, looked up when it shows (`AppleMusicCatalog.cover(for:)`).
        case song(MusicTrack?)
    }
    let url: URL?
    let lookup: Lookup
    var size: CGFloat?
    var symbol = "music.note"
    var cornerRadius: CGFloat?
    var fades = false
    @Environment(\.displayScale) private var displayScale
    /// Apple's loaded copy stands for both the source cover and the lookup that found it. Different songs can have
    /// the same source URL (or no source URL at all); neither permits showing the previous song's Apple Music copy.
    @State private var sharp: (identity: Identity, copy: URL)?

    private struct Identity: Hashable { let url: URL?, lookup: Lookup }
    private struct Request: Hashable { let identity: Identity, side: Int }

    var body: some View {
        let identity = Identity(url: url, lookup: lookup)
        let copy = sharp.flatMap { $0.identity == identity ? $0.copy : nil }
        let side = MusicArtwork.side(size.map { $0 * displayScale })
        let request = Request(identity: identity, side: side)
        MusicArtwork(url: copy ?? url, size: size, symbol: symbol, cornerRadius: cornerRadius, fades: fades)
            .task(id: request) {
                guard let copy = AppleMusicCatalog.artwork(await template(for: request.identity.lookup), side: request.side),
                      await PosterPalette.preload(copy, pixels: request.side), !Task.isCancelled else { return }
                // A resize can keep the loaded copy of the same identity while its new size is preloaded.
                sharp = (request.identity, copy)
            }
    }

    private func template(for lookup: Lookup) async -> String? {
        switch lookup {
        case .album(let template): return template
        case .song(let track): return if let track { await AppleMusicCatalog.shared.cover(for: track) } else { nil }
        }
    }
}
