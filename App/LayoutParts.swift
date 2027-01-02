#if os(iOS)
import SwiftUI
import TVCore

/// A layout to look at or pick: the app's own, one on this device, or one of the store.
enum LayoutPick: Hashable, Identifiable {
    case standard, example, mine(PlayerLayoutLibrary.Item), store(LayoutStore.Layout)
    var id: String { switch self { case .standard: "standard"; case .example: "example"; case .mine(let item): item.id; case .store(let layout): layout.id } }

    /// The one on this device, also of a layout of the store.
    @MainActor var item: PlayerLayoutLibrary.Item? {
        switch self {
        case .standard, .example: nil
        case .mine(let item): PlayerLayoutLibrary.shared.items.first { $0.id == item.id }
        // What the viewer published is the one they made it from.
        case .store(let layout): PlayerLayoutLibrary.shared.item(store: layout.id) ?? LayoutShop.shared.mine(layout.id)?.local.flatMap { id in PlayerLayoutLibrary.shared.items.first { $0.id == id } }
        }
    }
    @MainActor var name: String { switch self { case .standard: L10n.text("Standard"); case .example: LayoutProject.example?.info.name ?? ""; case .mine(let item): (self.item ?? item).displayName; case .store(let layout): layout.name } }
    @MainActor var inUse: Bool { self == .standard ? PlayerLayoutLibrary.shared.chosen == nil : item.map { $0.id == PlayerLayoutLibrary.shared.chosen } ?? false }
    /// In use on every page it draws. With a page put back to standard, Use stays available: it is the only way back for
    /// pages whose own menu has none, as Watch Now and Discover (#11666).
    @MainActor var inUseWhole: Bool { inUse && (self == .standard || PlayerLayoutLibrary.shared.standardPages.isEmpty) }
    var about: String {
        switch self {
        case .standard: L10n.text("Yingxia's own pages. Start here to change just a little.")
        case .mine, .example: ""
        case .store(let layout): layout.about
        }
    }
    @MainActor var author: String {
        switch self {
        case .standard, .example: L10n.text("Yingxia")
        case .mine(let item): item.isOwn ? L10n.text("Made by you") : !item.author.isEmpty ? item.author : item.store != nil ? L10n.text("Yingxia") : item.address?.host() ?? ""
        case .store(let layout): layout.person?.shownName ?? L10n.text("Yingxia")
        }
    }
    /// The pages it draws, those that show best what it is like first.
    @MainActor var pages: [LayoutProject.Page] {
        let drawn: [LayoutProject.Page] = switch self {
        case .standard: LayoutProject.Page.allCases
        case .example: LayoutProject.example.map { Array($0.pages.keys) } ?? []
        case .mine(let item): item.pages?.compactMap(LayoutProject.Page.init) ?? [.player]
        case .store(let layout): layout.drawn
        }
        return LayoutShots.order.filter(drawn.contains)
    }
    /// Whether one's own may be made from it: what others publish says so itself.
    @MainActor var copies: Bool { switch self { case .standard, .example: true; case .mine(let item): item.store == nil || (LayoutShop.shared.known(item.store!)?.copies ?? (self.item ?? item).copies) == true; case .store(let layout): layout.copies || LayoutShop.shared.mine(layout.id) != nil } }
    /// In the store for points or for Pro, and the viewer hasn't it: its code can't be had.
    @MainActor var locked: Bool { if case .store(let layout) = self { !LayoutShop.shared.has(layout) } else { false } }
    /// It takes Pro to have it, before any price.
    @MainActor var needsPro: Bool { if case .store(let layout) = self { layout.proOnly && !AccountStore.shared.isPro && locked } else { false } }
    /// Whether its pages may go into a project of one's own: who bought it, or has it with Pro, may do that, without offering it to others.
    @MainActor var mixes: Bool { copies || (item?.store ?? { if case .store(let layout) = self { layout.id } else { nil } }()).map { id in LayoutShop.shared.bought.contains { $0.id == id } || LayoutShop.shared.known(id)?.proOnly == true } == true }
    /// The viewer's own in the store, which can be given another price there.
    @MainActor var offered: LayoutStore.Layout? { if case .store(let layout) = self { LayoutShop.shared.mine(layout.id) } else { item.flatMap { $0.isOwn ? LayoutShop.shared.published($0) : $0.store.flatMap(LayoutShop.shared.mine) } } }
    /// Pictures from the store; those of any other are taken here.
    var sent: [LayoutStore.Shot]? { switch self { case .standard, .example: nil; case .mine(let item): item.shots; case .store(let layout): layout.shots } }
    @MainActor func project() async throws -> LayoutProject {
        switch self {
        case .standard: if let standard = LayoutProject.standard { return standard } else { throw PlayerLayoutError.unreadable }
        case .example: if let example = LayoutProject.example { return example } else { throw PlayerLayoutError.unreadable }
        case .mine(let item): if let project = PlayerLayoutLibrary.shared.project(of: item.id) { return project } else { throw PlayerLayoutError.unreadable }
        case .store(let layout): return try await LayoutStore.project(layout)
        }
    }
    static func == (a: LayoutPick, b: LayoutPick) -> Bool {
        switch (a, b) {
        case (.standard, .standard), (.example, .example): true
        case (.mine(let a), .mine(let b)): a == b
        case (.store(let a), .store(let b)): a.id == b.id && a.version == b.version && a.likes == b.likes && a.uses == b.uses && a.cost == b.cost && a.proOnly == b.proOnly
        default: false
        }
    }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// A picture of a page, of the store or from this device.
struct LayoutPhoto: View {
    let url: URL?
    var pixels = 900
    /// Says that one from the store is still on its way, or didn't come: a slow network left an empty phone.
    var tells = false
    @State private var local: UIImage?
    var body: some View {
        Color.primary.opacity(0.06).overlay {
            if let url, url.isFileURL { if let local { Image(uiImage: local).resizable().scaledToFill().transition(.opacity) } }
            else if let url { LayoutSentPhoto(url: url, pixels: pixels, tells: tells).id(url) }
        }
        .task(id: url) {
            guard let url, url.isFileURL else { return }
            let side = CGFloat(pixels)
            let image = await UIImage(contentsOfFile: url.path())?.byPreparingThumbnail(ofSize: url.lastPathComponent == "player.jpg" ? CGSize(width: side, height: side * 0.46) : CGSize(width: side * 0.46, height: side))
            withAnimation(.easeOut(duration: 0.25)) { local = image }
        }
    }
}

private struct LayoutSentPhoto: View {
    let url: URL, pixels: Int, tells: Bool
    /// Known once it is there.
    @State private var aspect: CGFloat?
    @State private var failed = false
    @State private var tries = 0
    var body: some View {
        PosterImage(url: url, symbol: nil, aspect: $aspect, pixels: pixels, onFailure: { failed = true }).id(tries)
            .overlay {
                if tells, aspect == nil {
                    if !failed { ProgressView() }
                    else if pixels > 620 {
                        Button { failed = false; tries += 1 } label: {
                            VStack(spacing: 10) { Image(systemName: "wifi.exclamationmark").font(.title2); Text(L10n.text("Couldn't load the picture.")).font(.footnote); Text(L10n.text("Try Again")).font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(height: 36).background(.primary.opacity(0.1), in: Capsule()) }
                                .multilineTextAlignment(.center).padding(14).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
                        }.buttonStyle(.plain)
                    } else { Image(systemName: "wifi.exclamationmark").font(.title3).foregroundStyle(.secondary) }
                }
            }
    }
}

/// A page in an iPhone, upright or, for the player, on its side. `width` is the short side.
struct LayoutPhone: View {
    let url: URL?
    let page: LayoutProject.Page?
    let width: CGFloat
    var failure: String?
    static func height(_ width: CGFloat) -> CGFloat { width * LayoutPreview.size.height / LayoutPreview.size.width }
    var body: some View {
        let long = Self.height(width), side = page == .player, radius = width * 0.135
        LayoutPhoto(url: url, pixels: width > 170 ? 1200 : 620, tells: true)
            .overlay {
                if let failure { VStack(spacing: 8) { Image(systemName: "exclamationmark.triangle").font(.title3); if width > 170 { Text(failure).font(.caption).multilineTextAlignment(.center).lineLimit(6) } }.foregroundStyle(.secondary).padding(14) }
                else if url == nil { ProgressView() }
            }
            .frame(width: side ? long : width, height: side ? width : long)
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .padding(width * 0.022)
            .background(Color(white: 0.07), in: .rect(cornerRadius: radius * 1.16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: radius * 1.16, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.12), .white.opacity(0.3)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: max(0.8, width * 0.006)) }
            .accessibilityElement().accessibilityLabel(page.map(PlayerLayoutsView.name) ?? "").accessibilityAddTraits(.isImage)
    }
}

