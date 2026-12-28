import CoreImage
import CoreImage.CIFilterBuiltins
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
    @StoredSetting private var style: MangaFeaturedStyle
    private let title: String
    init(key: String = MangaFeaturedStyle.key, standard: MangaFeaturedStyle = .hero, title: String = L10n.text("Featured Comics")) {
        _style = StoredSetting(wrappedValue: standard, key)
        self.title = title
    }
    var body: some View {
        Picker(title, selection: $style) {
            ForEach(MangaFeaturedStyle.allCases) { Label($0.title, menuIcon: $0.symbol).tag($0) }
        }
        .pickerStyle(.inline)
    }
}

/// The colour of the cover on show, which the page under it takes.
@MainActor @Observable final class MangaFeaturedTint {
    var tint: MangaTint?
    /// Under a wide page's scene the whole page is the picture's main colour, as Discover's is.
    var scene: MangaTint?
}

/// The page's canvas with a cover's colour washing down from its top.
struct MangaTintedBackdrop: View {
    let tint: MangaTint?
    var scene: MangaTint?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            Backdrop()
            if tint != nil, let scene {
                scene.scene(scheme).ignoresSafeArea()
            } else if let tint {
                let color = tint.page(scheme)
                LinearGradient(stops: [.init(color: color, location: 0), .init(color: color.opacity(0.85), location: 0.45), .init(color: color.opacity(0), location: 0.95)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
        }
        .animation(.easeInOut(duration: 0.5), value: tint)
        .animation(.easeInOut(duration: 0.5), value: scene)
        .accessibilityHidden(true)
    }
}

struct MangaFeatured: View {
    let comics: [ShelfVolume]
    let style: MangaFeaturedStyle
    /// The page's width, and how far its bars reach over its top: the hero runs up under them.
    let width: CGFloat
    let above: CGFloat
    let page: MangaFeaturedTint
    /// A book's page, and what it says about itself: asked of its source only when the list told nothing.
    let destination: (ShelfVolume) -> AnyView
    let tell: (ShelfVolume) async -> Told?
    @State private var current: String?
    /// What a comic's own page says about it, asked for only once its cover has been on show for a moment.
    @State private var told: [String: Told] = [:]
    struct Told { var status: String?; var blurb: String }
    @State private var scores: [String: RatingValue] = [:]
    @State private var sceneTints: [String: MangaTint] = [:]
    #if os(tvOS)
    @FocusState private var focused: String?
    #endif
    @Environment(\.colorScheme) private var scheme

    private var index: Int { comics.firstIndex { $0.id == current } ?? 0 }
    private var shown: ShelfVolume? { comics.indices.contains(index) ? comics[index] : nil }

    var body: some View {
        VStack(spacing: 14) {
            #if os(tvOS)
            flow
            #else
            if inScene { scenes } else if style == .hero { hero } else { flow }
            #endif
            #if !os(tvOS)
            if !inScene { dots }
            #else
            dots
            #endif
        }
        .onAppear { if current == nil { current = comics.first?.id } }
        .onChange(of: comics.map(\.id)) { old, ids in
            // A fresh answer in another order: still on the first cover, it stays the first.
            if current == old.first { current = ids.first } else if current.map({ !ids.contains($0) }) ?? true { current = ids.first }
        }
        .task(id: shown?.id) { await settle() }
        #if !os(tvOS)
        .task(id: inScene ? shown?.id : nil) {
            guard inScene, let shown else { page.scene = nil; return }
            if let tint = sceneTints[shown.id] { page.scene = tint; return }
            if let image = await shown.cover.image() ?? shown.drawn, !Task.isCancelled, sceneTints[shown.id] == nil { page.scene = MangaTint.main(image) }
        }
        .onChange(of: shown.flatMap { sceneTints[$0.id] }) { _, tint in if inScene, let tint { page.scene = tint } }
        #endif
        #if DEBUG
        // `-qaMangaFeature <n>`: goes to the nth featured comic.
        .task {
            guard let at = UserDefaults.standard.string(forKey: "qaMangaFeature").flatMap({ Int($0) }) else { return }
            try? await Task.sleep(for: .seconds(4))
            if comics.indices.contains(at) { withAnimation(ContinuousMotion.settle) { current = comics[at].id } }
        }
        #endif
    }

