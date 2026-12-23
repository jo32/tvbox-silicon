import SwiftUI
import TVCore

// MARK: Watch Now's holiday row and page

/// The holiday's card on Watch Now: a still frame of the holiday's scene (FestivalAtmosphere.swift) with its artwork and
/// the greeting in metal. It opens the holiday's page.
struct FestivalBanner: View {
    let festival: FestivalFeed.Festival
    var large = false
    /// The leading artwork plays its motion once as the card appears.
    @State private var waving = false

    #if os(tvOS)
    private var metrics: (icon: CGFloat, title: CGFloat, subtitle: CGFloat, height: CGFloat, padding: CGFloat) {
        large ? (110, 58, 28, 260, 44) : (84, 44, 24, 190, 36)
    }
    #else
    private var metrics: (icon: CGFloat, title: CGFloat, subtitle: CGFloat, height: CGFloat, padding: CGFloat) {
        large ? (64, 30, 15, 150, 20) : (50, 23, 13, 110, 16)
    }
    #endif
    #if os(tvOS)
    private static let radius: CGFloat = 28
    #else
    private static let radius: CGFloat = 20
    #endif

    var body: some View {
        card(.still)
            .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Self.radius, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5) }
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .combine)
            .task {
                waving = true
                try? await Task.sleep(for: .milliseconds(1100))
                waving = false
            }
    }

    private func card(_ frame: FestivalFrame) -> some View {
        let m = metrics
        // The ornaments' side of the card.
        let poster = festival.scene?.background(upright: false)?.poster
        let room = poster == nil ? m.height * (large ? 0.95 : 0.8) : m.padding
        return HStack(spacing: m.padding * 0.75) {
            GlyphTile(symbol: festival.style.icons[0], tint: .primary, size: m.icon, bold: true)
                .transformEnvironment(\.iconActive) { $0 = $0 || waving }
            VStack(alignment: .leading, spacing: 4) {
                FestivalTitle(festival: festival, size: m.title, light: frame.light, alignment: .leading)
                if let subtitle = festival.subtitle?.text(), !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: m.subtitle, weight: .medium))
                        .foregroundStyle(Color(festival: festival.colors?.secondaryText) ?? .white.opacity(0.88))
                        .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.white)
        .padding(.leading, m.padding).padding(.trailing, room)
        // The top's snow or garland needs a little more room than the foot.
        .padding(.top, m.padding).padding(.bottom, m.padding * 0.75)
        .frame(maxWidth: .infinity, minHeight: m.height, alignment: .leading)
        .background {
            if let poster {
                // The holiday's own background, still, darker behind the greeting.
                FestivalImage(url: poster, contentMode: .fill)
                    .overlay { LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .leading, endPoint: .trailing) }
            } else {
                FestivalScenery(style: festival.style, frame: frame, ornaments: large ? 4 : 3, room: room)
            }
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
            FestivalPage(festival: festival).onAppear { festivals.markOpened(festival) }
        } else {
            // Only for the moment the holiday ends: the tab goes with it.
            Color.clear.screenBackdrop().screenTitle(AppSection.festival.title)
        }
    }
}

/// The holiday's page, as the Holidays tab or opened from Watch Now's row, laid out as Discover is: a hero as wide as the
/// screen with the holiday's clips (FestivalHero.swift), then rows of its films, its live channels, its songs and the
/// subscriptions it offers. The holiday's weather drifts over all of it, the far flakes behind the rows and a few near
/// ones in front.
struct FestivalPage: View {
    let festival: FestivalFeed.Festival
    @State private var festivals = Festivals.shared
    @State private var motion: FestivalMotion
    @State private var player = FestivalClipPlayer()
    @State private var scroll = FestivalScroll()
    @State private var selection = 0
    @State private var onScreen = false
    #if os(macOS)
    /// Scrolled past the hero's foot: the toolbar's scroll edge comes back.
    @State private var pastHero = false
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    init(festival: FestivalFeed.Festival) {
        self.festival = festival
        _motion = State(initialValue: FestivalMotion(style: festival.weatherStyle ?? festival.style))
    }

    private func overlay(size: CGSize, heroHeight: CGFloat) -> FestivalFeed.Media? {
        let upright = size.height > size.width
        #if os(macOS)
        // Switch back to the shallower artwork when a wide window leaves too little room for the greeting.
        if !upright, let mac = festival.scene?.overlayMac, let aspect = mac.aspect,
           size.width / CGFloat(aspect) <= heroHeight - 180 { return mac }
        #endif
        return festival.scene?.overlay(upright: upright)
    }