/// The pictures of a layout, from the store or taken here as they are needed.
struct LayoutPictures<Content: View>: View {
    let pick: LayoutPick
    /// Only this many of its pages, the best first.
    var most: Int?
    @ViewBuilder let content: ([(page: LayoutProject.Page, url: URL?, failure: String?)]) -> Content
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var project: LayoutProject?
    private struct Ask: Hashable { let id: String, dark: Bool, revision: Int, version: String }
    var body: some View {
        content(pictures)
            .task(id: Ask(id: pick.id, dark: scheme == .dark, revision: PlayerLayoutLibrary.shared.revision, version: pick.item?.version ?? "")) {
                guard pick.sent?.isEmpty ?? true, let project = try? await pick.project() else { return }
                self.project = project
                await LayoutShots.shared.take(project, wanted, dark: scheme == .dark, store: store)
            }
    }
    private var wanted: [LayoutProject.Page] { Array(pick.pages.prefix(most ?? 20)) }
    private var pictures: [(page: LayoutProject.Page, url: URL?, failure: String?)] {
        if let sent = pick.sent, !sent.isEmpty { return sent.prefix(most ?? 20).compactMap { shot in LayoutProject.Page(rawValue: shot.page).map { ($0, shot.url, nil) } } }
        let key = project.map { LayoutShots.key($0, dark: scheme == .dark) }
        return wanted.map { page in (page, key.flatMap { LayoutShots.shared.taken[$0]?[page] }, key.flatMap { LayoutShots.shared.failures[$0]?[page] }) }
    }
}

