#if os(iOS) || os(macOS)
import SwiftUI
import WidgetData
import WidgetKit

/// Now Playing: the song, its cover and Previous / Play-Pause / Next, which work without opening the app.
struct WidgetNowPlayingView: View {
    let entry: YingxiaEntry
    let family: WidgetFamily
    @Environment(\.widgetStrings) private var strings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetPalette) private var palette

    private var now: WidgetNowPlaying? { entry.library.nowPlaying }
    private var playing: Bool { now?.isPlaying ?? false }
    private var title: String? {
        if now?.isPrivate == true { return strings.text("Private Listening") }
        return now?.title
    }
    private var subtitle: String? {
        if now?.isPrivate == true { return strings.text("Incognito is on.") }
        return now?.artist
    }
    private var artwork: CGImage? { now?.isPrivate == true ? nil : entry.images[now?.image] }

    var body: some View {
        if !entry.library.features.music {
            WidgetEmptyState(symbol: "play.rectangle.on.rectangle", title: strings.text("Yingxia"), message: strings.text("Open Yingxia"), compact: true)
                .widgetCanvas().widgetURL(WidgetLink.section(.home).url)
        } else {
            switch family {
            #if os(iOS)
            case .accessoryCircular: circular
            case .accessoryRectangular: rectangular
            #endif
            case .systemMedium: medium
            default: small
            }
        }
    }

    private var cover: some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay { WidgetArtwork(image: artwork, title: title ?? "♪", symbol: now?.isPrivate == true ? "eye.slash" : "music.note") }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top) {
                cover.frame(width: 58, height: 58).shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                Spacer(minLength: 0)
                Image(systemName: playing ? "waveform" : "music.note").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(palette.accent(scheme)).widgetAccentable()
            }
            Spacer(minLength: 0)
            labels(titleSize: 14)
            controls(size: 15).padding(.top, 5)
        }
        .privacySensitive()
        .modifier(WidgetSurface(padding: 14) { background })
        .widgetURL(WidgetLink.nowPlaying.url)
    }

    private var medium: some View {
        HStack(spacing: 14) {
            cover.shadow(color: .black.opacity(0.18), radius: 5, y: 2)
            VStack(alignment: .leading, spacing: 2) {
                WidgetHeader(title: strings.text("Now Playing"), symbol: playing ? "waveform" : "music.note")
                Spacer(minLength: 0)
                labels(titleSize: 16)
                if let collection = now?.collection, now?.isPrivate != true, title != nil {
                    Text(collection).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer(minLength: 0)
                controls(size: 18)
            }
        }
        .privacySensitive()
        .modifier(WidgetSurface(padding: 16) { background })
        .widgetURL(WidgetLink.nowPlaying.url)
    }

    @ViewBuilder private func labels(titleSize: CGFloat) -> some View {
        if let title {
            Text(title).font(.system(size: titleSize, weight: .semibold)).lineLimit(family == .systemMedium ? 2 : 1)
            if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
        } else {
            Text(strings.text("Not Playing")).font(.system(size: titleSize, weight: .semibold)).lineLimit(1)
            Text(strings.text("Play your liked songs from here.")).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    /// Previous, Play/Pause and Next; with nothing to resume, Play shuffles the liked songs.
    @ViewBuilder private func controls(size: CGFloat) -> some View {
        HStack(spacing: 0) {
            Button(intent: WidgetPreviousTrackIntent()) { symbol("backward.fill", size: size) }
                .disabled(title == nil)
            Spacer(minLength: 0)
            if title == nil && now?.canPlay != true {
                Button(intent: WidgetPlayLikedIntent(shuffle: true)) { playButton("shuffle", size: size) }
            } else {
                Button(intent: WidgetPlayPauseIntent()) { playButton(playing ? "pause.fill" : "play.fill", size: size) }
            }
            Spacer(minLength: 0)
            Button(intent: WidgetNextTrackIntent()) { symbol("forward.fill", size: size) }
                .disabled(title == nil)
        }
        .buttonStyle(.plain)
    }

    private func symbol(_ name: String, size: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: size, weight: .semibold)).frame(width: size * 2, height: size * 2)
            .contentShape(Rectangle())
    }

    private func playButton(_ name: String, size: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: size, weight: .bold))
            .foregroundStyle(onAccent)
            .frame(width: size * 2.3, height: size * 2.3)
            .background(Circle().fill(palette.accent(scheme)).widgetAccentable())
    }

    private var onAccent: Color {
        let accent = scheme == .dark ? palette.theme.accentDark : palette.theme.accentLight
        return 0.299 * accent.red + 0.587 * accent.green + 0.114 * accent.blue > 0.6 ? Color(white: 0.08) : .white
    }

    /// The theme's canvas, washed with the cover's colours.
    private var background: some View {
        ZStack {
            WidgetCanvas()
            if let artwork {
                Image(decorative: artwork, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .blur(radius: 30).opacity(scheme == .dark ? 0.45 : 0.3)
            }
        }
    }

    #if os(iOS)
    private var circular: some View {
        Button(intent: WidgetPlayPauseIntent()) {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 22, weight: .semibold))
            }
        }
        .buttonStyle(.plain)
        .widgetAccentable()
        .modifier(WidgetSurface(padding: 0) { Color.clear })
    }

    private var rectangular: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Label(strings.text("Now Playing"), systemImage: "music.note").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    .widgetAccentable()
                Text(title ?? strings.text("Not Playing")).font(.headline).lineLimit(1)
                if let subtitle { Text(subtitle).font(.system(size: 13)).lineLimit(1) }
            }
            .privacySensitive()
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(intent: WidgetPlayPauseIntent()) {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 18, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
        }
        .modifier(WidgetSurface(padding: 0) { Color.clear })
        .widgetURL(WidgetLink.nowPlaying.url)
    }
    #endif
}