    private var heroes: [FestivalFeed.Hero] { festival.heroes ?? [] }
    private var animates: Bool { !reduceMotion && !scenePhase.hidesApp }
    /// The page's clips play: it's on screen and the app in front.
    private var playing: Bool { onScreen && scenePhase == .active }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let heroHeight = DiscoverLayout.heroHeight(width)
            let hero = heroes.indices.contains(selection) ? heroes[selection] : nil
            ZStack(alignment: .top) {
                FestivalHeroBackdrop(festival: festival, hero: hero, player: player, motion: motion, scroll: scroll,
                                     size: CGSize(width: width, height: heroHeight), active: playing, animates: animates,
                                     scenery: !festival.hasOwnBackground)
                if let weather = festival.weatherStyle {
                    FestivalWeather(style: weather, motion: motion, layers: 0...1, animates: animates)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        FestivalHeroPager(festival: festival, heroes: heroes, selection: $selection, player: player, motion: motion)
                            .frame(width: width, height: heroHeight)
                            // The holiday's ornaments hang in over the hero and scroll away with it.
                            .overlay(alignment: .top) {
                                if let overlay = overlay(size: proxy.size, heroHeight: heroHeight) {
                                    FestivalOverlay(media: overlay, width: width, maxHeight: heroHeight, playing: playing, animates: animates)
                                }
                            }
                            .tvFocusSection()
                        FestivalRows(festival: festival)
                    }
                    .padding(.bottom, 28)
                    .modifier(DiscoverScrollReader(space: "festivalScroll"))
                }
                .coordinateSpace(name: "festivalScroll")
                .modifier(DiscoverScrollObserver { value in
                    // Past the hero nothing follows the scroll, so the offset stops there (as Discover's does, #3412).
                    let y = min(value, heroHeight)
                    if scroll.y != y { scroll.y = y }
                    #if os(macOS)
                    let past = heroHeight > 0 && value > heroHeight - 140
                    if pastHero != past { pastHero = past }
                    #endif
                })
                .scrollIndicators(.hidden)
            }
            #if os(macOS)
            // Extend the content inside GeometryReader under the window toolbar as well.
            .ignoresSafeArea(edges: .top)
            #endif
            // The clip for the hero's shape: an upright one on a phone held upright.
            .task(id: hero?.video(upright: heroHeight > width)) { await player.load(hero?.video(upright: heroHeight > width)) }
        }
        .background {
            FestivalBackground(festival: festival, scroll: scroll, playing: playing, animates: animates)
        }
        .overlay {
            if let weather = festival.weatherStyle { FestivalWeather(style: weather, motion: motion, layers: 2...2, animates: animates) }
        }
        .foregroundStyle(Color(festival: festival.colors?.text) ?? .white)
        .tint(Color(festival: festival.colors?.accent))
        .environment(\.colorScheme, .dark)
        .navigationTitle("")
        #if os(tvOS)
        .toolbar(.hidden, for: .navigationBar)
        .ignoresSafeArea()
        #else
        #if os(iOS)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        #endif
        // The hero runs under the status and navigation bars, as Discover's does.
        .ignoresSafeArea(edges: .top)
        #endif
        #if os(macOS)
        .heroUnderToolbar(!pastHero, scheme: .dark)
        #endif
        .musicPlayerInset()
        .onAppear { onScreen = true; motion.start() }
        .onDisappear { onScreen = false; motion.stop(); player.setActive(false) }
        .onChange(of: animates) { _, animates in animates ? motion.start() : motion.stop() }
        .onAppear {
            // Each clip loops until it comes round, then the next one plays.
            player.looped = { [heroes] in
                guard heroes.count > 1 else { return }
                withAnimation(.easeInOut(duration: 0.35)) { selection = (selection + 1) % heroes.count }
            }
        }
    }
}

/// The page under the hero: the holiday's films, live channels, songs and subscriptions, as Discover's rows.
private struct FestivalRows: View {
    let festival: FestivalFeed.Festival
    @Environment(Store.self) private var store
    @State private var festivals = Festivals.shared