/// The light of a layout's own colours behind its pictures.
struct LayoutGlow: View {
    let url: URL?
    var body: some View {
        // Decoded this small it is all colour, so the blur costs next to nothing while it moves.
        LayoutPhoto(url: url, pixels: 90).scaleEffect(1.5).blur(radius: 44, opaque: true).overlay(.black.opacity(0.18)).clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// A layout on a shelf or in the store: its first page in a phone, coming up out of its own light.
struct LayoutCard: View {
    let pick: LayoutPick
    var height: CGFloat = 268
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            LayoutPictures(pick: pick, most: 2) { pictures in
                let first = pictures.first
                GeometryReader { room in
                    let phone = min(room.size.width * 0.6, 170)
                    ZStack(alignment: .top) {
                        LayoutGlow(url: first?.url)
                        if pictures.count > 1, pictures[1].page != .player {
                            LayoutPhone(url: pictures[1].url, page: pictures[1].page, width: phone * 0.86, failure: pictures[1].failure).rotationEffect(.degrees(7), anchor: .bottom).offset(x: phone * 0.36, y: height * 0.17)
                        }
                        LayoutPhone(url: first?.url, page: first?.page, width: first?.page == .player ? phone * 0.62 : phone, failure: first?.failure)
                            .shadow(color: .black.opacity(0.35), radius: 16, y: 10)
                            .offset(x: pictures.count > 1 && pictures[1].page != .player ? -phone * 0.16 : 0, y: first?.page == .player ? height * 0.3 : height * 0.09)
                    }
                    .frame(width: room.size.width, height: height, alignment: .top)
                }
            }
            .frame(height: height)
            .accessibilityHidden(true)
            .clipShape(.rect(cornerRadius: 24, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1) }
            // One page to add to a project, not a look for the whole app.
            .overlay(alignment: .topLeading) { if pick.pages.count == 1, let page = pick.pages.first { LayoutBadge(text: PlayerLayoutsView.name(page), symbol: "puzzlepiece.fill").padding(10) } }
            .overlay(alignment: .topTrailing) {
                if pick.inUse { LayoutBadge(text: L10n.text("In Use"), symbol: "checkmark").padding(10) }
            }
            // At the foot: the page's name takes the top.
            .overlay(alignment: .bottomTrailing) {
                if case .store(let layout) = pick, layout.cost > 0 || layout.proOnly {
                    HStack(spacing: 6) {
                        if layout.proOnly { LayoutPro(locked: pick.needsPro) }
                        if layout.cost > 0 { if pick.locked || LayoutShop.shared.mine(layout.id) != nil { LayoutPrice(points: layout.cost) } else { LayoutBadge(text: L10n.text("Bought"), symbol: "checkmark") } }
                    }.padding(10)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(pick.name).font(.headline).lineLimit(1)
                HStack(spacing: 5) {
                    if case .store(let layout) = pick, let person = layout.person { AudienceAvatar(person: person, size: 16) }
                    Text(pick.author).lineLimit(1)
                    if case .store(let layout) = pick, layout.uses > 0 { Spacer(minLength: 4); Image(systemName: "arrow.down.circle"); Text(layout.uses.formatted(.number.notation(.compactName))).monospacedDigit() }
                }.font(.footnote).foregroundStyle(.secondary)
            }.padding(.horizontal, 4)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine).accessibilityAddTraits(pick.inUse ? [.isButton, .isSelected] : .isButton)
    }
}

/// What a layout costs, on its card: gold, as points are everywhere.
struct LayoutPrice: View {
    let points: Int
    var body: some View {
        HStack(spacing: 4) { Image(systemName: "star.fill").font(.caption2); Text(points.formatted()).monospacedDigit() }
            .font(.footnote.weight(.bold)).foregroundStyle(MemberCard.ink).padding(.horizontal, 10).padding(.vertical, 5).background(MemberCard.gold, in: Capsule())
            .accessibilityElement(children: .ignore).accessibilityLabel(points == 1 ? L10n.text("1 point") : L10n.text("%lld points", points))
    }
}

/// Only for who has Pro, on its card: with a lock until the viewer has it.
struct LayoutPro: View {
    let locked: Bool
    var body: some View {
        HStack(spacing: 4) { if locked { Image(systemName: "lock.fill").font(.caption2) }; Text(L10n.text("Pro")) }
            .font(.footnote.weight(.bold)).foregroundStyle(MemberCard.ink).padding(.horizontal, 10).padding(.vertical, 5).background(MemberCard.gold, in: Capsule())
            .accessibilityElement(children: .ignore).accessibilityLabel(L10n.text("Only for Pro Members"))
    }
}

struct LayoutBadge: View {
    let text: String, symbol: String
    var body: some View { Label(text, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 5).background(.black.opacity(0.5), in: Capsule()) }
}

/// A large button over a layout's own light: white, or see-through.
struct LayoutButtonStyle: ButtonStyle {
    var prominent = true
    /// As wide as it can be, beside others of the same width.
    var fills = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(prominent ? .black : .white).padding(.horizontal, fills ? 12 : 22).frame(maxWidth: fills ? .infinity : nil, minHeight: 48)
            .background(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.2)), in: Capsule())
            .opacity(enabled ? configuration.isPressed ? 0.7 : 1 : 0.5).scaleEffect(configuration.isPressed ? 0.97 : 1).animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

