import SwiftUI
import TVCore

// Liked artists (#5389): Like on an artist's page keeps them in Liked Artists on the Music page, newest first, one tap
// from their songs. They follow the listener to their other devices with iCloud, as liked songs do.

/// Like or Unlike on an artist's page, beside Play and Shuffle.
struct MusicArtistLikeButton: View {
    @Environment(Store.self) private var store
    let name: String
    /// Their picture from the catalog, kept for Liked Artists.
    var artwork: URL?

    var body: some View {
        let on = store.favorites.contains(artist: name)
        Button {
            store.favorites.toggle(artist: MusicLikedArtist(name: name, artwork: artwork))
        } label: {
            Label(L10n.text(on ? "Unlike" : "Like"), systemImage: on ? "heart.fill" : "heart")
                .labelStyle(.iconOnly)
                .foregroundStyle(on ? AnyShapeStyle(Brand.rose) : AnyShapeStyle(.primary))
                .contentTransition(.symbolEffect(.replace))
        }
        .help(L10n.text(on ? "Unlike" : "Like"))
        .accessibilityLabel(on ? L10n.text("Remove %@ from favorites", name) : L10n.text("Add %@ to favorites", name))
        .accessibilityIdentifier("music.artist.like")
    }
}

/// The way to Liked Artists from the Music page, as Liked Songs and Liked Albums & Playlists are.
struct MusicLikedArtistsLink: View {
    let count: Int

    var body: some View {
        RouteLink { MusicLikedArtistsView() } label: {
            HStack(spacing: MusicLayout.gap) {
                Image(systemName: "music.mic")
                    .font(.system(size: MusicLayout.art * 0.42, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: MusicLayout.art, height: MusicLayout.art)
                    .background(Brand.rose.gradient, in: RoundedRectangle(cornerRadius: MusicLayout.art * 0.3, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(MusicLikedArtistsView.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(MusicCount.artists(count)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .glassRow()
        .accessibilityIdentifier("music.likedArtists")
    }
}

/// The artists liked from their pages, newest first. Each opens their songs; Unlike from the row's heart or menu.
struct MusicLikedArtistsView: View {
    @Environment(Store.self) private var store

    static var title: String { L10n.text("Liked Artists") }

    var body: some View {
        let artists = store.favorites.musicArtists
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                #if os(macOS)
                Text(Self.title).font(.largeTitle.weight(.bold)).padding(.bottom, 20)
                #endif
                if artists.isEmpty {
                    EmptyResults(symbol: "music.mic", title: L10n.text("No Liked Artists"),
                                 message: L10n.text("Like an artist on their page, and they wait here."))
                }
                ForEach(artists) { MusicLikedArtistRow(artist: $0) }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(Self.title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
    }
}

private struct MusicLikedArtistRow: View {
    @Environment(Store.self) private var store
    let artist: MusicLikedArtist

    var body: some View {
        #if os(tvOS)
        link
        #else
        HStack(spacing: 4) {
            link
            Button { store.favorites.toggle(artist: artist) } label: {
                Image(systemName: "heart.fill")
                    .font(.system(size: 17, weight: .medium)).foregroundStyle(Brand.rose)
                    .frame(width: 36, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(L10n.text("Unlike"))
            .accessibilityLabel(L10n.text("Remove %@ from favorites", artist.name))
        }
        #endif
    }

    private var link: some View {
        RouteLink { MusicArtistView(name: artist.name) } label: {
            HStack(spacing: MusicLayout.gap) {
                MusicArtwork(url: artist.artwork, size: MusicLayout.art, symbol: "music.mic", cornerRadius: MusicLayout.art / 2)
                Text(ContentText.display(artist.name)).font(.headline).lineLimit(1).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .glassRow()
        .contextMenu {
            Button(role: .destructive) { store.favorites.toggle(artist: artist) } label: {
                Label(L10n.text("Unlike"), systemImage: "heart.slash")
            }
        }
    }
}