    /// The page takes the cover's colour at once, its words after the viewer has stayed with it: turning through covers
    /// asks a source for nothing.
    private func settle() async {
        guard let comic = shown else { return }
        let tint = await MangaTints.tint(comic.cover) ?? DrawnCover.Cloth.of(comic.title).ground
        if !Task.isCancelled { page.tint = tint }
        if scores[comic.id] == nil, let book = comic.scored, let score = await BangumiScore.value(book), !Task.isCancelled {
            withAnimation(.easeOut(duration: 0.3)) { scores[comic.id] = score }
        }
        guard told[comic.id] == nil else { return }
        try? await Task.sleep(for: .seconds(1.2))
        guard !Task.isCancelled, let answer = await tell(comic), !Task.isCancelled else { return }
        let blurb = answer.blurb.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        withAnimation(.easeOut(duration: 0.3)) { told[comic.id] = Told(status: answer.status, blurb: ContentText.display(blurb)) }
    }

    /// This source tells nothing about its comics.
    private var blurbless: Bool { !told.isEmpty && told.values.allSatisfy(\.blurb.isEmpty) }

    /// Title, "status · author", and two lines of what it is about. As tall with or without them.
    private func words(_ comic: ShelfVolume, low: Bool = false) -> some View {
        let told = told[comic.id]
        let facts = [told?.status, comic.detail.isEmpty ? nil : comic.detail].compactMap { $0 }.joined(separator: " · ")
        return VStack(spacing: Self.wordGap) {
            Text(ContentText.display(comic.title)).font(Self.titleFont).lineLimit(2).minimumScaleFactor(0.8)
            factsLine(comic, facts, size: Self.scoreSize).font(Self.factFont).foregroundStyle(.secondary)
            if let blurb = told?.blurb, !blurb.isEmpty { Text(blurb).font(Self.blurbFont).foregroundStyle(.secondary).lineLimit(2) }
        }
        .multilineTextAlignment(.center)
        // As tall for every comic, so turning through them moves nothing under it.
        .frame(height: Self.wordRoom - (blurbless ? Self.blurbRoom : 0), alignment: low ? .bottom : .top)
    }
    /// Its score, then the facts; as tall without one.
    private func factsLine(_ comic: ShelfVolume, _ facts: String, size: CGFloat) -> some View {
        HStack(spacing: size * 0.7) {
            if let score = scores[comic.id] { RatingBadge(value: score, size: size).foregroundStyle(.primary).transition(.opacity) }
            Text(facts.isEmpty ? " " : facts).lineLimit(1)
        }
    }
    #if os(tvOS)
    private static let scoreSize: CGFloat = 24
    #else
    private static let scoreSize: CGFloat = 13
    #endif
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
    private var heroHeight: CGFloat { (width * 1.3).rounded() }

    private var hero: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(Array(comics.enumerated()), id: \.element.id) { at, comic in
                    RouteLink { destination(comic) } label: { slide(comic, near: abs(at - index) <= 1) }
                        .buttonStyle(.plain)
                        .frame(width: width)
                        .id(comic.id)
                        .accessibilityIdentifier("manga.featured")
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.never)
        .frame(height: heroHeight + 74)
        .padding(.top, -above)
        #if os(macOS)
        .overlay { arrows }
        #endif
    }

    private func slide(_ comic: ShelfVolume, near: Bool) -> some View {
        MangaFeatureCover(comic: comic, near: near, large: true)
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

    // MARK: A wide page's scene

    private var inScene: Bool { style == .hero && wide }
    private var sceneHeight: CGFloat { min(600, max(440, (width * 0.44).rounded())) }

    /// Discover's hero from a portrait cover: the picture large at the far side, running off the page's edge and melting
    /// into its own colour, which is the whole page's; the words large at the lower leading corner.
    private var scenes: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(Array(comics.enumerated()), id: \.element.id) { at, comic in
                    RouteLink { destination(comic) } label: { scene(comic, near: abs(at - index) <= 1) }
                        .buttonStyle(.plain)
                        .frame(width: width)
                        .id(comic.id)
                        .accessibilityLabel(comic.title)
                        .accessibilityIdentifier("manga.featured")
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.never)
        .frame(height: sceneHeight)
        #if os(macOS)
        .overlay { arrows }
        #endif
        .overlay(alignment: .bottom) { dots.padding(.bottom, 12) }
        .padding(.top, -above)
    }

