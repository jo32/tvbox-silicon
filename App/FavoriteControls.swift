import SwiftUI
import TVCore


extension View {
    /// The round badge of a control drawn on poster artwork (the heart, a card's details and remove buttons): one size
    /// and one dark plate for all of them, so a row of them reads as a set. Off, a 44-point plain hit area.
    @ViewBuilder func artworkBadge(_ on: Bool = true, fill: Color? = nil) -> some View {
        if on {
            #if os(tvOS)
            frame(width: 28, height: 28)
                .background(Circle().fill(fill ?? .black.opacity(0.55)))
                .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                .contentShape(Circle())
            #else
            // Dark Liquid Glass where the system draws it, so the artwork shows through; a dark plate before it.
            frame(width: 30, height: 30)
                .glassOrFill(.regular.tint(fill ?? .black.opacity(0.25)), fill ?? .black.opacity(0.55), in: Circle())
                .environment(\.colorScheme, .dark)
                .shadow(color: .black.opacity(0.22), radius: 4, y: 1)
                .contentShape(Circle())
            #endif
        } else {
            frame(width: 44, height: 44)
        }
    }

    /// A favorite's menu on the Favorites page: Pin to Top and its folders (#7190, #1540), and Unlike, which is how
    /// Apple TV's remote removes it (it cannot reach a heart drawn on a card). `hasMenu`: the card has a menu of its own,
    /// which shows the same through `FavoriteMenuButton`.
    @ViewBuilder func favoriteMenu(_ item: FavoriteItem, name: String, hasMenu: Bool = false) -> some View {
        if hasMenu {
            self
        } else {
            contextMenu { FavoriteMenuButton(item: item, name: name) }
        }
    }
}

struct FavoriteMenuButton: View {
    @Environment(Store.self) private var store
    let item: FavoriteItem
    let name: String
    var body: some View {
        let on = store.favorites.contains(item)
        // On the Favorites page, Pin to Top and the folders first.
        FavoriteShelfMenuItems(item: item)
        // A menu row is short: the title is already on the card it was opened from.
        Button(L10n.text(on ? "Unlike" : "Like"), systemImage: on ? "heart.slash" : "heart") {
            store.favorites.toggle(item)
        }
        .accessibilityLabel(on ? L10n.text("Remove %@ from favorites", name) : L10n.text("Add %@ to favorites", name))
    }
}

/// The player's own Like (#6428): the same item the history row saves, so a title can be kept without leaving playback.
/// A live channel or a plain link has no history context, so no favorite to offer.
struct PlayerFavoriteButton: View {
    @Environment(Store.self) private var store
    let channel: Channel
    var body: some View {
        if let context = channel.historyContext {
            let item = context.favoriteItem()
            let on = store.favorites.contains(item)
            Button { store.favorites.toggle(item) } label: {
                Label(L10n.text(on ? "Unlike" : "Like"), menuIcon: on ? "heart.slash" : "heart")
            }
            .accessibilityLabel(on ? L10n.text("Remove %@ from favorites", context.displayName) : L10n.text("Add %@ to favorites", context.displayName))
        }
    }
}

/// A control on poster artwork beside the heart: a white glyph on the same badge. A destructive one turns rose under
/// the pointer, so the warning color shows only when it is about to be pressed.
struct ArtworkBadgeButton: View {
    let symbol: String
    let label: String
    var destructive = false
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .artworkBadge(fill: destructive && hovering ? Brand.rose : nil)
        }
        .buttonStyle(.plain)
        #if !os(tvOS)
        .onHover { hovering = $0 }
        #endif
        .animation(.smooth(duration: 0.12), value: hovering)
        .accessibilityLabel(label).help(label)
    }
}
struct FavoriteHeartButton: View {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: FavoriteItem
    let name: String
    /// Draws a dark badge so the heart stays readable on poster artwork.
    var onArtwork = false
    /// An empty artwork heart stays hidden until this is true. A saved heart ignores it.
    var revealed = true
    var iconSize: CGFloat?
    @State private var heartScale: CGFloat = 1
    @State private var particleProgress: CGFloat = 0
    @State private var isCelebrating = false
    @State private var celebrationID = 0

    private static let particleColors: [Color] = [
        .red, .orange, .yellow, .green, .mint, .blue, .purple, .pink
    ]

    private var heartSize: CGFloat { onArtwork ? 14 : (iconSize ?? 20) }

