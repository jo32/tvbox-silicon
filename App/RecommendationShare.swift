import SwiftUI
import TVCore
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers

// MARK: Recommending a title, and sharing it
// A signed-in viewer recommends a title with a note (yingxia-accounts POST /v1/me/recommendations): it shows on their
// profile in the app and on its own web page (`Audience.shareURL(recommendation:)`), which unfurls in chat apps. The
// note can also go out as a picture: a card drawn here and saved as a PNG. Their profile (what they watched and
// recommend) shares the same two ways. Not on Apple TV, which has no share sheet.

extension Audience.Person {
    /// The signed-in viewer as others see them: the name the server shows (never a sign-in's email), their picture and
    /// their tier.
    @MainActor static var me: Audience.Person? {
        let accounts = AccountStore.shared
        guard let account = accounts.account else { return nil }
        return Audience.Person(id: account.social?.id, name: account.name, avatar: account.social?.avatar,
                               tier: accounts.isPro ? "pro" : accounts.isCore ? "core" : "member")
    }
}

extension TMDBCatalog.Item {
    /// "2024 · Movie": the line under a title on a card.
    var cardSubtitle: String {
        [year.map(String.init), L10n.text(mediaType == .movie ? "Movie" : "Series")].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The TMDB title a work names, looked up once per page; nil until it comes (or for a work this app doesn't know).
@MainActor @Observable final class WorkTitles {
    static let shared = WorkTitles()
    private(set) var items: [String: TMDBCatalog.Item] = [:]
    private var asked: Set<String> = []

    func item(_ work: String) -> TMDBCatalog.Item? { items[work] }

    func load(_ work: String) async -> TMDBCatalog.Item? {
        if let item = items[work] { return item }
        guard let title = Audience.title(of: work), !asked.contains(work) else { return nil }
        asked.insert(work)
        defer { asked.remove(work) }
        guard let details = try? await TMDBMatch.details(title.type, id: title.id, season: nil) else { return nil }
        let item = TMDBCatalog.Item(id: details.id, mediaType: details.mediaType, name: details.name, originalName: details.originalName,
                                    year: details.year, overview: details.overview, poster: details.poster, backdrop: details.backdrop,
                                    rating: details.rating, genreIDs: [], date: details.date)
        items[work] = item
        return item
    }
}

// MARK: The cards

/// The pictures a card draws, decoded before it is drawn: `ImageRenderer` draws one frame and never waits for a load.
struct ShareCardArt {
    var poster: CGImage?
    var backdrop: CGImage?
    var avatar: CGImage?
    /// The history card's grid.
    var posters: [CGImage] = []
    var qr: CGImage?

    static func image(_ url: URL?, pixels: Int = 1200) async -> CGImage? {
        guard let url else { return nil }
        return await PosterPalette.image(url, pixels: pixels)
    }

    static func images(_ urls: [URL]) async -> [CGImage] {
        await withTaskGroup(of: (Int, CGImage?).self) { group in
            for (index, url) in urls.enumerated() { group.addTask { (index, await image(url, pixels: 600)) } }
            var found: [Int: CGImage] = [:]
            for await (index, image) in group { if let image { found[index] = image } }
            return urls.indices.compactMap { found[$0] }
        }
    }

    /// A QR code of the link, black on white, one pixel a module (drawn without smoothing).
    static func qr(_ url: URL) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

/// The parts both cards share: the art behind, the brand at the top, who it is from, and the link at the foot.
private enum CardParts {
    static let width: CGFloat = 360

    static func background(_ image: CGImage?) -> some View {
        ZStack {
            Color(red: 0.05, green: 0.05, blue: 0.07)
            if let image {
                Color.clear.overlay {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .scaleEffect(1.25).blur(radius: 38, opaque: true).opacity(0.8)
                }
                .clipped()
                .allowsHitTesting(false)
            }
            LinearGradient(colors: [.black.opacity(0.2), .black.opacity(0.5), .black.opacity(0.86)], startPoint: .top, endPoint: .bottom)
        }
    }

    static func brand(_ tag: String) -> some View {
        HStack(spacing: 8) {
            Image(AppIconChoice.standard.art).resizable().interpolation(.high).scaledToFill()
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 24 * 0.225, style: .continuous))
            Text(L10n.text("Yingxia")).font(.system(size: 15, weight: .semibold))
            Spacer(minLength: 8)
            Text(tag).font(.system(size: 11, weight: .bold)).textCase(.uppercase).kerning(0.8)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.white.opacity(0.14), in: Capsule())
        }
    }

    /// Their picture, ringed in gold for Pro and violet for Core.
    static func avatar(_ person: Audience.Person, picture: CGImage?, size: CGFloat) -> some View {
        AccountAvatar(name: person.shownName, url: nil, size: size,
                      initialFont: .system(size: size * 0.42, weight: .semibold, design: .rounded),
                      foreground: .white, background: AudienceAvatar.gradient(person.shownName), picture: picture)
            .padding(max(1.5, size * 0.05))
            .background(AudienceAvatar.tierStyle(person) ?? AnyShapeStyle(Color.white.opacity(0.85)), in: Circle())
    }

    static func name(_ person: Audience.Person, size: CGFloat) -> some View {
        HStack(spacing: 5) {
            if person.isPro {
                Image(systemName: "crown.fill").font(.system(size: size * 0.75)).foregroundStyle(MemberCard.gold)
            } else if person.isCore {
                Image(systemName: "sparkles").font(.system(size: size * 0.8, weight: .semibold)).foregroundStyle(MemberCard.violet)
            }
            Text(person.shownName).font(.system(size: size, weight: .semibold)).lineLimit(1)
        }
    }

    /// The link as text and, once there is one, its QR code.
    static func footer(_ link: URL?, qr: CGImage?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(qr == nil ? L10n.text("Watch it with Yingxia") : L10n.text("Scan to open"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                Text(verbatim: (link ?? Audience.website).absoluteString.replacingOccurrences(of: "https://", with: ""))
                    .font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.55))
                    // A profile's link is long: it wraps rather than losing its end.
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let qr {
                Image(decorative: qr, scale: 1).resizable().interpolation(.none)
                    .frame(width: 58, height: 58).padding(5)
                    .background(.white, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
        .padding(.top, 14)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.14)).frame(height: 0.5) }
    }

