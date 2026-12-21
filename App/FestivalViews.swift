import SwiftUI
import TVCore

// MARK: Watch Now's holiday row and page

/// The holiday's card: its greeting on its own theme's canvas and ornaments, with its artwork. Shown at the top of Watch
/// Now and on the holiday's page.
struct FestivalBanner: View {
    let festival: FestivalFeed.Festival
    var large = false
    /// The leading artwork plays its motion once as the card appears.
    @State private var waving = false

    #if os(tvOS)
    private var metrics: (icon: CGFloat, small: CGFloat, title: CGFloat, subtitle: CGFloat, height: CGFloat, padding: CGFloat) {
        large ? (110, 64, 56, 28, 240, 44) : (84, 52, 42, 24, 180, 36)
    }
    #else
    private var metrics: (icon: CGFloat, small: CGFloat, title: CGFloat, subtitle: CGFloat, height: CGFloat, padding: CGFloat) {
        large ? (64, 36, 28, 15, 140, 20) : (50, 30, 22, 13, 104, 16)
    }
    #endif
    #if os(tvOS)
    private static let radius: CGFloat = 28
    #else
    private static let radius: CGFloat = 20
    #endif

    var body: some View {
        let icons = festival.style.icons
        let m = metrics
        HStack(spacing: m.padding * 0.75) {
            GlyphTile(symbol: icons[0], tint: .primary, size: m.icon, bold: true)
                .transformEnvironment(\.iconActive) { $0 = $0 || waving }
            VStack(alignment: .leading, spacing: 4) {
                Text(festival.title.text())
                    .font(.system(size: m.title, weight: .bold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.7)
                if let subtitle = festival.subtitle?.text(), !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: m.subtitle)).foregroundStyle(.white.opacity(0.8))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The rest of the holiday's artwork, overlapping a little, as a bunch.
            HStack(spacing: -m.small * 0.2) {
                ForEach(icons.dropFirst(), id: \.self) { GlyphTile(symbol: $0, tint: .primary, size: m.small) }
            }
            #if os(iOS)
            .layoutPriority(-1)
            #endif
        }
        .foregroundStyle(.white)
        .padding(.horizontal, m.padding).padding(.vertical, m.padding * 0.75)
        .frame(maxWidth: .infinity, minHeight: m.height, alignment: .leading)
        .background {
            ZStack {
                ThemeCanvas(palette: ColorTheme(festival.style).palette, dark: true)
                FestivalOrnaments(style: festival.style, dark: true)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Self.radius, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 0.5) }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .task {
            waving = true
            try? await Task.sleep(for: .milliseconds(1100))
            waving = false
        }
    }
}

#if !os(tvOS)
/// Watch Now's holiday row on iPhone, iPad and the Mac: the card, which opens the holiday's page, and its picks.
struct FestivalShelf: View {
    @State private var festivals = Festivals.shared
    /// The page's margin: Discover's on the phone layout; none inside a page that has its own (iPad's grid).
    var gutter = DiscoverLayout.gutter

    var body: some View {
        if let festival = festivals.shelf {
            VStack(alignment: .leading, spacing: 14) {
                RouteLink { FestivalPage(festival: festival) } label: { FestivalBanner(festival: festival) }
                    .tileButton()
                    .padding(.horizontal, gutter)
                    .accessibilityIdentifier("home.festival")
                if let picks = festival.picks, !picks.isEmpty {
                    DiscoverRail {
                        LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                            ForEach(picks) { FestivalPickCard(pick: $0) }
                        }
                        .padding(.horizontal, gutter)
                    }
                }
            }
            .contextMenu { FestivalHideButton() }
        }
    }
}
#else
/// Watch Now's holiday row on Apple TV: the card, which opens the holiday's page, over a row of its picks.
struct FestivalShelf: View {
    @State private var festivals = Festivals.shared

    var body: some View {
        if let festival = festivals.shelf {
            VStack(alignment: .leading, spacing: 0) {
                RouteLink { FestivalPage(festival: festival) } label: { FestivalBanner(festival: festival) }
                    .panelCardButton(cornerRadius: 28)
                    .contextMenu { FestivalHideButton() }
                    .padding(.horizontal, DiscoverLayout.gutter).padding(.vertical, 24)
                    .accessibilityIdentifier("home.festival")
                    .focusSection()
                if let picks = festival.picks, !picks.isEmpty {
                    WatchNowTVRow {
                        ForEach(picks) { FestivalPickCard(pick: $0) }
                    }
                }
            }
        }
    }
}
#endif

