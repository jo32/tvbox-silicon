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

    /// Apple TV: Unlike in the focused card's menu (press and hold). The remote cannot reach a heart drawn on a card, so
    /// favorites lists show none there. Elsewhere the heart stays and this does nothing.
    @ViewBuilder func favoriteMenu(_ item: FavoriteItem, name: String) -> some View {
        #if os(tvOS)
        contextMenu { FavoriteMenuButton(item: item, name: name) }
        #else
        self
        #endif
    }
}

struct FavoriteMenuButton: View {
    @Environment(Store.self) private var store
    let item: FavoriteItem
    let name: String
    var body: some View {
        let on = store.favorites.contains(item)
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