    private func scene(_ comic: ShelfVolume, near: Bool) -> some View {
        let page = width, high = sceneHeight, art = (width * (width < 900 ? 0.74 : 0.66)).rounded()
        return ZStack(alignment: .bottomLeading) {
            ZStack(alignment: .topTrailing) {
                Color.clear
                MangaSceneArt(comic: comic, near: near, width: art, height: high, fade: Self.ease(to: 0.7), foot: Self.ease(to: 0.6)) { sceneTints[comic.id] = $0 }
            }
            .frame(width: page, height: high)
            // The pictures stay where they are and turn into each other under the finger.
            .visualEffect { content, proxy in
                let x = proxy.frame(in: .scrollView(axis: .horizontal)).minX
                return content.offset(x: -x * 0.9).opacity(max(0, 1 - abs(x) / page))
            }
            sceneWords(comic)
                .frame(width: min(560, page * 0.46), alignment: .leading)
                .padding(.leading, DiscoverLayout.gutter).padding(.bottom, 44)
                .visualEffect { content, proxy in
                    let x = proxy.frame(in: .scrollView(axis: .horizontal)).minX
                    return content.offset(x: -x * 0.6).opacity(max(0, 1 - abs(x) / page * 2.2))
                }
        }
        .frame(width: page, height: high)
        .contentShape(Rectangle())
    }

    /// Clear at the start and whole from `to` on, with no line where either begins.
    private static func ease(to: CGFloat) -> [Gradient.Stop] {
        (0...8).map { step in
            let x = Double(step) / 8
            return .init(color: .black.opacity(x * x * (3 - 2 * x)), location: to * x)
        }
    }

    private func sceneWords(_ comic: ShelfVolume) -> some View {
        let told = told[comic.id]
        let facts = [told?.status, comic.detail.isEmpty ? nil : comic.detail].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 8) {
            Text(ContentText.display(comic.title)).font(.system(size: width < 900 ? 40 : 54, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.6)
                .padding(.bottom, 4)
            factsLine(comic, facts, size: 15).font(.system(size: 15, weight: .semibold))
            if !blurbless {
                Text(told?.blurb ?? " ").font(.system(size: 14)).lineSpacing(3).opacity(0.9).lineLimit(2, reservesSpace: true)
            }
        }
        .multilineTextAlignment(.leading)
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
        Button { withAnimation(ContinuousMotion.settle) { current = comics[at].id } } label: {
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
                    ForEach(Array(comics.enumerated()), id: \.element.id) { at, comic in
                        card(comic, at: at)
                            .frame(width: cardWidth, height: cardWidth * 1.5)
                            .zIndex(-Double(abs(at - index)))
                            .id(comic.id)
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
                    .id(shown.id).transition(.opacity)
            }
        }
        #if os(tvOS)
        .padding(.top, 34)
        #else
        .padding(.top, 10)
        #endif
        .animation(.easeInOut(duration: 0.25), value: shown?.id)
        #if os(tvOS)
        .onChange(of: focused) { _, id in if let id { withAnimation(ContinuousMotion.settle) { current = id } } }
        .focusSection()
        #endif
    }

    @ViewBuilder private func card(_ comic: ShelfVolume, at: Int) -> some View {
        #if os(tvOS)
        RouteLink { destination(comic) } label: {
            Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit).overlay { ShelfCover(entry: comic, atOnce: false) }
        }
        .cardButton()
        .focused($focused, equals: comic.id)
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
                RouteLink { destination(comic) } label: { face }
            } else {
                Button { withAnimation(ContinuousMotion.settle) { current = comic.id } } label: { face }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(comic.title)
        .accessibilityIdentifier("manga.featured")
        .visualEffect { content, proxy in
            let away = (proxy.frame(in: .scrollView(axis: .horizontal)).midX - own / 2) / own
            return coverFlowEffect(content, away: away, width: own, reduced: flat)
        }
        #endif
    }
}

/// The 3D turn of a Cover Flow card, shared by a source's featured books and the 3D bookshelf: the middle cover stands
/// in front, its neighbours tuck in behind it, smaller and turned away.
nonisolated func coverFlowEffect(_ content: some VisualEffect, away: CGFloat, width: CGFloat, reduced: Bool) -> some VisualEffect {
    let near = max(-2.5, min(2.5, away))
    return content
        .scaleEffect(1 - min(abs(near), 2) * 0.13)
        .rotation3DEffect(.degrees(reduced ? 0 : -near * 14), axis: (0, 1, 0), perspective: 0.5)
        .offset(x: -near * width * 0.42)
        .opacity(abs(away) > 2.4 ? 0 : 1)
}