/// Liked Songs: covers to start from, and Shuffle / Play.
struct WidgetLikedSongsView: View {
    let entry: YingxiaEntry
    let family: WidgetFamily
    @Environment(\.widgetStrings) private var strings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetPalette) private var palette

    private var items: [WidgetItem] { entry.library.items(.likedSongs) }

    var body: some View {
        if !entry.library.features.music {
            WidgetEmptyState(symbol: "play.rectangle.on.rectangle", title: strings.text("Yingxia"), message: strings.text("Open Yingxia"), compact: true)
                .widgetCanvas().widgetURL(WidgetLink.section(.home).url)
        } else if family == .systemLarge, let first = items.first {
            large(first)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    WidgetHeader(title: strings.text("Liked Songs"), symbol: "heart.fill")
                    if family != .systemSmall, !items.isEmpty {
                        Button(intent: WidgetPlayLikedIntent(shuffle: false)) { pill("play.fill", strings.text("Play")) }
                        Button(intent: WidgetPlayLikedIntent(shuffle: true)) { pill("shuffle", strings.text("Shuffle")) }
                    }
                }
                .buttonStyle(.plain)
                if items.isEmpty {
                    WidgetShelfPlaceholder(entry: entry, list: .likedSongs, symbol: "music.note", title: strings.text("No liked songs"),
                                           message: strings.text("Like songs in Music to play them from here."))
                } else {
                    switch family {
                    case .systemSmall: smallBody
                    default: covers
                    }
                }
            }
            .privacySensitive()
            .widgetCanvas(padding: family == .systemSmall ? 14 : 16)
            .widgetURL(family == .systemSmall ? WidgetLink.likedSongs(shuffle: false, profile: entry.library.profile?.profile.id).url : nil)
        }
    }

    private var smallBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The first three covers fanned out, the newest in front.
            Spacer(minLength: 0)
            HStack(spacing: -26) {
                ForEach(Array(items.prefix(3).enumerated()), id: \.element.id) { index, item in
                    WidgetThumb(item: item, images: entry.images, symbol: "music.note", ratio: 1, radius: 8)
                        .frame(width: 62, height: 62)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(palette.canvas(scheme), lineWidth: 2))
                        .zIndex(Double(3 - index))
                }
            }
            .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
            Button(intent: WidgetPlayLikedIntent(shuffle: true)) {
                Label(strings.text("Shuffle"), systemImage: "shuffle").font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity).frame(height: 32)
                    .foregroundStyle(scheme == .dark ? Color.black : .white)
                    .background(Capsule().fill(palette.accent(scheme)).widgetAccentable())
            }
            .buttonStyle(.plain)
        }
    }

    private var covers: some View {
        HStack(alignment: .top, spacing: 10) {
            ForEach(items.prefix(4)) { item in
                Link(destination: item.url ?? WidgetLink.section(.music).url) {
                    VStack(alignment: .leading, spacing: 3) {
                        WidgetThumb(item: item, images: entry.images, symbol: "music.note", ratio: 1, radius: 7)
                        Text(item.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    }
                }
            }
            ForEach(0..<max(0, 4 - items.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Large, as a music app's album page: the latest liked song's cover big beside its name, Play and Shuffle across the
    /// widget, the next songs under them, all over that cover blurred. Six small rows left most of a large widget empty
    /// when only a few songs were liked.
    private func large(_ first: WidgetItem) -> some View {
        let more = Array(items.dropFirst().prefix(2))
        let cover: CGFloat = more.count < 2 ? 150 : 120
        let picture = entry.images[first.image]
        return VStack(alignment: .leading, spacing: 12) {
            WidgetHeader(title: strings.text("Liked Songs"), symbol: "heart.fill")
            Link(destination: first.url ?? WidgetLink.section(.music).url) {
                HStack(alignment: .center, spacing: 14) {
                    WidgetThumb(item: first, images: entry.images, symbol: "music.note", ratio: 1, radius: 12)
                        .frame(width: cover, height: cover)
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(first.title).font(.system(size: 18, weight: .bold)).lineLimit(3)
                        if let artist = first.subtitle {
                            Text(artist).font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 10) {
                Button(intent: WidgetPlayLikedIntent(shuffle: false)) { bigButton("play.fill", strings.text("Play"), filled: true) }
                Button(intent: WidgetPlayLikedIntent(shuffle: true)) { bigButton("shuffle", strings.text("Shuffle"), filled: false) }
            }
            .buttonStyle(.plain)
            ForEach(more) { item in
                Link(destination: item.url ?? WidgetLink.section(.music).url) {
                    WidgetRow(item: item, images: entry.images, symbol: "music.note", ratio: 1, height: 40)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .privacySensitive()
        .modifier(WidgetSurface(padding: 16) {
            ZStack {
                Color(red: 0.08, green: 0.08, blue: 0.12)
                if let picture {
                    Image(decorative: picture, scale: 1).resizable().widgetPicture().aspectRatio(contentMode: .fill)
                        .blur(radius: 40).opacity(0.7)
                }
                LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            }
        })
    }

    private func bigButton(_ symbol: String, _ title: String, filled: Bool) -> some View {
        Label(title, systemImage: symbol).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            .foregroundStyle(filled ? Color.black : .white)
            .frame(maxWidth: .infinity).frame(height: 40)
            .background(Capsule().fill(filled ? Color.white : Color.white.opacity(0.18)))
    }

    private func pill(_ symbol: String, _ title: String) -> some View {
        Image(systemName: symbol).font(.system(size: 11, weight: .bold))
            .frame(width: 30, height: 24)
            .background(Capsule().fill(.primary.opacity(0.1)))
            .accessibilityLabel(title)
    }
}

/// Quick Actions: Search and three sections, the ones this build shows.
struct WidgetQuickActionsView: View {
    let entry: YingxiaEntry
    let family: WidgetFamily
    @Environment(\.widgetStrings) private var strings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetPalette) private var palette

    struct Action: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let link: WidgetLink
    }

    private var actions: [Action] {
        let features = entry.library.features
        var list = [Action(id: "search", title: strings.text("Search"), symbol: "magnifyingglass", link: .section(.search)),
                    Action(id: "live", title: strings.text("Live TV"), symbol: "antenna.radiowaves.left.and.right", link: .section(.live))]
        list.append(features.music ? Action(id: "music", title: strings.text("Music"), symbol: "music.note", link: .section(.music))
                    : Action(id: "discover", title: strings.text("Discover"), symbol: "sparkles.tv", link: .section(.discover)))
        if features.comics {
            list.append(Action(id: "comics", title: strings.text("Comics"), symbol: "book.pages", link: .section(.manga)))
        } else if features.novels {
            list.append(Action(id: "novels", title: strings.text("Novels"), symbol: "text.book.closed", link: .section(.novels)))
        } else {
            list.append(Action(id: "favorites", title: strings.text("Favorites"), symbol: "heart", link: .section(.favorites)))
        }
        return list
    }

    var body: some View {
        Group {
            if family == .systemSmall {
                Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow { button(actions[0]); button(actions[1]) }
                    GridRow { button(actions[2]); button(actions[3]) }
                }
            } else {
                VStack(spacing: 10) {
                    Link(destination: WidgetLink.section(.search).url) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Self.tint("search")).widgetAccentable()
                            Text(strings.text("Search Yingxia")).font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14).frame(height: 38)
                        .background(Capsule().fill(.primary.opacity(0.1)))
                    }
                    HStack(spacing: 10) {
                        ForEach(actions.dropFirst()) { action in
                            Link(destination: action.link.url) { tile(action) }
                        }
                    }
                }
            }
        }
        .widgetCanvas(padding: family == .systemSmall ? 14 : 16)
    }

    private func button(_ action: Action) -> some View {
        Button(intent: WidgetOpenIntent(action.link.url)) { tile(action) }.buttonStyle(.plain)
    }

    /// A coloured tile, as Shortcuts draws them: the symbol at the top, the name at the foot, white on the section's colour.
    /// Grey tiles with a small grey symbol read as empty boxes.
    private func tile(_ action: Action) -> some View {
        let tint = Self.tint(action.id)
        return VStack(alignment: .leading, spacing: 0) {
            Image(systemName: action.symbol).font(.system(size: 18, weight: .semibold)).widgetAccentable()
            Spacer(minLength: 4)
            Text(action.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
        }
        .foregroundStyle(.white)
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: [tint, tint.opacity(0.72)], startPoint: .topLeading, endPoint: .bottomTrailing))
        )
    }

    /// Each section's colour, the same in every size.
    static func tint(_ id: String) -> Color {
        switch id {
        case "search": Color(red: 0.24, green: 0.52, blue: 1.0)
        case "live": Color(red: 0.96, green: 0.33, blue: 0.30)
        case "music": Color(red: 0.98, green: 0.27, blue: 0.47)
        case "discover": Color(red: 0.55, green: 0.38, blue: 0.96)
        case "comics": Color(red: 0.98, green: 0.58, blue: 0.16)
        case "novels": Color(red: 0.13, green: 0.68, blue: 0.62)
        // Favorites: amber, apart from Music's pink beside it.
        default: Color(red: 0.97, green: 0.66, blue: 0.16)
        }
    }
}
#endif
