import SwiftUI
import TVCore

/// The comics at the top of a source's page: one across the whole top, or a fan of covers. Off shows neither.
enum MangaFeaturedStyle: String, CaseIterable, Identifiable {
    case hero, cards, off
    static let key = "manga.featuredStyle"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .hero: L10n.text("Full-Width Cover")
        case .cards: L10n.text("Cover Flow")
        case .off: L10n.text("Off")
        }
    }
    var symbol: String {
        switch self {
        case .hero: "rectangle.portrait"
        case .cards: "square.stack"
        case .off: "eye.slash"
        }
    }
}

struct MangaFeaturedPicker: View {
    @StoredSetting(MangaFeaturedStyle.key) private var style = MangaFeaturedStyle.hero
    var body: some View {
        Picker(L10n.text("Featured Comics"), selection: $style) {
            ForEach(MangaFeaturedStyle.allCases) { Label($0.title, menuIcon: $0.symbol).tag($0) }
        }
        .pickerStyle(.inline)
    }
}

/// The colour of the cover on show, which the page under it takes.
@MainActor @Observable final class MangaFeaturedTint { var tint: MangaTint? }

/// The page's canvas with a cover's colour washing down from its top.
struct MangaTintedBackdrop: View {
    let tint: MangaTint?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            Backdrop()
            if let tint {
                let color = tint.page(scheme)
                LinearGradient(stops: [.init(color: color, location: 0), .init(color: color.opacity(0.85), location: 0.45), .init(color: color.opacity(0), location: 0.95)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
        }
        .animation(.easeInOut(duration: 0.5), value: tint)
        .accessibilityHidden(true)
    }
}

struct MangaFeatured: View {
    let comics: [MangaComic]
    let style: MangaFeaturedStyle
    /// The page's width, and how far its bars reach over its top: the hero runs up under them.
    let width: CGFloat
    let above: CGFloat
    let page: MangaFeaturedTint
    @State private var current: String?
    /// What a comic's own page says about it, asked for only once its cover has been on show for a moment.
    @State private var told: [String: Told] = [:]
    private struct Told { var status: String?; var blurb: String }
    #if os(tvOS)
    @FocusState private var focused: String?
    #endif
    @Environment(\.colorScheme) private var scheme

    private var index: Int { comics.firstIndex { $0.identity == current } ?? 0 }
    private var shown: MangaComic? { comics.indices.contains(index) ? comics[index] : nil }

    var body: some View {
        VStack(spacing: 14) {
            #if os(tvOS)
            flow
            #else
            if style == .hero { hero } else { flow }
            #endif
            dots
        }
        .onAppear { if current == nil { current = comics.first?.identity } }
        .onChange(of: comics.map(\.identity)) { old, ids in
            // A fresh answer in another order: still on the first cover, it stays the first.
            if current == old.first { current = ids.first } else if current.map({ !ids.contains($0) }) ?? true { current = ids.first }
        }
        .task(id: shown?.identity) { await settle() }
        #if DEBUG
        // `-qaMangaFeature <n>`: goes to the nth featured comic.
        .task {
            guard let at = UserDefaults.standard.string(forKey: "qaMangaFeature").flatMap({ Int($0) }) else { return }
            try? await Task.sleep(for: .seconds(4))
            if comics.indices.contains(at) { withAnimation(ContinuousMotion.settle) { current = comics[at].identity } }
        }
        #endif
    }

    /// The page takes the cover's colour at once, its words after the viewer has stayed with it: turning through covers
    /// asks a source for nothing.
    private func settle() async {
        guard let comic = shown else { return }
        if let tint = await MangaTints.tint(comic), !Task.isCancelled { page.tint = tint }
        guard told[comic.identity] == nil else { return }
        try? await Task.sleep(for: .seconds(1.2))
        guard !Task.isCancelled, !(MangaStore.shared.throttledUntil.map { $0 > Date() } ?? false),
              let details = try? await MangaRuntime.shared.details(comic.sourceKey, id: comic.id), !Task.isCancelled else { return }
        let blurb = details.comic.description.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        withAnimation(.easeOut(duration: 0.3)) {
            told[comic.identity] = Told(status: details.facts.status.map { MangaStatus.text($0.value) }, blurb: ContentText.display(blurb))
        }
    }

    /// This source tells nothing about its comics.
    private var blurbless: Bool { !told.isEmpty && told.values.allSatisfy(\.blurb.isEmpty) }