    static func poster(_ image: CGImage?, width: CGFloat, radius: CGFloat) -> some View {
        ZStack {
            Color.white.opacity(0.1)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: "film").font(.system(size: width * 0.25)).foregroundStyle(.white.opacity(0.4))
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// A recommendation as a picture, laid out as the Recommend page: the title's backdrop across the top, its poster over
/// the backdrop's foot with the title beside it, the note as a quote, who wrote it, and the link with its QR code.
struct RecommendationShareCard: View {
    let item: TMDBCatalog.Item
    let note: String
    let person: Audience.Person
    let link: URL?
    let art: ShareCardArt

    private var trimmed: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var noteSize: CGFloat { trimmed.count < 70 ? 21 : trimmed.count < 180 ? 18 : 15.5 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The title's backdrop across the top, as on the Recommend page, melting into the blurred art below.
            ZStack(alignment: .top) {
                Color.clear.frame(height: 210)
                    .overlay {
                        if let image = art.backdrop ?? art.poster {
                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                        }
                    }
                    .overlay { LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .center) }
                    .clipped()
                    .mask {
                        LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.45),
                                               .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                    }
                CardParts.brand(L10n.text("Recommends")).padding(.horizontal, 22).padding(.top, 20)
            }
            .frame(height: 210)
            // The poster over the backdrop's foot, the title beside it.
            HStack(alignment: .bottom, spacing: 16) {
                CardParts.poster(art.poster, width: 96, radius: 11)
                    .overlay { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.white.opacity(0.2), lineWidth: 0.5) }
                    .shadow(color: .black.opacity(0.55), radius: 16, y: 8)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(.system(size: 24, weight: .bold, design: .serif))
                        .lineLimit(2).minimumScaleFactor(0.7).fixedSize(horizontal: false, vertical: true)
                    Text(item.cardSubtitle).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                }
                .padding(.bottom, 2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22)
            .padding(.top, -70)
            if !trimmed.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "quote.opening").font(.system(size: 18, weight: .bold))
                        .foregroundStyle(AudienceAvatar.tierStyle(person) ?? AnyShapeStyle(Color.white.opacity(0.75)))
                    Text(trimmed).font(.system(size: noteSize, weight: .regular, design: .serif))
                        .lineSpacing(noteSize * 0.25).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.top, 22)
            }
            HStack(spacing: 11) {
                CardParts.avatar(person, picture: art.avatar, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    CardParts.name(person, size: 15)
                    Text(L10n.text("Recommended on Yingxia")).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 18)
            CardParts.footer(link, qr: art.qr).padding(.horizontal, 22).padding(.bottom, 22)
        }
        .frame(width: CardParts.width)
        .background { CardParts.background(art.backdrop ?? art.poster) }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}