/// Hides Watch Now's holiday row until the next holiday.
private struct FestivalHideButton: View {
    var body: some View {
        Button(L10n.text("Hide Holiday Row"), menuIcon: "eye.slash") { Festivals.shared.hideShelf() }
    }
}

/// A pick's cover; it opens Discover's page for the title, which finds it on the viewer's sources.
private struct FestivalPickCard: View {
    let pick: FestivalFeed.Pick
    var body: some View {
        let detail = pick.year.map(String.init) ?? ""
        RouteLink { DiscoverDetailView(item: pick.catalogItem) } label: {
            #if os(tvOS)
            WatchNowTVCover(title: pick.title.text(), detail: detail, poster: pick.poster)
            #else
            WatchNowPhoneCover(title: pick.title.text(), detail: detail, poster: pick.poster)
            #endif
        }
        .cardButton()
        .accessibilityIdentifier("festival.pick." + pick.id)
    }
}

/// The Holidays tab: the page of the holiday on now.
struct FestivalSectionPage: View {
    @State private var festivals = Festivals.shared
    var body: some View {
        if let festival = festivals.current {
            FestivalPage(festival: festival)
        } else {
            // Only for the moment the holiday ends: the tab goes with it.
            Color.clear.screenBackdrop().screenTitle(AppSection.festival.title)
        }
    }
}

/// The holiday's page, as the Holidays tab or opened from Watch Now's row: its card, then the live channels, films and
/// songs it picks, and the subscriptions it offers.
struct FestivalPage: View {
    let festival: FestivalFeed.Festival
    @Environment(Store.self) private var store
    @State private var festivals = Festivals.shared

    var body: some View {
        let offers = festivals.offers(festival)
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                FestivalBanner(festival: festival, large: true)
                if festival.live?.isEmpty == false { FestivalLiveSection(festival: festival) }
                if let picks = festival.picks, !picks.isEmpty {
                    VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                        FestivalHeader(title: L10n.text("Holiday Picks"))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: DiscoverLayout.posterWidth), spacing: DiscoverLayout.spacing, alignment: .top)],
                                  alignment: .leading, spacing: Layout.gridRowSpacing) {
                            ForEach(picks) { FestivalPickCard(pick: $0) }
                        }
                    }
                    .tvFocusSection()
                }
                // Music only where the app has its Music section (App Store builds before a subscription don't).
                if let songs = festival.music, !songs.isEmpty, !store.hiddenSections.contains(.music) {
                    FestivalMusicSection(songs: songs)
                }
                if !offers.isEmpty {
                    VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                        FestivalHeader(title: L10n.text("Holiday Subscriptions"))
                        ForEach(offers) { FestivalOfferRow(offer: $0) }
                    }
                    .tvFocusSection()
                }
            }
            .pageContainer()
        }
        .scrollIndicators(.hidden)
        .screenBackdrop()
        .screenTitle(festival.title.text())
        .musicPlayerInset()
        .festivalCelebration()
    }
}

private struct FestivalHeader: View {
    let title: String
    var body: some View {
        Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
    }
}

/// The holiday's live channels that the viewer's playlists have (or the feed streams itself); they switch through each
/// other in the player, as a playlist's do.
private struct FestivalLiveSection: View {
    let festival: FestivalFeed.Festival
    @Environment(Store.self) private var store
    @State private var festivals = Festivals.shared

    var body: some View {
        Group {
            if let channels = festivals.liveChannels {
                if !channels.isEmpty {
                    VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                        FestivalHeader(title: L10n.text("Holiday Live TV"))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.cardMin), spacing: 12)], spacing: 12) {
                            ForEach(channels) { channel in
                                ChannelCard(channel: channel) {
                                    store.watch($0, in: LiveLineup(title: festival.title.text(), channels: channels))
                                }
                            }
                        }
                    }
                    .tvFocusSection()
                }
            } else {
                VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                    FestivalHeader(title: L10n.text("Holiday Live TV"))
                    ProgressView().frame(maxWidth: .infinity, minHeight: 60)
                }
            }
        }
        .task(id: store.liveSources.map(\.id)) { await festivals.findLive(in: store.liveSources) }
    }
}

/// The holiday's songs: Play All, or one and the ones after it. Each is looked for in the catalogs as it comes up.
private struct FestivalMusicSection: View {
    let songs: [FestivalFeed.Song]
    @Environment(Store.self) private var store
    @State private var festivals = Festivals.shared

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            HStack(alignment: .firstTextBaseline) {
                FestivalHeader(title: L10n.text("Holiday Music"))
                Spacer(minLength: 12)
                Button { festivals.playSongs(songs, from: 0, on: store.music) } label: {
                    Label(L10n.text("Play All"), systemImage: "play.fill")
                }
                #if !os(tvOS)
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                #endif
                .accessibilityIdentifier("festival.music.playAll")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.cardMin), spacing: 12)], spacing: 12) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    FestivalSongRow(song: song) { festivals.playSongs(songs, from: index, on: store.music) }
                }
            }
        }
        .tvFocusSection()
    }
}