    var body: some View {
        let on = store.favorites.contains(item)
        let shown = on || !onArtwork || revealed
        Button {
            guard !isCelebrating else { return }
            store.favorites.toggle(item)
            if !on {
                startCelebration()
            }
        } label: {
            ZStack {
                if isCelebrating {
                    ForEach(Self.particleColors.indices, id: \.self) { index in
                        particle(index: index)
                    }
                }

                Image(systemName: on ? "heart.fill" : "heart")
                    .font(onArtwork ? .system(size: 14, weight: .semibold) : iconSize.map { .system(size: $0, weight: .semibold) } ?? .title3)
                    // The app's own heart colors, as every other heart draws them: rose when saved, white on artwork.
                    .foregroundStyle(on ? Brand.rose : (onArtwork ? Color.white : Color.secondary))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .scaleEffect(heartScale)
            }
            .artworkBadge(onArtwork)
        }
        .buttonStyle(.plain)
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
        .accessibilityLabel(on ? L10n.text("Remove %@ from favorites", name) : L10n.text("Add %@ to favorites", name))
        .task(id: celebrationID) {
            await runCelebration(id: celebrationID)
        }
        .onChange(of: item) { _, _ in
            cancelCelebration()
        }
        .onChange(of: on) { _, newValue in
            if !newValue {
                cancelCelebration()
            }
        }
        .onChange(of: reduceMotion) { _, newValue in
            if newValue {
                cancelCelebration()
            }
        }
        .onDisappear {
            cancelCelebration()
        }
    }