    /// Title, "status · author", and two lines of what it is about. As tall with or without them.
    private func words(_ comic: MangaComic, leading: Bool = false, low: Bool = false) -> some View {
        let told = told[comic.identity]
        let facts = [told?.status, comic.subtitle.isEmpty ? nil : comic.subtitle].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: leading ? .leading : .center, spacing: Self.wordGap) {
            Text(ContentText.display(comic.title)).font(leading ? .largeTitle.weight(.bold) : Self.titleFont).lineLimit(2).minimumScaleFactor(0.8)
            Text(facts.isEmpty ? " " : facts).font(Self.factFont).foregroundStyle(.secondary).lineLimit(1)
            if let blurb = told?.blurb, !blurb.isEmpty { Text(blurb).font(Self.blurbFont).foregroundStyle(.secondary).lineLimit(leading ? 4 : 2) }
        }
        .multilineTextAlignment(leading ? .leading : .center)
        // As tall for every comic, so turning through them moves nothing under it.
        .frame(height: leading ? nil : Self.wordRoom - (blurbless ? Self.blurbRoom : 0), alignment: low ? .bottom : .top)
    }
    #if os(tvOS)
    private static let titleFont = Font.system(size: 40, weight: .bold), factFont = Font.system(size: 25, weight: .medium), blurbFont = Font.system(size: 25), wordGap: CGFloat = 8, wordRoom: CGFloat = 210, blurbRoom: CGFloat = 62
    #else
    private static let titleFont = Font.title2.weight(.bold), factFont = Font.footnote.weight(.medium), blurbFont = Font.footnote, wordGap: CGFloat = 5, wordRoom: CGFloat = 122, blurbRoom: CGFloat = 34
    #endif

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(comics.indices, id: \.self) { at in
                Capsule().fill(.primary.opacity(at == index ? 0.75 : 0.2)).frame(width: at == index ? 16 : 6, height: 6)
            }
        }
        .animation(ContinuousMotion.highlight, value: index)
        .accessibilityHidden(true)
    }

    // MARK: Full width

    #if !os(tvOS)
    private var wide: Bool { width >= 640 }
    private var heroHeight: CGFloat { wide ? min(520, max(400, width * 0.42)) + above : (width * 1.3).rounded() }

    private var hero: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(Array(comics.enumerated()), id: \.element.identity) { at, comic in
                    RouteLink { MangaDetailView(comic: comic) } label: { slide(comic, near: abs(at - index) <= 1) }
                        .buttonStyle(.plain)
                        .frame(width: width)
                        .id(comic.identity)
                        .accessibilityIdentifier("manga.featured")
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.never)
        .frame(height: heroHeight + (wide ? 0 : 74))
        .overlay(alignment: .bottomTrailing) { if width >= 960 { coming } }
        .padding(.top, -above)
        #if os(macOS)
        .overlay { arrows }
        #endif
    }

    private static let comingWidth: CGFloat = 96
    /// The next covers, small, at the far end of a wide page. One tapped comes to the front.
    private var coming: some View {
        let next = Array(comics.dropFirst(index + 1).prefix(3))
        return HStack(spacing: 14) {
            ForEach(next, id: \.identity) { comic in
                Button { withAnimation(ContinuousMotion.settle) { current = comic.identity } } label: {
                    MangaCover(source: comic.sourceKey, url: comic.cover)
                        .frame(width: Self.comingWidth, height: Self.comingWidth * 1.5)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(comic.title)
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(ContinuousMotion.settle, value: index)
        .padding(.trailing, DiscoverLayout.gutter + 28).padding(.bottom, 32)
    }

    @ViewBuilder private func slide(_ comic: MangaComic, near: Bool) -> some View {
        if wide {
            // Too wide to fill with a portrait cover: its colours across the top, the cover itself beside its words.
            ZStack(alignment: .bottomLeading) {
                MangaFeatureCover(comic: comic, near: near, soft: true)
                    .frame(width: width, height: heroHeight)
                    .mask { LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.7), location: 0.55), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
                HStack(alignment: .bottom, spacing: 28) {
                    let high = heroHeight - above - 40
                    MangaFeatureCover(comic: comic, near: near).frame(width: high / 1.5, height: high)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                    words(comic, leading: true).frame(maxWidth: 560, alignment: .leading).padding(.bottom, 12)
                        .padding(.trailing, width >= 960 ? Self.comingWidth * 3 + 56 : 0)
                }
                .padding(.horizontal, DiscoverLayout.gutter + 28).padding(.bottom, 20)
            }
            .contentShape(Rectangle())
        } else {
            MangaFeatureCover(comic: comic, near: near)
                .frame(width: width, height: heroHeight)
                .overlay(alignment: .top) {
                    // The clock and the bar's buttons stay readable over a light cover.
                    LinearGradient(colors: [.black.opacity(0.28), .clear], startPoint: .top, endPoint: .bottom).frame(height: above + 24)
                }
                .mask { LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.6), .init(color: .clear, location: 0.93)], startPoint: .top, endPoint: .bottom) }
                .frame(maxHeight: .infinity, alignment: .top)
                .overlay(alignment: .bottom) { words(comic, low: true).padding(.horizontal, 28) }
                .contentShape(Rectangle())
        }
    }
    #endif

    #if os(macOS)
    /// A mouse has no swipe.
    private var arrows: some View {
        HStack {
            arrow("chevron.left", L10n.text("Previous"), to: index - 1)
            Spacer()
            arrow("chevron.right", L10n.text("Next"), to: index + 1)
        }
        .padding(.horizontal, 10)
    }
    private func arrow(_ symbol: String, _ name: String, to at: Int) -> some View {
        Button { withAnimation(ContinuousMotion.settle) { current = comics[at].identity } } label: {
            Image(systemName: symbol).font(.headline).frame(width: 34, height: 34).glassSurface(.regular.interactive(), in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(name)
        .opacity(comics.indices.contains(at) ? 1 : 0).disabled(!comics.indices.contains(at))
    }
    #endif

    // MARK: Cover flow

    #if os(tvOS)
    private var cardWidth: CGFloat { 280 }
    #else
    private var cardWidth: CGFloat { width >= 640 ? 220 : min(230, (width * 0.5).rounded()) }
    #endif

    /// The cover in the middle stands in front; its neighbours tuck in behind it, smaller and turned a little.
    private var flow: some View {
        VStack(spacing: 16) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(comics.enumerated()), id: \.element.identity) { at, comic in
                        card(comic, at: at)
                            .frame(width: cardWidth, height: cardWidth * 1.5)
                            .zIndex(-Double(abs(at - index)))
                            .id(comic.identity)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, max(0, (width - cardWidth) / 2), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $current, anchor: .center)
            .scrollIndicators(.never)
            .scrollClipDisabled()
            .frame(height: cardWidth * 1.5)
            #if os(macOS)
            .overlay { arrows }
            #endif
            if let shown {
                words(shown).padding(.horizontal, 28).frame(maxWidth: 640)
                    .id(shown.identity).transition(.opacity)
            }
        }
        #if os(tvOS)
        .padding(.top, 34)
        #else
        .padding(.top, 10)
        #endif
        .animation(.easeInOut(duration: 0.25), value: shown?.identity)
        #if os(tvOS)
        .onChange(of: focused) { _, id in if let id { withAnimation(ContinuousMotion.settle) { current = id } } }
        .focusSection()
        #endif
    }

    @ViewBuilder private func card(_ comic: MangaComic, at: Int) -> some View {
        #if os(tvOS)
        RouteLink { MangaDetailView(comic: comic) } label: {
            Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit).overlay { MangaCover(source: comic.sourceKey, url: comic.cover) }
        }
        .cardButton()
        .focused($focused, equals: comic.identity)
        .scaleEffect(at == index ? 1 : 0.84)
        .animation(ContinuousMotion.settle, value: index)
        #else
        // The scroll view measures from inside its margins, so a card in the middle starts at zero there.
        // A cover at the side comes to the middle; the one in the middle opens.
        let face = MangaFeatureCover(comic: comic, near: abs(at - index) <= 1)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
            .contentShape(Rectangle())
        let own = cardWidth, flat = ContinuousMotion.reduced
        Group {
            if at == index {
                RouteLink { MangaDetailView(comic: comic) } label: { face }
            } else {
                Button { withAnimation(ContinuousMotion.settle) { current = comic.identity } } label: { face }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(comic.title)
        .accessibilityIdentifier("manga.featured")
        .visualEffect { content, proxy in
            let away = (proxy.frame(in: .scrollView(axis: .horizontal)).midX - own / 2) / own
            let near = max(-2.5, min(2.5, away))
            return content
                .scaleEffect(1 - min(abs(near), 2) * 0.13)
                .rotation3DEffect(.degrees(flat ? 0 : -near * 14), axis: (0, 1, 0), perspective: 0.5)
                .offset(x: -near * own * 0.42)
                .opacity(abs(away) > 2.4 ? 0 : 1)
        }
        #endif
    }
}

#if !os(tvOS)
/// A featured cover: the list's thumbnail at once, then the picture as sharp as it is large while it is on show or next to it.
private struct MangaFeatureCover: View {
    let comic: MangaComic
    let near: Bool
    /// Only its colours, stretched.
    var soft = false
    @State private var sharp: CGImage?
    @State private var glow: CGImage?
    var body: some View {
        Color.clear.overlay {
            if soft {
                if let glow { Image(decorative: glow, scale: 1).resizable().interpolation(.high).scaledToFill() }
            } else {
                ZStack {
                    MangaCover(source: comic.sourceKey, url: comic.cover)
                    if let sharp { Image(decorative: sharp, scale: 1).resizable().scaledToFill().transition(.opacity) }
                }
            }
        }
        .clipped()
        .task(id: near) {
            if soft {
                if glow == nil, let image = await MangaCover.image(source: comic.sourceKey, url: comic.cover) { glow = MangaDetailBackdrop.glow(image) }
                return
            }
            guard near else { sharp = nil; return }
            guard sharp == nil, let image = await MangaCover.sharp(source: comic.sourceKey, url: comic.cover, width: 1200), !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { sharp = image }
        }
    }
}
#endif