/// A person's profile as a picture: their picture and name, how much they watched, and a grid of the newest posters
/// (what they recommend when they keep their history private).
struct HistoryShareCard: View {
    let person: Audience.Person
    /// Nil when they keep their history private.
    let watched: Int?
    let recommended: Int
    let gridIsRecommendations: Bool
    let link: URL?
    let art: ShareCardArt

    private let gap: CGFloat = 9
    private var tile: CGFloat { (CardParts.width - 48 - gap * 2) / 3 }

    var body: some View {
        VStack(spacing: 0) {
            CardParts.brand(L10n.text("Watch History"))
            CardParts.avatar(person, picture: art.avatar, size: 84).padding(.top, 24)
            CardParts.name(person, size: 24).padding(.top, 12)
            Text(stats).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.65)).padding(.top, 5)
            if !art.posters.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(gridIsRecommendations ? L10n.text("Recommends") : L10n.text("Recently Watched"))
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(.white.opacity(0.8))
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(tile), spacing: gap), count: 3), alignment: .leading, spacing: gap) {
                        ForEach(Array(art.posters.prefix(9).enumerated()), id: \.offset) { _, image in
                            CardParts.poster(image, width: tile, radius: 9)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 22)
            }
            if watched == nil {
                Label(L10n.text("%@ keeps their watch history private.", person.shownName), systemImage: "eye.slash")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.top, art.posters.isEmpty ? 26 : 14)
            }
            Spacer(minLength: 22)
            CardParts.footer(link, qr: art.qr)
        }
        .padding(24)
        .frame(width: CardParts.width)
        .background { CardParts.background(art.avatar ?? art.posters.first) }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    private var stats: String {
        var parts: [String] = []
        if let watched { parts.append(L10n.text("Titles watched: %lld", watched)) }
        if recommended > 0 { parts.append(L10n.text("Recommendations: %lld", recommended)) }
        return parts.joined(separator: " · ")
    }
}

/// Draws a card into a PNG file, three pixels a point, for the share sheet.
@MainActor enum ShareCardRenderer {
    static func png(_ card: some View, name: String) -> URL? {
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        renderer.isOpaque = true
        guard let image = renderer.cgImage else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "ShareCards", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|")).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        let file = folder.appending(path: "\(safe.isEmpty ? "Yingxia" : String(safe.prefix(60))).png")
        guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? file : nil
    }
}

/// The card as the sheets show it: rounded, scaled down to fit the width it has.
private struct CardPreview<Card: View>: View {
    let card: Card
    @State private var height: CGFloat = 600
    @State private var available: CGFloat = CardParts.width
    private var scale: CGFloat { min(1, max(0.3, available / CardParts.width)) }

    var body: some View {
        card
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: CardParts.width * scale, height: height * scale, alignment: .topLeading)
            .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
            // Only a picture. Its blurred backdrop is drawn larger than the card and `clipped()` doesn't clip where
            // taps land, so without this the overflow above the card swallowed taps on the buttons over it.
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
    }
}

#if !os(tvOS)
/// The system share sheet for a link or a card's PNG, as one of the sheets' wide buttons.
private struct SheetShareButton: View {
    let url: URL
    let title: String
    let symbol: String
    var subject: String? = nil
    var prominent = false

    var body: some View {
        ShareLink(item: url, subject: subject.map { Text($0) }) {
            Label(title, systemImage: symbol).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
        }
        .modifier(ShareButtonLook(prominent: prominent))
    }
}

private struct ShareButtonLook: ViewModifier {
    let prominent: Bool
    func body(content: Content) -> some View {
        if prominent { content.buttonStyle(.borderedProminent).controlSize(.large) }
        else { content.buttonStyle(.bordered).controlSize(.large) }
    }
}

/// The share buttons' place while the picture is still being drawn.
private struct PendingShareButton: View {
    let title: String
    var body: some View {
        Button {} label: { Label(title, systemImage: "photo").frame(maxWidth: .infinity) }
            .buttonStyle(.bordered).controlSize(.large).disabled(true)
    }
}
#endif

// MARK: Recommend a title