    private func particle(index: Int) -> some View {
        let angle = Double(index) * .pi / 4 - .pi / 2
        let distance = heartSize * (index.isMultiple(of: 2) ? 1.3 : 1.05)
        let size = max(4, heartSize * 0.34)
        return Circle()
            .fill(Self.particleColors[index])
            .frame(width: size, height: size)
            .scaleEffect(1 - particleProgress * 0.35)
            .offset(
                x: CGFloat(cos(angle)) * distance * particleProgress,
                y: CGFloat(sin(angle)) * distance * particleProgress
            )
            .opacity(Double(1 - particleProgress * particleProgress))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func startCelebration() {
        guard !reduceMotion, !isCelebrating else { return }
        heartScale = 1
        particleProgress = 0
        isCelebrating = true
        celebrationID += 1
    }

    private func cancelCelebration() {
        guard isCelebrating else { return }
        celebrationID += 1
        isCelebrating = false
        heartScale = 1
        particleProgress = 0
    }

    @MainActor
    private func runCelebration(id: Int) async {
        guard !Task.isCancelled, id == celebrationID, isCelebrating, !reduceMotion else { return }
        defer {
            if id == celebrationID {
                isCelebrating = false
                heartScale = 1
                particleProgress = 0
            }
        }

        withAnimation(.easeOut(duration: 0.09)) {
            heartScale = 0.8
        }
        guard await wait(milliseconds: 90, id: id) else { return }

        withAnimation(.easeOut(duration: 0.21)) {
            heartScale = 1.2
        }
        withAnimation(.easeOut(duration: 0.51)) {
            particleProgress = 1
        }
        guard await wait(milliseconds: 210, id: id) else { return }

        withAnimation(.easeInOut(duration: 0.3)) {
            heartScale = 1
        }
        _ = await wait(milliseconds: 300, id: id)
    }

    @MainActor
    private func wait(milliseconds: Int, id: Int) async -> Bool {
        do {
            try await Task.sleep(for: .milliseconds(milliseconds))
        } catch {
            return false
        }
        return !Task.isCancelled && id == celebrationID && isCelebrating
    }
}

// MARK: The Favorites page's pins and folders (#7190, #1540, #1884)

/// What a favorite's menu on the Favorites page can ask of the page: naming a new folder for it. Nil off that page,
/// where the menus have no pins or folders. Apple TV has no naming (no text alerts on its pages): its folders are made
/// on an iPhone, iPad or Mac and arrive by iCloud.
struct FavoriteShelfActions {
    var newFolder: ((FavoriteItem) -> Void)?
}

extension EnvironmentValues {
    @Entry var favoritesShelf: FavoriteShelfActions? = nil
}

/// Pin to Top and the viewer's folders, in a favorite's menu on the Favorites page.
struct FavoriteShelfMenuItems: View {
    @Environment(Store.self) private var store
    @Environment(\.favoritesShelf) private var shelf
    let item: FavoriteItem
    var body: some View {
        // The saved item: a live room is saved under its address, and its menu may hold a newer copy of the channel.
        if let shelf, let saved = store.favorites.items.first(where: { $0.matches(item) }) {
            let favorites = store.favorites
            if favorites.isPinned(saved) {
                Button(L10n.text("Unpin"), menuIcon: "pin") { withAnimation(.smooth) { favorites.unpin(saved) } }
            } else {
                Button(L10n.text("Pin to Top"), menuIcon: "pin") { withAnimation(.smooth) { favorites.pin(saved) } }
                    .accessibilityIdentifier("favorites.pin")
            }
            #if os(tvOS)
            // Apple TV's menus don't nest: one row per folder.
            ForEach(favorites.folders) { folder in
                if favorites.isInFolder(saved, folder.id) {
                    Button(L10n.text("Remove from “%@”", folder.name), menuIcon: "folder.badge.minus") {
                        favorites.setItem(saved, inFolder: folder.id, false)
                    }
                } else {
                    Button(L10n.text("Add to “%@”", folder.name), menuIcon: "folder") { favorites.setItem(saved, inFolder: folder.id, true) }
                }
            }
            #else
            Menu(L10n.text("Add to Folder"), menuIcon: "folder") {
                ForEach(favorites.folders) { folder in
                    Toggle(folder.name, menuIcon: "folder", isOn: Binding(get: { favorites.isInFolder(saved, folder.id) },
                                                                        set: { favorites.setItem(saved, inFolder: folder.id, $0) }))
                }
                if let newFolder = shelf.newFolder {
                    if !favorites.folders.isEmpty { Divider() }
                    Button(L10n.text("New Folder…"), menuIcon: "folder.badge.plus") { newFolder(saved) }
                }
            }
            .accessibilityIdentifier("favorites.addToFolder")
            #endif
        }
    }
}

#if !os(tvOS)
/// How big the Favorites page draws its posters (#4469): Medium is the usual three to a row on a phone, Large two.
enum FavoritePosterSize: String, CaseIterable, Identifiable {
    case large, medium
    static let key = "favorites.posterSize"
    var id: String { rawValue }
    var columns: [GridItem] {
        [GridItem(.adaptive(minimum: self == .large ? Layout.posterMin * 1.45 : Layout.posterMin), spacing: Layout.gridSpacing, alignment: .top)]
    }
}

/// Naming a folder of favorites: a new one (with the favorite it was made for) or one being renamed.
enum FavoriteFolderNaming: Identifiable {
    case new(FavoriteItem?)
    case rename(FavoriteFolder)
    var id: String {
        switch self {
        case .new(let item): "new." + (item?.key ?? "")
        case .rename(let folder): "rename." + folder.id
        }
    }
}

/// The alert that names a new folder of favorites or renames one. A new folder is handed to `created`, so the page
/// can show it.
struct FavoriteFolderNamer: ViewModifier {
    @Environment(Store.self) private var store
    @Binding var naming: FavoriteFolderNaming?
    var created: ((String) -> Void)? = nil
    @State private var name = ""
    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField(L10n.text("Name"), text: $name)
                    .onChange(of: name) { _, value in
                        if value.count > Favorites.maxFolderNameLength { name = String(value.prefix(Favorites.maxFolderNameLength)) }
                    }
                Button(L10n.text("Cancel"), role: .cancel) {}
                Button(L10n.text(isNew ? "Create" : "Rename"), action: commit)
            } message: {
                if isNew { Text(L10n.text("Put favorites in it from their menus, then pick it above the list.")) }
            }
            .onChange(of: naming?.id) {
                if case .rename(let folder) = naming { name = folder.name } else { name = "" }
                #if DEBUG
                if case .new = naming, let typed = UserDefaults.standard.string(forKey: "qaNewGroupName") { name = typed }
                #endif
            }
    }

    private var isNew: Bool { if case .new = naming { true } else { false } }
    private var title: String { L10n.text(isNew ? "New Folder" : "Rename Folder") }

    private func commit() {
        switch naming {
        case .new(let item):
            let id = withAnimation(.smooth) { store.favorites.createFolder(named: name, with: item.map { [$0] } ?? []) }
            // Made for one favorite: it goes in, and the page stays where it was.
            if let id, item == nil { created?(id) }
        case .rename(let folder): store.favorites.renameFolder(folder.id, to: name)
        case nil: break
        }
        naming = nil
    }
}

extension View {
    func favoriteFolderNaming(_ naming: Binding<FavoriteFolderNaming?>, created: ((String) -> Void)? = nil) -> some View {
        modifier(FavoriteFolderNamer(naming: naming, created: created))
    }
}
#endif
