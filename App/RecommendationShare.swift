import SwiftUI
import TVCore
#if !os(tvOS)
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers
#endif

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

#if !os(tvOS)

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

/// A recommendation as a picture: the title's poster over its blurred art, the note as a quote, who wrote it, and the
/// link with its QR code.
struct RecommendationShareCard: View {
    let item: TMDBCatalog.Item
    let note: String
    let person: Audience.Person
    let link: URL?
    let art: ShareCardArt

    private var trimmed: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var noteSize: CGFloat { trimmed.count < 70 ? 21 : trimmed.count < 180 ? 18 : 15.5 }

    var body: some View {
        VStack(spacing: 0) {
            CardParts.brand(L10n.text("Recommends"))
            CardParts.poster(art.poster, width: 150, radius: 14)
                .shadow(color: .black.opacity(0.55), radius: 22, y: 12)
                .padding(.top, 26)
            Text(item.name).font(.system(size: 25, weight: .bold, design: .serif))
                .multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.7)
                .padding(.top, 18)
            Text(item.cardSubtitle).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                .padding(.top, 4)
            if !trimmed.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "quote.opening").font(.system(size: 20, weight: .bold))
                        .foregroundStyle(AudienceAvatar.tierStyle(person) ?? AnyShapeStyle(Color.white.opacity(0.75)))
                    Text(trimmed).font(.system(size: noteSize, weight: .regular, design: .serif)).italic()
                        .lineSpacing(noteSize * 0.22).fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.13), lineWidth: 0.5) }
                .padding(.top, 22)
            }
            HStack(spacing: 11) {
                CardParts.avatar(person, picture: art.avatar, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    CardParts.name(person, size: 15)
                    Text(L10n.text("Recommended on Yingxia")).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 20).padding(.bottom, 18)
            CardParts.footer(link, qr: art.qr)
        }
        .padding(24)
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

// MARK: Recommend a title

/// From a title's page: write a note, see the card, recommend it (on the profile and at its link), then share the link
/// or the picture. A title recommended before opens with its note, and keeps its link when the note changes.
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

    private var person: Audience.Person { .me ?? Audience.Person(name: "", avatar: nil) }
    private var link: URL? { saved.map { Audience.shareURL(recommendation: $0.id) } }
    private var changed: Bool { note.trimmingCharacters(in: .whitespacesAndNewlines) != (saved?.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private var card: RecommendationShareCard { RecommendationShareCard(item: item, note: note, person: person, link: link, art: art) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    editor
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
                    }
                    actions
                    CardPreview(card: card).padding(.top, 6)
                    Text(L10n.text("Your recommendation shows on your profile, with your name and picture. Anyone with its link can see it."))
                        .font(.footnote).foregroundStyle(.secondary)
                    removeButton
                }
                .padding(20)
                .frame(maxWidth: 520).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(L10n.text("Recommend"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .discoverSheetSize(width: 560, height: 780)
        .task { await prepare() }
        // The picture follows the note a moment after typing stops.
        .task(id: "\(note)|\(saved?.id ?? "")|\(art.poster != nil)|\(art.avatar != nil)") {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            image = ShareCardRenderer.png(card, name: "\(item.name) - Yingxia")
            imageNote = note
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                PosterImage(url: item.poster).frame(width: 44, height: 66)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.headline).lineLimit(2)
                    Text(item.cardSubtitle).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $note)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 110, maxHeight: 200)
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .accessibilityIdentifier("recommend.note")
                    .disabled(loading)
                if note.isEmpty {
                    Text(L10n.text("Why should people watch it?")).foregroundStyle(.tertiary)
                        .padding(.horizontal, 11).padding(.vertical, 12).allowsHitTesting(false)
                }
            }
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack {
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Text(verbatim: "\(note.count)/\(Audience.Recommendation.noteLimit)").font(.caption).monospacedDigit()
                    .foregroundStyle(note.count > Audience.Recommendation.noteLimit - 40 ? Color.orange : Color.secondary)
            }
        }
        .onChange(of: note) { _, text in
            if text.count > Audience.Recommendation.noteLimit { note = String(text.prefix(Audience.Recommendation.noteLimit)) }
        }
    }

    /// One line of two buttons: Recommend (Update Note once the note changes) or, once recommended, Share Link; then
    /// Share Image.
    @ViewBuilder private var actions: some View {
        VStack(spacing: 10) {
            if saved != nil, !changed {
                Label(L10n.text("Recommended on your profile. Share it with a link or as a picture."), systemImage: "checkmark.circle.fill")
                    .font(.subheadline).foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                if saved == nil || changed {
                    Button { Task { await post() } } label: {
                        HStack(spacing: 6) {
                            if busy { ProgressView().controlSize(.small) }
                            Label(saved == nil ? L10n.text("Recommend") : L10n.text("Update Note"), systemImage: "quote.bubble.fill")
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(busy || loading)
                    .accessibilityIdentifier("recommend.post")
                } else if let link {
                    SheetShareButton(url: link, title: L10n.text("Share Link"), symbol: "link", subject: item.name)
                        .accessibilityIdentifier("recommend.shareLink")
                }
                if let image, imageNote == note {
                    SheetShareButton(url: image, title: L10n.text("Share Image"), symbol: "photo")
                        .accessibilityIdentifier("recommend.shareImage")
                } else {
                    PendingShareButton(title: L10n.text("Share Image"))
                }
            }
        }
    }

    /// At the foot of the sheet, away from the share buttons.
    @ViewBuilder private var removeButton: some View {
        if let saved, !changed {
            Button(role: .destructive) { Task { await remove(saved) } } label: {
                Text(L10n.text("Remove Recommendation")).font(.subheadline).foregroundStyle(.red)
                    .padding(.vertical, 8).padding(.horizontal, 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(removing)
            .accessibilityIdentifier("recommend.remove")
            .frame(maxWidth: .infinity)
        }
    }

    private func prepare() async {
        async let poster = ShareCardArt.image(item.poster)
        async let backdrop = ShareCardArt.image(item.backdrop, pixels: 800)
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
                    Text(L10n.text("Anyone with the link sees your name, picture and recommendations, and the titles you watched while Show History on My Profile is on."))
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