/// What putting a layout in use is at.
enum LayoutStep { case getting, drawing, done }

/// The layouts of the store as the page has them: kept while the app runs, asked for again when the page opens.
@MainActor @Observable final class LayoutShop {
    static let shared = LayoutShop()
    private(set) var themes: [LayoutStore.Layout] = []
    private(set) var popular: [LayoutStore.Layout] = []
    private(set) var fresh: [LayoutStore.Layout] = []
    private(set) var published: [LayoutStore.Layout] = []
    private(set) var liked: Set<String> = []
    /// Paid for, also those no longer in the store.
    private(set) var bought: [LayoutStore.Layout] = []
    private(set) var failure: String?
    private(set) var loading = false
    @ObservationIgnored private var asked: Date?

    func load(again: Bool = false) async {
        guard !loading, again || asked.map({ $0.timeIntervalSinceNow < -120 }) ?? true else { return }
        loading = true; defer { loading = false }
        do {
            let pro = AccountStore.shared.proAvailable
            async let themes = LayoutStore.list(.themes, sort: .featured, pro: pro), popular = LayoutStore.list(.store, sort: .popular, pro: pro), fresh = LayoutStore.list(.store, sort: .new, pro: pro)
            let found = try await (themes.layouts, popular.layouts, fresh.layouts)
            (self.themes, self.popular, self.fresh) = found
            asked = .now; failure = nil
        } catch is CancellationError {} catch { failure = error.localizedDescription }
        await loadMine()
    }
    func loadMine() async {
        guard AccountStore.shared.signedIn else { published = []; liked = []; bought = []; return }
        guard let mine = try? await AccountStore.shared.myLayouts() else { return }
        published = mine.layouts; liked = Set(mine.liked); bought = mine.bought ?? []
    }
    /// Whether its code opens for the viewer: free and not only for Pro unless they have it, their own, bought, or taken in before.
    func has(_ layout: LayoutStore.Layout) -> Bool { layout.cost == 0 && (!layout.proOnly || AccountStore.shared.isPro) || mine(layout.id) != nil || bought.contains { $0.id == layout.id } || PlayerLayoutLibrary.shared.item(store: layout.id) != nil }
    func buy(_ layout: LayoutStore.Layout) async throws {
        try await AccountStore.shared.buyLayout(layout.id, price: layout.cost)
        await loadMine()
        // Paid: known here even when the list couldn't be read just now.
        if !bought.contains(where: { $0.id == layout.id }) { bought.insert(layout, at: 0) }
    }
    func known(_ id: String) -> LayoutStore.Layout? { (themes + popular + fresh + published + bought).first { $0.id == id } }
    /// The viewer's own, in the store.
    func mine(_ id: String) -> LayoutStore.Layout? { published.first { $0.id == id } }
    func published(_ item: PlayerLayoutLibrary.Item, only pages: Set<LayoutProject.Page>? = nil) -> LayoutStore.Layout? { let key = LayoutProject.storeKey(item.id, only: pages); return published.first { $0.local == key } }
    func like(_ id: String, _ on: Bool) async throws {
        if on { liked.insert(id) } else { liked.remove(id) }
        do { try await AccountStore.shared.likeLayout(id, on) } catch { if on { liked.remove(id) } else { liked.insert(id) }; throw error }
    }
    /// Shown with what it costs now everywhere, as the store's lists may be a minute old.
    func edit(_ id: String, price: Int, pro: Bool, copies: Bool) async throws {
        try await AccountStore.shared.editLayout(id, price: price, pro: pro, copies: copies)
        await loadMine()
        guard let now = mine(id) else { return }
        for list in [\LayoutShop.popular, \LayoutShop.fresh] { if let at = self[keyPath: list].firstIndex(where: { $0.id == id }) { self[keyPath: list][at] = now } }
    }
    func changed() async { asked = nil; await load(again: true) }