/// The colours of the Recommend page's main button: the app's blue running into violet, with a glow of its own.
private enum RecommendLook {
    static let action = LinearGradient(colors: [Color(red: 0.2, green: 0.5, blue: 1), Color(red: 0.5, green: 0.36, blue: 0.98)],
                                       startPoint: .leading, endPoint: .trailing)
    static let glow = Color(red: 0.36, green: 0.44, blue: 1)
}

/// The page's backdrop: the title's own art, blurred and darkened, so the page feels like the title. Still (nothing
/// moves once the art is in), so it costs nothing while the page is open.
private struct RecommendBackdrop: View {
    let image: CGImage?
    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.04, blue: 0.06)
            if let image {
                Color.clear.overlay {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .scaleEffect(1.3).blur(radius: 60, opaque: true).opacity(0.8)
                }
                .clipped()
                .transition(.opacity)
            }
            LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.5), .black.opacity(0.88)], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [.white.opacity(0.1), .clear], center: .top, startRadius: 0, endRadius: 460)
        }
        .animation(.easeOut(duration: 0.5), value: image != nil)
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Presses that sink a little, for the page's own buttons.
#if os(tvOS)
/// The Recommend page's note on Apple TV: dark glass that lifts and brightens a little when focused, so the white
/// note stays readable either way.
private struct RecommendNoteCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Card(configuration: configuration) }
    private struct Card: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
            configuration.label
                .padding(22)
                .glassSurface(focused ? .regular.tint(.white.opacity(0.16)).interactive() : .regular.interactive(), in: shape)
                .overlay { shape.strokeBorder(.white.opacity(focused ? 0.45 : 0.12), lineWidth: focused ? 2 : 1) }
                .scaleEffect(configuration.isPressed ? 0.99 : focused ? 1.03 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 20, y: 12)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}
#endif

private struct RecommendPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// From a title's page: write a note, see the card, recommend it (on the profile and at its link), then share the link
/// or the picture. A title recommended before opens with its note, and keeps its link when the note changes. The page
/// is dressed in the title's own art: its poster over its blurred backdrop, the note on a glass card, and the picture
/// people will get below. On Apple TV, which has no share sheet, the link's code is there to scan instead.
struct RecommendSheet: View {
    let item: TMDBCatalog.Item
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var saved: Audience.Recommendation?
    @State private var art = ShareCardArt()
    @State private var image: URL?
    @State private var imageNote: String?
    @State private var busy = false
    @State private var loading = true
    @State private var error: String?
    @State private var removing = false
    /// Counts posts, for the tick's bounce.
    @State private var posted = 0
    @FocusState private var writing: Bool
    #if os(tvOS)
    @State private var editingNote = false
    @State private var draft = ""
    #endif