#if !os(tvOS)
/// A featured cover: the list's thumbnail at once, then the picture as sharp as it is large while it is on show or next to it.
private struct MangaFeatureCover: View {
    let comic: ShelfVolume
    let near: Bool
    /// Only its colours, stretched.
    var soft = false
    /// Across the page: worth a larger picture than the source's.
    var large = false
    @State private var sharp: CGImage?
    @State private var glow: CGImage?
    var body: some View {
        Color.clear.overlay {
            if soft {
                if let glow { Image(decorative: glow, scale: 1).resizable().interpolation(.high).scaledToFill() }
            } else {
                ZStack {
                    ShelfCover(entry: comic, atOnce: false)
                    if let sharp { Image(decorative: sharp, scale: 1).resizable().scaledToFill().transition(.opacity) }
                }
            }
        }
        .clipped()
        .task(id: near) {
            if soft {
                if glow == nil, let image = await comic.cover.image() ?? comic.drawn { glow = MangaDetailBackdrop.glow(image) }
                return
            }
            guard near else { sharp = nil; return }
            #if os(tvOS)
            let found = sharp == nil ? await comic.cover.sharp(width: 1200) : nil
            #else
            let found = sharp != nil ? nil : large ? await MangaBannerArt.picture(comic) : await comic.cover.sharp(width: 1200)
            #endif
            guard let image = found, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { sharp = image }
        }
    }
}
#endif

#if !os(tvOS)
/// A banner's picture: the source's cover when it is large enough to fill one, else Bangumi's larger one of the same book, else
/// the source's enlarged smoothly. Every book's banner looks alike whatever its source keeps.
@MainActor private enum MangaBannerArt {
    /// Fewer than this across looks coarse at that size.
    private static let enough = 560

    static func picture(_ comic: ShelfVolume) async -> CGImage? {
        var found = await comic.cover.sharp(width: 1400)
        if found == nil { found = await comic.cover.image() }
        if let found, found.width >= enough { return found }
        let own = found?.width ?? 0
        if let book = comic.scored, BangumiSync.covers(book), RatingSites.isOn(.bangumi), !Task.isCancelled,
           let url = try? await BangumiClient.shared.subject(book)?.cover,
           let larger = await PosterPalette.image(url, pixels: 2000), larger.height > larger.width, larger.width * 3 > own * 4 { return larger }
        guard let found, !Task.isCancelled else { return nil }
        return await enlarge(found)
    }

    /// Once, away from the main thread: stretched as it is, a small cover shows its pixels.
    private static func enlarge(_ image: CGImage) async -> CGImage? {
        await Task.detached(priority: .userInitiated) {
            let source = CIImage(cgImage: image), by = 1000 / max(source.extent.width, 1)
            guard by > 1 else { return image }
            let large = source.clampedToExtent().applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.03, "inputSharpness": 0.3])
                .cropped(to: source.extent)
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: by, kCIInputAspectRatioKey: 1])
            let area = large.extent.insetBy(dx: 2, dy: 2).integral
            return CIContext(options: [.cacheIntermediates: false]).createCGImage(large, from: area) ?? image
        }.value
    }
}

/// A wide page's banner picture, filling its side and melting into the page.
private struct MangaSceneArt: View {
    let comic: ShelfVolume
    let near: Bool
    let width: CGFloat, height: CGFloat
    let fade: [Gradient.Stop], foot: [Gradient.Stop]
    /// The page takes its colour from the picture that is shown.
    let shown: (MangaTint) -> Void
    @State private var picture: CGImage?

    var body: some View {
        Color.clear.frame(width: width, height: height)
            .overlay(alignment: .top) {
                if let picture {
                    // A cover's face and name are in its upper part.
                    Image(decorative: picture, scale: 1).resizable().interpolation(.high).scaledToFill()
                        .frame(width: width, height: width * 1.5).offset(y: -width * 0.05)
                        .transition(.opacity)
                }
            }
            .clipped()
            .mask { LinearGradient(stops: fade, startPoint: .leading, endPoint: .trailing) }
            .mask { LinearGradient(stops: foot, startPoint: .bottom, endPoint: .top) }
            .task(id: near) {
                guard near else { picture = nil; return }
                guard picture == nil, let found = await MangaBannerArt.picture(comic), !Task.isCancelled else { return }
                shown(MangaTint.main(found))
                withAnimation(.easeOut(duration: 0.25)) { picture = found }
            }
    }
}
#endif