    var body: some View {
        let offers = festivals.offers(festival)
        VStack(alignment: .leading, spacing: 30) {
            if let invite = festival.telegramInvite {
                FestivalTelegramInvite(invite: invite)
                    .accessibilityIdentifier("festival.telegramInvite")
                    .padding(.horizontal, DiscoverLayout.gutter)
                    .tvFocusSection()
            }
            if let picks = festival.picks, !picks.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    FestivalHeader(title: L10n.text("Holiday Picks"))
                    #if os(tvOS)
                    WatchNowTVRow { ForEach(picks) { FestivalPickCard(pick: $0) } }
                    #else
                    DiscoverRail(arrowCenter: DiscoverLayout.posterMiddle) {
                        LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                            ForEach(picks) { pick in
                                RouteLink { DiscoverDetailView(item: pick.catalogItem) } label: {
                                    DiscoverTile(item: pick.catalogItem).frame(width: DiscoverLayout.posterWidth)
                                }
                                .tmdbCardButton()
                                .accessibilityIdentifier("festival.pick." + pick.id)
                            }
                        }
                        .padding(.horizontal, DiscoverLayout.gutter)
                    }
                    #endif
                }
                .tvFocusSection()
            }
            if festival.live?.isEmpty == false { FestivalLiveSection(festival: festival) }
            // Music only where the app has its Music section (App Store builds before a subscription don't).
            if let songs = festival.music, !songs.isEmpty, !store.hiddenSections.contains(.music) {
                FestivalMusicSection(songs: songs)
            }
            if !offers.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    FestivalHeader(title: L10n.text("Holiday Subscriptions"))
                    VStack(spacing: 12) { ForEach(offers) { FestivalOfferRow(offer: $0) } }
                        .padding(.horizontal, DiscoverLayout.gutter)
                }
                .tvFocusSection()
            }
        }
    }
}

/// A row's heading, as Discover's.
private struct FestivalHeader: View {
    let title: String
    var trailing: AnyView?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: DiscoverLayout.heading, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            trailing
        }
        .frame(height: DiscoverLayout.headingHeight, alignment: .top)
        .padding(.horizontal, DiscoverLayout.gutter)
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
                    VStack(alignment: .leading, spacing: 0) {
                        FestivalHeader(title: L10n.text("Holiday Live TV"))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.cardMin), spacing: 12)], spacing: 12) {
                            ForEach(channels) { channel in
                                ChannelCard(channel: channel) {
                                    store.watch($0, in: LiveLineup(title: festival.title.text(), channels: channels))
                                }
                            }
                        }
                        .padding(.horizontal, DiscoverLayout.gutter)
                    }
                    .tvFocusSection()
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    FestivalHeader(title: L10n.text("Holiday Live TV"))
                    ProgressView().frame(maxWidth: .infinity, minHeight: 60)
                }
            }
        }
        .task(id: store.liveSources.map(\.id)) { await festivals.findLive(in: store.liveSources) }
    }
}

/// The holiday's songs as a row of covers: Play All, or one and the ones after it. Each is looked for in the catalogs
/// as it comes up.
private struct FestivalMusicSection: View {
    let songs: [FestivalFeed.Song]
    @Environment(Store.self) private var store
    @State private var festivals = Festivals.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FestivalHeader(title: L10n.text("Holiday Music"), trailing: AnyView(playAll))
            #if os(tvOS)
            WatchNowTVRow { covers }
            #else
            DiscoverRail(arrowCenter: DiscoverLayout.posterWidth / 2) {
                LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) { covers }
                    .padding(.horizontal, DiscoverLayout.gutter)
            }
            #endif
        }
        .tvFocusSection()
    }

    @ViewBuilder private var covers: some View {
        ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
            FestivalSongCard(song: song) { festivals.playSongs(songs, from: index, on: store.music) }
        }
    }

    private var playAll: some View {
        Button { festivals.playSongs(songs, from: 0, on: store.music) } label: {
            Label(L10n.text("Play All"), systemImage: "play.fill").font(.system(size: DiscoverLayout.secondary + 1, weight: .semibold))
        }
        #if !os(tvOS)
        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
        #endif
        .accessibilityIdentifier("festival.music.playAll")
    }
}

/// A song's cover with its title and artists under it, as Discover's tiles; while it's being looked for, a spinner on it.
private struct FestivalSongCard: View {
    let song: FestivalFeed.Song
    let play: () -> Void
    @State private var festivals = Festivals.shared
    private var side: CGFloat { DiscoverLayout.posterWidth }