    private var person: Audience.Person { .me ?? Audience.Person(name: "", avatar: nil) }
    private var link: URL? { saved.map { Audience.shareURL(recommendation: $0.id) } }
    private var changed: Bool { note.trimmingCharacters(in: .whitespacesAndNewlines) != (saved?.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private var card: RecommendationShareCard { RecommendationShareCard(item: item, note: note, person: person, link: link, art: art) }
    private var limit: Int { Audience.Recommendation.noteLimit }

    var body: some View {
        page
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .task { await prepare() }
            #if !os(tvOS)
            // The picture follows the note a moment after typing stops.
            .task(id: "\(note)|\(saved?.id ?? "")|\(art.poster != nil)|\(art.avatar != nil)") {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                image = ShareCardRenderer.png(card, name: "\(item.name) - Yingxia")
                imageNote = note
            }
            #endif
            .onChange(of: note) { _, text in
                if text.count > limit { note = String(text.prefix(limit)) }
            }
    }

    // MARK: The parts every platform shows

    private func poster(width: CGFloat) -> some View {
        ZStack {
            if let image = art.poster {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                PosterImage(url: item.poster)
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: width * 0.09, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: width * 0.09, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.6), radius: width * 0.18, y: width * 0.1)
    }

    /// Who writes: their picture, ringed for Pro or Core, and their name.
    private func author(size: CGFloat) -> some View {
        HStack(spacing: size * 0.3) {
            CardParts.avatar(person, picture: art.avatar, size: size)
            CardParts.name(person, size: size * 0.45)
        }
    }

    /// How much of the note's room is used, as a ring that turns orange near the end and counts what is left.
    private func counter(size: CGFloat) -> some View {
        let near = note.count > limit - 40
        return ZStack {
            Circle().stroke(.white.opacity(0.16), lineWidth: size * 0.12)
            Circle().trim(from: 0, to: min(1, Double(note.count) / Double(limit)))
                .stroke(near ? AnyShapeStyle(Color.orange) : AnyShapeStyle(RecommendLook.action),
                        style: StrokeStyle(lineWidth: size * 0.12, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if near {
                Text(verbatim: "\(limit - note.count)").font(.system(size: size * 0.36, weight: .bold)).monospacedDigit()
                    .foregroundStyle(.orange)
            }
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.2), value: note.count)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: "\(note.count)/\(limit)"))
    }

    private var recommendTitle: String { saved == nil ? L10n.text("Recommend") : L10n.text("Update Note") }

    private var doneLine: some View {
        Label(L10n.text("Recommended on your profile. Share it with a link or as a picture."), systemImage: "checkmark.seal.fill")
            .symbolEffect(.bounce, value: posted)
            .foregroundStyle(Color(red: 0.42, green: 0.9, blue: 0.6))
    }

    #if !os(tvOS)
    // MARK: iPhone, iPad and Mac

    private static let ground = Color(red: 0.035, green: 0.035, blue: 0.045)

    /// No bars: the title's backdrop runs across the top like a cinema banner, the poster and title sit on its lower
    /// edge, and the note is written straight onto the page below, as in a film diary.
    private var page: some View {
        ScrollView {
            VStack(spacing: 0) {
                banner
                VStack(spacing: 26) {
                    composer
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    actions
                    preview
                    footer
                }
                .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 30)
            }
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        // The title's own colours under the whole page (blurred, darkened), so it never reads as a flat black form.
        .background { RecommendBackdrop(image: art.backdrop ?? art.poster) }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).frame(width: 34, height: 34)
                    .glassSurface(.regular, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(RecommendPress())
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(L10n.text("Done"))
            // Clear of the iPhone sheet's rounded corner, which clipped it at 14 pt.
            #if os(iOS)
            .padding(.top, 20).padding(.trailing, 22)
            #else
            .padding(14)
            #endif
        }
        #if os(iOS)
        .presentationDragIndicator(.visible)
        .presentationBackground(Self.ground)
        #endif
        .presentationDetents([.large])
        .discoverSheetSize(width: 540, height: 820)
    }

