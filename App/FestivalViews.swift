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

/// The holiday's page: its card, the subscriptions it offers, and all its picks.
struct FestivalPage: View {
    let festival: FestivalFeed.Festival
    @State private var festivals = Festivals.shared

    var body: some View {
        let offers = festivals.offers(festival)
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                FestivalBanner(festival: festival, large: true)
                if !offers.isEmpty {
                    VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                        header(L10n.text("Holiday Subscriptions"))
                        ForEach(offers) { FestivalOfferRow(offer: $0) }
                    }
                    .tvFocusSection()
                }
                if let picks = festival.picks, !picks.isEmpty {
                    VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                        header(L10n.text("Holiday Picks"))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: DiscoverLayout.posterWidth), spacing: DiscoverLayout.spacing, alignment: .top)],
                                  alignment: .leading, spacing: Layout.gridRowSpacing) {
                            ForEach(picks) { FestivalPickCard(pick: $0) }
                        }
                    }
                    .tvFocusSection()
                }
            }
            .pageContainer()
        }
        .scrollIndicators(.hidden)
        .screenBackdrop()
        .screenTitle(festival.title.text())
        .festivalCelebration()
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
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

/// Holiday Themes: whether the app wears a holiday's colours and decorations while it lasts.
struct HolidayThemesGroup: View {
    @State private var festivals = Festivals.shared

    var body: some View {
        SettingsGroup(footer: footer) {
            #if os(tvOS)
            TVSettingsToggle(title: L10n.text("Holiday Themes"), isOn: $festivals.dressesUp)
            #else
            Toggle(isOn: $festivals.dressesUp) {
                FormLabel(symbol: "gift.fill", tint: Brand.rose, title: L10n.text("Holiday Themes"))
            }
            .settingsSwitch()
            .accessibilityIdentifier("colorTheme.holidays")
            #endif
        }
    }

    private var footer: String {
        L10n.text("For holidays such as Christmas, New Year and the Spring Festival, the app wears the holiday's colors and decorations while it lasts, then goes back to your theme. Picking a theme below takes the holiday's off until the next one.")
    }
}