private struct FestivalSongRow: View {
    let song: FestivalFeed.Song
    let play: () -> Void
    @State private var festivals = Festivals.shared
    #if os(tvOS)
    private let artwork: CGFloat = 80
    #else
    private let artwork: CGFloat = 50
    #endif

    var body: some View {
        let missing = festivals.missingSongs.contains(song.id)
        Button(action: play) {
            HStack(spacing: 14) {
                MusicArtwork(url: festivals.songs[song.id]?.artwork ?? song.cover, size: artwork)
                    .frame(width: artwork, height: artwork)
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    Text(missing ? L10n.text("Not found in music sources") : song.artists.joined(separator: " / "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if festivals.findingSong == song.id {
                    ProgressView()
                } else if !missing {
                    Image(systemName: "play.fill").font(.callout).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .rowCardButton()
        .disabled(missing)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .contentPanel()
        .opacity(missing ? 0.55 : 1)
        .accessibilityIdentifier("festival.song." + song.title)
    }
}

/// A subscription the holiday offers, with Add: it goes in through Add Subscription, as a typed address would.
private struct FestivalOfferRow: View {
    @Environment(Store.self) private var store
    let offer: FestivalFeed.Offer
    @State private var adding = false
    @State private var added = false
    @State private var failure: String?

    private var subscribed: Bool { added || store.subscriptions.contains { $0.address == offer.url } }

    var body: some View {
        HStack(spacing: 14) {
            GlyphTile(symbol: "k-gift-red", tint: .primary, size: iconSize)
            VStack(alignment: .leading, spacing: 3) {
                Text(offer.name.text()).font(.headline).lineLimit(2)
                if let note = offer.note?.text(), !note.isEmpty {
                    Text(note).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let failure {
                    Text(failure).font(.footnote).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if subscribed {
                Label(L10n.text("Added"), systemImage: "checkmark").labelStyle(.titleAndIcon)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            } else if adding {
                ProgressView()
            } else {
                Button(L10n.text("Add")) { Task { await add() } }
                    #if !os(tvOS)
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                    #endif
                    .accessibilityIdentifier("festival.offer.add")
            }
        }
        .padding(16)
        .contentPanel(cornerRadius: 18)
    }

    #if os(tvOS)
    private let iconSize: CGFloat = 64
    #else
    private let iconSize: CGFloat = 40
    #endif

    private func add() async {
        adding = true; failure = nil
        await store.importSubscription(address: offer.url, name: offer.name.text())
        adding = false
        if let error = store.importError { failure = error } else { added = true }
    }
}

// MARK: Settings › Color Theme

/// Holiday Themes: whether the app wears a holiday's colours and decorations while it lasts; Holiday Page: where its page goes.
struct HolidayThemesGroup: View {
    @State private var festivals = Festivals.shared

    var body: some View {
        SettingsGroup(footer: footer) {
            #if os(tvOS)
            TVSettingsToggle(title: L10n.text("Holiday Themes"), isOn: $festivals.dressesUp)
            Button { festivals.placement = festivals.placement.next } label: {
                TVSettingsRowLabel(title: L10n.text("Holiday Page"), value: festivals.placement.title)
            }
            .glassRow()
            #else
            Toggle(isOn: $festivals.dressesUp) {
                FormLabel(symbol: "gift.fill", tint: Brand.rose, title: L10n.text("Holiday Themes"))
            }
            .settingsSwitch()
            .accessibilityIdentifier("colorTheme.holidays")
            Picker(selection: $festivals.placement) {
                ForEach(FestivalPlacement.allCases) { Text($0.title).tag($0) }
            } label: {
                FormLabel(symbol: "dock.rectangle", tint: .gray, title: L10n.text("Holiday Page"))
            }
            .accessibilityIdentifier("colorTheme.holidayPage")
            #endif
        }
    }

    private var footer: String {
        L10n.text("For holidays such as Christmas, New Year and the Spring Festival, the app wears the holiday's colors and decorations while it lasts, then goes back to your theme. Picking a theme below takes the holiday's off until the next one. Holiday Page puts the holiday's live TV, films and music in a Holidays tab, or in a row on Watch Now.")
    }
}