    /// Puts a layout in use, taking it in first when it isn't on this device or has a newer version.
    /// `step` says what it is at. The pages open behind this one are all drawn again at once, which holds the app for a moment:
    /// that is on the screen before it begins, and until it is over.
    static func use(_ pick: LayoutPick, step: (LayoutStep) -> Void) async throws {
        let library = PlayerLayoutLibrary.shared
        guard case .store(let layout) = pick else { return await choose(pick.item?.id, step) }
        var item = pick.item
        if item?.isOwn != true, item?.storeVersion != layout.version { step(.getting); item = try await library.install(layout) }
        await choose(item?.id, step)
        if AccountStore.shared.signedIn { Task { try? await AccountStore.shared.usedLayout(layout.id) } }
    }
    private static func choose(_ id: String?, _ step: (LayoutStep) -> Void) async {
        step(.drawing)
        try? await Task.sleep(for: .milliseconds(350))
        PlayerLayoutLibrary.shared.choose(id)
        // Goes on when the pages are drawn.
        for _ in 0..<2 { try? await Task.sleep(for: .milliseconds(60)) }
    }
    /// Takes `pick` into one of the viewer's own, or into a duplicate of it, and puts that in use.
    static func take(_ pick: LayoutPick, into id: String, _ way: PlayerLayoutLibrary.Taking, duplicate: Bool) async throws -> PlayerLayoutLibrary.Item {
        let library = PlayerLayoutLibrary.shared, project = try await pick.project()
        let origin: String? = if case .store(let layout) = pick, shared.mine(layout.id) == nil { layout.id } else { pick.item?.copyOf ?? pick.item?.store }
        let item = try await library.take(project, named: pick.name, from: origin, into: id, way, duplicate: duplicate)
        // Made from someone else's: by a name that says whose it is now.
        if let from = library.items.first(where: { $0.id == id }), !from.isOwn { library.note(item.id, L10n.text("My %@", from.displayName)) }
        library.choose(item.id)
        return library.items.first { $0.id == item.id } ?? item
    }
    /// A layout of one's own that starts as `pick` is.
    static func copy(_ pick: LayoutPick, named name: String, step: (LayoutStep) -> Void) async throws -> PlayerLayoutLibrary.Item {
        step(.getting)
        var project = try await pick.project()
        if project.isFolder, var manifest = (project.files[LayoutProject.manifest]?.data(using: .utf8)).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] {
            manifest["name"] = name; manifest["author"] = AccountStore.shared.account?.displayName ?? ""; manifest["version"] = "1"
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            project = try project.with(LayoutProject.manifest, String(decoding: data, as: UTF8.self))
        }
        var origin: String?
        if case .store(let layout) = pick { origin = layout.id }
        let item = try await PlayerLayoutLibrary.shared.keep(project, named: name, from: origin)
        await choose(item.id, step)
        return item
    }
}
#endif