    var body: some View {
        let missing = festivals.missingSongs.contains(song.id)
        Button(action: play) {
            VStack(alignment: .leading, spacing: 0) {
                MusicArtwork(url: festivals.songs[song.id]?.artwork ?? song.cover, size: side)
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 0.5) }
                    .overlay {
                        if festivals.findingSong == song.id {
                            ProgressView().padding(10).glassSurface(.regular, in: Circle())
                        }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(song.title).font(.system(size: DiscoverLayout.caption)).lineLimit(1)
                    Text(missing ? L10n.text("Not found in music sources") : song.artists.joined(separator: " / "))
                        .font(.system(size: DiscoverLayout.secondary)).foregroundStyle(.white.opacity(0.56)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: DiscoverLayout.captionHeight)
            }
            .frame(width: side)
        }
        .cardButton()
        .disabled(missing)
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

/// Holidays: everything about them, on or off. Holiday Themes: whether the app wears a holiday's colours and decorations while it lasts; Holiday Page: where its page goes.
struct HolidayThemesGroup: View {
    @State private var festivals = Festivals.shared

    var body: some View {
        SettingsGroup(footer: footer) {
            #if os(tvOS)
            TVSettingsToggle(title: L10n.text("Holidays"), isOn: $festivals.enabled)
            if festivals.enabled {
                TVSettingsToggle(title: L10n.text("Holiday Themes"), isOn: $festivals.dressesUp)
                Button { festivals.placement = festivals.placement.next } label: {
                    TVSettingsRowLabel(title: L10n.text("Holiday Page"), value: festivals.placement.title)
                }
                .glassRow()
            }
            #else
            Toggle(isOn: $festivals.enabled) {
                FormLabel(symbol: "gift.fill", tint: Brand.rose, title: L10n.text("Holidays"))
            }
            .settingsSwitch()
            .accessibilityIdentifier("colorTheme.holidaysOn")
            if festivals.enabled {
                Toggle(isOn: $festivals.dressesUp) {
                    FormLabel(symbol: "paintpalette.fill", tint: .purple, title: L10n.text("Holiday Themes"))
                }
                .settingsSwitch()
                .accessibilityIdentifier("colorTheme.holidays")
                Picker(selection: $festivals.placement) {
                    ForEach(FestivalPlacement.offered) { Text($0.title).tag($0) }
                } label: {
                    FormLabel(symbol: "dock.rectangle", tint: .gray, title: L10n.text("Holiday Page"))
                }
                .accessibilityIdentifier("colorTheme.holidayPage")
            }
            #endif
        }
    }

    private var footer: String {
        L10n.text("For holidays such as Christmas, New Year and the Spring Festival, the app wears the holiday's colors and decorations while it lasts, then goes back to your theme. Picking a theme below takes the holiday's off until the next one. Holiday Page puts the holiday's live TV, films and music in a Holidays tab, or in a row on Watch Now.")
            + " " + L10n.text("Turn Holidays off to hide all of it.")
    }
}

/// The whole invitation opens the same Telegram group as Settings.
private struct FestivalTelegramInvite: View {
    let invite: FestivalFeed.TelegramInvite
    private let red = Color(red: 0.65, green: 0.09, blue: 0.14)
    #if os(macOS)
    private let panel = Color.black.opacity(0.28)
    private let heading = Color.white
    private let caption = Color.white.opacity(0.87)
    #else
    private let panel = Color(red: 1, green: 0.94, blue: 0.8)
    private var heading: Color { red }
    private let caption = Color(red: 0.08, green: 0.32, blue: 0.23)
    #endif

    var body: some View {
        #if os(tvOS)
        RouteLink { TelegramGroupView() } label: { card }
            .tileButton()
        #else
        Link(destination: Support.telegram) { card }
            .buttonStyle(.plain)
        #endif
    }

    private var card: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                invitation.fixedSize(horizontal: true, vertical: true)
                Spacer(minLength: 0)
                gift
            }
            VStack(alignment: .leading, spacing: 12) {
                invitation
                gift
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var invitation: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(invite.title.text()).font(.headline).foregroundStyle(heading)
            Text(invite.message.text()).font(.subheadline).foregroundStyle(caption)
        }
    }

    private var gift: some View {
        Label(invite.action.text(), systemImage: "gift.fill")
            .font(.subheadline.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(red, in: Capsule())
    }
}