    /// The backdrop, sharp, fading into the page; the poster overlaps its foot with the title beside it.
    private var banner: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear.frame(height: 230)
                .overlay {
                    // Pulled down past the top, the art stretches to fill the gap rather than showing the page's
                    // own colour above it.
                    GeometryReader { proxy in
                        let pull = max(0, proxy.frame(in: .scrollView).minY)
                        bannerArt
                            .frame(width: proxy.size.width, height: proxy.size.height + pull)
                            .clipped()
                            // The sharp art melts into the blurred art under the page rather than stopping at a band.
                            .mask {
                                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.45),
                                                       .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                            }
                            .offset(y: -pull)
                    }
                }
                .animation(.easeOut(duration: 0.4), value: art.backdrop != nil)
            HStack(alignment: .bottom, spacing: 18) {
                poster(width: 104)
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.text("Recommend")).font(.system(size: 11, weight: .bold)).textCase(.uppercase).kerning(1.6)
                        .foregroundStyle(.white.opacity(0.55))
                    Text(ContentText.display(item.name)).font(.system(size: 27, weight: .bold, design: .serif))
                        .lineLimit(2).minimumScaleFactor(0.7)
                    Text(item.cardSubtitle).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.6))
                }
                .padding(.bottom, 4)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .offset(y: 46)
        }
        .padding(.bottom, 46)
    }

    private var bannerArt: some View {
        ZStack {
            if let image = art.backdrop {
                Image(decorative: image, scale: 1).resizable().scaledToFill().transition(.opacity)
            } else if let image = art.poster {
                Image(decorative: image, scale: 1).resizable().scaledToFill().blur(radius: 40, opaque: true).transition(.opacity)
            }
            LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .center)
        }
    }

    /// Who writes, then the note in a serif hand straight on the page, over a hairline that lights up while writing.
    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                author(size: 30)
                Spacer(minLength: 8)
                if loading { ProgressView().controlSize(.small) }
                else {
                    Text(verbatim: "\(note.count)/\(limit)").font(.caption.weight(.medium)).monospacedDigit()
                        .foregroundStyle(note.count > limit - 40 ? Color.orange : Color.white.opacity(0.4))
                }
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $note)
                    .font(.system(size: 20, design: .serif)).lineSpacing(6)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 96, maxHeight: 240)
                    .focused($writing)
                    .accessibilityIdentifier("recommend.note")
                    .disabled(loading)
                if note.isEmpty {
                    Text(L10n.text("Why should people watch it?"))
                        .font(.system(size: 20, design: .serif)).italic().foregroundStyle(.white.opacity(0.35))
                        .padding(.horizontal, 5).padding(.vertical, 8).allowsHitTesting(false)
                }
            }
            .padding(.horizontal, -5)
            Rectangle().fill(writing ? Color.white.opacity(0.6) : Color.white.opacity(0.12)).frame(height: writing ? 1 : 0.5)
                .animation(.easeOut(duration: 0.25), value: writing)
        }
    }

    /// Before posting (or with a changed note): a white Recommend pill, as the title page's own main button, with the
    /// picture to share beside it. After: a tick, then the link and the picture as two glass pills.
    @ViewBuilder private var actions: some View {
        if saved == nil || changed {
            HStack(spacing: 12) {
                Button { writing = false; Task { await post() } } label: {
                    HStack(spacing: 8) {
                        if busy { ProgressView().controlSize(.small).tint(.black) }
                        Text(recommendTitle).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).frame(height: 50)
                    .background(.white, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(RecommendPress())
                .disabled(busy || loading)
                .opacity(loading ? 0.5 : 1)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityIdentifier("recommend.post")
                imageButton(round: true)
            }
        } else {
            VStack(spacing: 14) {
                doneLine.font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 12) {
                    if let link {
                        ShareLink(item: link, subject: Text(item.name)) { glassLabel(L10n.text("Share Link"), "link") }
                            .buttonStyle(RecommendPress())
                            .accessibilityIdentifier("recommend.shareLink")
                    }
                    imageButton(round: false)
                }
            }
        }
    }

    private func glassLabel(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity).frame(height: 50)
            .glassSurface(.regular, in: Capsule())
            .contentShape(Capsule())
    }

    /// Share Image: a round glass button beside Recommend, or a wide one beside Share Link; dim until the picture is drawn.
    @ViewBuilder private func imageButton(round: Bool) -> some View {
        let ready = image != nil && imageNote == note
        let label = Group {
            if round {
                Image(systemName: "square.and.arrow.up").font(.system(size: 17, weight: .semibold)).frame(width: 50, height: 50)
                    .glassSurface(.regular, in: Circle())
                    .contentShape(Circle())
            } else {
                glassLabel(L10n.text("Share Image"), "photo")
            }
        }
        if let image, ready {
            ShareLink(item: image) { label }
                .buttonStyle(RecommendPress())
                .help(L10n.text("Share Image"))
                .accessibilityLabel(L10n.text("Share Image"))
                .accessibilityIdentifier("recommend.shareImage")
        } else {
            label.opacity(0.4).accessibilityLabel(L10n.text("Share Image"))
        }
    }

    /// The picture people get, under a small heading.
    private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Card Preview")).font(.system(size: 11, weight: .bold)).textCase(.uppercase).kerning(1.6)
                .foregroundStyle(.white.opacity(0.45))
            CardPreview(card: card).frame(maxWidth: 290).frame(maxWidth: .infinity)
        }
        .padding(.top, 10)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Text(L10n.text("Your recommendation shows on your profile, with your name and picture. Anyone with its link can see it."))
                .font(.footnote).foregroundStyle(.white.opacity(0.45)).multilineTextAlignment(.center)
            if let saved, !changed {
                Button(role: .destructive) { Task { await remove(saved) } } label: {
                    Text(L10n.text("Remove Recommendation")).font(.subheadline.weight(.medium)).foregroundStyle(.red)
                        .padding(.vertical, 8).padding(.horizontal, 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(removing)
                .accessibilityIdentifier("recommend.remove")
            }
        }
        .frame(maxWidth: .infinity)
    }
    #else
    // MARK: Apple TV

    /// Full screen over the title's art: the title and the note on the left, the card people get on the right. With
    /// no share sheet on the TV, a posted note shows its link's code to scan with a phone. The note is a glass card
    /// that opens the keyboard when pressed: a bare text field drew a white platter with the page's white text in it,
    /// and its ring floated off on its own (owner, 12-22).
    private var page: some View {
        ZStack {
            RecommendBackdrop(image: art.backdrop ?? art.poster)
            HStack(alignment: .center, spacing: 100) {
                VStack(alignment: .leading, spacing: 30) {
                    HStack(alignment: .bottom, spacing: 30) {
                        poster(width: 150)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(ContentText.display(item.name)).font(.system(size: 48, weight: .bold, design: .serif)).lineLimit(2)
                                .minimumScaleFactor(0.6)
                            Text(item.cardSubtitle).font(.system(size: 26, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                            author(size: 48).padding(.top, 8)
                        }
                    }
                    noteCard
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").font(.system(size: 24)).foregroundStyle(.orange)
                    }
                    if saved == nil || changed {
                        Button { Task { await post() } } label: {
                            HStack(spacing: 14) {
                                if busy { ProgressView() } else { Image(systemName: "paperplane.fill") }
                                Text(recommendTitle)
                            }
                            .frame(minWidth: 380)
                        }
                        .buttonStyle(DiscoverTVActionStyle(height: 80, font: 30))
                        .disabled(busy || loading)
                        .accessibilityIdentifier("recommend.post")
                    } else {
                        doneLine.font(.system(size: 25, weight: .medium))
                        HStack(alignment: .center, spacing: 28) {
                            if let qr = art.qr, let link {
                                Image(decorative: qr, scale: 1).resizable().interpolation(.none)
                                    .frame(width: 132, height: 132).padding(10)
                                    .background(.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(L10n.text("Scan to open")).font(.system(size: 28, weight: .semibold))
                                    Text(verbatim: link.absoluteString.replacingOccurrences(of: "https://", with: ""))
                                        .font(.system(size: 21, design: .monospaced)).foregroundStyle(.white.opacity(0.6))
                                        .lineLimit(1).minimumScaleFactor(0.7)
                                    if let saved {
                                        Button { Task { await remove(saved) } } label: {
                                            Label(L10n.text("Remove Recommendation"), systemImage: "trash")
                                        }
                                        .buttonStyle(DiscoverTVActionStyle(height: 62, font: 24))
                                        .disabled(removing)
                                        .padding(.top, 8)
                                        .accessibilityIdentifier("recommend.remove")
                                    }
                                }
                            }
                        }
                    }
                    Text(L10n.text("Your recommendation shows on your profile, with your name and picture. Anyone with its link can see it."))
                        .font(.system(size: 21)).foregroundStyle(.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 820, alignment: .leading)
                .focusSection()
                card
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .scaleEffect(1.2)
                    .frame(width: CardParts.width * 1.2)
                    .shadow(color: RecommendLook.glow.opacity(0.35), radius: 60)
                    .accessibilityElement(children: .combine)
            }
            .padding(.horizontal, 110).padding(.vertical, 60)
        }
        .ignoresSafeArea()
        .alert(L10n.text("Why should people watch it?"), isPresented: $editingNote) {
            TextField(L10n.text("Why should people watch it?"), text: $draft)
                .textInputAutocapitalization(.sentences)
            Button(L10n.text("Done")) { note = String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit)) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
    }

    /// The note as a dark glass card in the serif hand of the card people get; pressing it opens the keyboard.
    private var noteCard: some View {
        let empty = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let near = note.count > limit - 40
        return Button { draft = note; editingNote = true } label: {
            VStack(alignment: .leading, spacing: 14) {
                Text(empty ? L10n.text("Why should people watch it?") : note)
                    .font(.system(size: 32, design: .serif))
                    .foregroundStyle(empty ? Color.white.opacity(0.45) : Color.white)
                    .lineLimit(4).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
                HStack {
                    Label(empty ? L10n.text("Write a Note") : L10n.text("Edit Note"), systemImage: "pencil")
                        .font(.system(size: 22, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                    Spacer()
                    Text(verbatim: "\(note.count)/\(limit)").font(.system(size: 22, weight: .medium)).monospacedDigit()
                        .foregroundStyle(near ? AnyShapeStyle(Color.orange) : AnyShapeStyle(Color.white.opacity(0.5)))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .buttonStyle(RecommendNoteCardStyle())
        .disabled(loading)
        .accessibilityIdentifier("recommend.note")
    }
    #endif

    private func prepare() async {
        async let poster = ShareCardArt.image(item.poster)
        async let backdrop = ShareCardArt.image(item.backdrop, pixels: 1400)
        async let avatar = ShareCardArt.image(person.avatar, pixels: 300)
        async let mine = existing()
        if let found = await mine {
            saved = found
            note = found.note
            art.qr = ShareCardArt.qr(Audience.shareURL(recommendation: found.id))
        }
        #if DEBUG
        // QA: -qaRecommendNote <text> starts with that note, to post it without typing.
        if let text = UserDefaults.standard.string(forKey: "qaRecommendNote") { note = text }
        #endif
        loading = false
        art.poster = await poster
        art.backdrop = await backdrop
        art.avatar = await avatar
    }

    /// The viewer's recommendation of this title, from their profile (the newest 30, then a page at a time).
    private func existing() async -> Audience.Recommendation? {
        guard let id = AccountStore.shared.account?.social?.id else { return nil }
        let work = item.key
        guard let profile = try? await Audience.profile(id, fresh: true), let list = profile.recommendations else { return nil }
        if let found = list.items.first(where: { $0.work == work }) { return found }
        guard list.count > list.items.count else { return nil }
        var offset: Int? = 0
        for _ in 0..<20 {
            guard let at = offset, let page = try? await Audience.recommendations(id, offset: at, fresh: true) else { return nil }
            if let found = page.items.first(where: { $0.work == work }) { return found }
            offset = page.next
        }
        return nil
    }

    private func post() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            let posted = try await AccountStore.shared.recommend(work: item.key, note: note.trimmingCharacters(in: .whitespacesAndNewlines))
            saved = posted
            note = posted.note
            self.posted += 1
            art.qr = ShareCardArt.qr(Audience.shareURL(recommendation: posted.id))
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func remove(_ recommendation: Audience.Recommendation) async {
        removing = true
        defer { removing = false }
        do {
            try await AccountStore.shared.deleteRecommendation(recommendation.id)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

#if !os(tvOS)
// MARK: Share a profile

/// The viewer's own profile, shared: its link, or a card with their newest titles.
struct ProfileShareSheet: View {
    let profile: Audience.Profile
    @Environment(\.dismiss) private var dismiss
    @State private var art = ShareCardArt()
    @State private var image: URL?

    private var person: Audience.Person {
        Audience.Person(id: profile.id, name: profile.name, avatar: profile.avatar, tier: profile.tier)
    }
    private var link: URL { Audience.shareURL(person: profile.id) }
    private var gridIsRecommendations: Bool { (profile.watched?.items ?? []).isEmpty }
    private var card: HistoryShareCard {
        HistoryShareCard(person: person, watched: profile.watched?.count, recommended: profile.recommendations?.count ?? 0,
                         gridIsRecommendations: gridIsRecommendations, link: link, art: art)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 10) {
                        SheetShareButton(url: link, title: L10n.text("Share Link"), symbol: "link", subject: person.shownName, prominent: true)
                            .accessibilityIdentifier("profile.shareLink")
                        if let image {
                            SheetShareButton(url: image, title: L10n.text("Share Image"), symbol: "photo")
                                .accessibilityIdentifier("profile.shareImage")
                        } else {
                            PendingShareButton(title: L10n.text("Share Image"))
                        }
                    }
                    CardPreview(card: card)
                    Text(L10n.text("Anyone with the link sees your name, picture and recommendations, and what you watched, played and read while Show History on My Profile is on."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: 520).frame(maxWidth: .infinity)
            }
            .navigationTitle(L10n.text("Share Profile"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        .presentationDetents([.large])
        .discoverSheetSize(width: 560, height: 780)
        .task { await prepare() }
    }

    private func prepare() async {
        art.qr = ShareCardArt.qr(link)
        let works = gridIsRecommendations ? (profile.recommendations?.items.map(\.work) ?? []) : (profile.watched?.items.map(\.work) ?? [])
        async let avatar = ShareCardArt.image(profile.avatar, pixels: 400)
        var posters: [URL] = []
        for work in works.prefix(12) where posters.count < 9 {
            if let poster = await WorkTitles.shared.load(work)?.poster { posters.append(poster) }
        }
        art.avatar = await avatar
        art.posters = await ShareCardArt.images(posters)
        image = ShareCardRenderer.png(card, name: "\(person.shownName) - Yingxia")
    }
}
#endif
