import SwiftUI
import TVCore
import os

#if os(iOS)
// The top of Settings on iPhone and iPad: a soft glow behind the page, the storage card, the sync tiles and the grid of
// the app's own pages. The rows below them stay a plain grouped list.

// MARK: Glow

/// Light behind the Settings page: three slow blooms in the app icon's colours over the theme's canvas, moved by Core
/// Animation (`DriftingGlows`).
struct SettingsGlow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            let strength = scheme == .dark ? 1.0 : 0.6
            DriftingGlows(glows: [
                bloom(Color(red: 0.52, green: 0.38, blue: 1), radius: w * 0.95, opacity: 0.5 * strength,
                      from: CGPoint(x: w * 0.3, y: h * 0.08), to: CGPoint(x: w * 0.12, y: h * 0.02)),
                bloom(Color(red: 0.12, green: 0.62, blue: 1), radius: w * 0.8, opacity: 0.34 * strength,
                      from: CGPoint(x: w * 0.8, y: h * 0.18), to: CGPoint(x: w * 0.95, y: h * 0.26)),
                bloom(Color(red: 1, green: 0.4, blue: 0.62), radius: w * 0.85, opacity: 0.2 * strength,
                      from: CGPoint(x: w * 0.4, y: h * 0.62), to: CGPoint(x: w * 0.25, y: h * 0.72)),
            ], duration: 16, curve: [0.42, 0, 0.58, 1], still: reduceMotion)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func bloom(_ color: Color, radius: CGFloat, opacity: Double, from: CGPoint, to: CGPoint) -> DriftingGlows.Glow {
        let colors = [opacity, opacity * 0.35, 0].map { color.opacity($0).resolve(in: EnvironmentValues()) }
        return .init(colors: colors, size: CGSize(width: radius * 2, height: radius * 2), from: from, to: to)
    }
}

extension SettingsStyle {
    /// A frosted surface on the Settings page, with a quiet edge on themes where the material needs definition.
    static func glassPlate(radius: CGFloat) -> some View {
        SettingsGlassPlate(radius: radius)
    }
    /// A row of a frosted card, edge to edge: the list clips a section's rows to its rounded shape, so they read as
    /// one card while each stays a row (#4506). Material rather than glass, which would light every row's edge.
    static var glassRow: some View { SettingsGlassRow() }
}

private struct SettingsGlassRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.settingsGlow) private var onGlow

    var body: some View {
        if onGlow {
            // Over the main page's glow: a veil that keeps the glow's colour, as the glass cards around it do. The
            // near-white frost below turned these cards flat white (grey in Dark Mode) beside the tinted glass, so they
            // read as cards the glass hadn't reached. The glow is smooth, so a blur would show nothing.
            Rectangle().fill(.white.opacity(colorScheme == .dark ? 0.1 : 0.45))
        } else {
            // Light: near-white frost, so a card stands off the light canvas as the rows on other pages do; the bare
            // material went grey there.
            Rectangle().fill(.white.opacity(colorScheme == .dark ? 0.05 : 0.75)).frostedSurface(in: Rectangle())
        }
    }
}

private struct SettingsGlassPlate: View {
    let radius: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.settingsCardLit) private var lit

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // Interactive glass can light up under a touch on the tab bar or mini player (#7854).
        // On a button, let the button decide when its glass can respond.
        let style = lit == false ? GlassStyle.regular : .regular.interactive()
        shape.fill(.white.opacity(lit == true ? (colorScheme == .dark ? 0.1 : 0.3) : 0.035))
            .animation(.smooth(duration: 0.2), value: lit)
            .glassSurface(style, in: shape)
            .overlay {
                shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.1), lineWidth: 1)
            }
            .contentShape(shape)
    }
}

extension EnvironmentValues {
    /// Whether the rows are over the main Settings page's glow, among glass cards.
    @Entry var settingsGlow = false
    /// A card's button is pressed or under the pointer. Nil for glass outside a card button.
    @Entry var settingsCardLit: Bool? = nil
}

/// A Settings card as a button: under the pointer or pressed its glass lights up, and a press sinks it a little.
/// LiftButtonStyle fades the whole label instead, which faded the card's glass and edge with it.
struct SettingsCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { CardBody(configuration: configuration) }
    private struct CardBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .environment(\.iconActive, configuration.isPressed || hovering)
                .environment(\.settingsCardLit, configuration.isPressed || hovering)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.spring(response: 0.25, dampingFraction: 1), value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

extension View {
    /// A card on the glowing Settings page.
    func settingsCard(radius: CGFloat = 24) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background { SettingsStyle.glassPlate(radius: radius) }.contentShape(shape)
    }

    /// A list row of cards: no row fill or insets, and a cell that lets the cards draw past its edges.
    func settingsCardRow() -> some View {
        listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .background { UnclippedListCell() }
    }
}

/// Lets a row's cards draw past its cell. The list clips every cell to its section's rounded shape (a 26 pt corner),
/// and a row of cards fills its cell edge to edge, so the swell of a pressed card's glass (iOS 26 interactive glass)
/// was cut off flat at the row's top and bottom. The row has no fill of its own, so nothing else shows past it.
private struct UnclippedListCell: UIViewRepresentable {
    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ anchor: Anchor, context: Context) {}
    static func dismantleUIView(_ anchor: Anchor, coordinator: ()) { anchor.release() }

    final class Anchor: UIView {
        private weak var cell: UICollectionViewCell?
        private var clipped: NSKeyValueObservation?
        private var wasClipping = true

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var view = window == nil ? nil : superview
            while let current = view, !(current is UICollectionViewCell) { view = current.superview }
            let found = view as? UICollectionViewCell
            guard found !== cell else { return }
            release()
            guard let found else { return }
            cell = found
            wasClipping = found.clipsToBounds
            found.clipsToBounds = false
            // The list may set the clip again when it configures the cell; it stays off while this row is in the cell.
            clipped = found.layer.observe(\.masksToBounds, options: [.new]) { layer, _ in
                if layer.masksToBounds { layer.masksToBounds = false }
            }
        }

        /// The cell goes back to clipping when the row leaves it, for the row the list puts there next.
        func release() {
            clipped?.invalidate()
            clipped = nil
            cell?.clipsToBounds = wasClipping
            cell = nil
        }
    }
}

// MARK: Storage

/// What the app keeps on this device, by kind, measured by walking its own container.
struct StorageUsage: Sendable, Equatable {
    enum Kind: CaseIterable, Sendable {
        case downloads, reading, plugins, cache, other
        var title: String {
            switch self {
            case .downloads: L10n.text("Downloads")
            case .reading: L10n.text("Comics & Books")
            case .plugins: L10n.text("Plugins")
            case .cache: L10n.text("Cache")
            case .other: L10n.text("Other")
            }
        }
        var color: Color {
            switch self {
            case .downloads: Color(red: 0.19, green: 0.82, blue: 0.35)
            case .reading: Color(red: 1, green: 0.62, blue: 0.04)
            case .plugins: Color(red: 0.75, green: 0.35, blue: 0.95)
            case .cache: Color(red: 0.2, green: 0.68, blue: 0.9)
            case .other: Color(white: 0.56)
            }
        }
    }
    var bytes: [Kind: Int64]
    var total: Int64 { bytes.values.reduce(0, +) }

    /// The last measurement, so the card shows a number at once when Settings opens again.
    @MainActor static var last: StorageUsage?

    /// The last walk and when it finished. Opening Settings re-ran the whole container walk every time,
    /// and the pages under it walk the same container again for their own figures; a measurement this
    /// fresh is reused instead. Anything that frees space calls `invalidate()` so the card never shows
    /// a pre-clear number for longer than the clear itself.
    private nonisolated static let cached = OSAllocatedUnfairLock<(usage: StorageUsage, at: Date)?>(initialState: nil)
    private nonisolated static let cacheLifetime: TimeInterval = 30

    nonisolated static func invalidate() { cached.withLock { $0 = nil } }

    /// Every file in the container, sorted by where it lives. Slow with many downloaded segments: call it off the main actor.
    nonisolated static func measure() -> StorageUsage {
        if let hit = cached.withLock({ $0 }), Date().timeIntervalSince(hit.at) < cacheLifetime {
            return hit.usage
        }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        var bytes: [Kind: Int64] = [:]
        let walker = FileManager.default.enumerator(at: home, includingPropertiesForKeys: Array(keys), options: [],
                                                    errorHandler: { _, _ in true })
        while let url = walker?.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            bytes[kind(of: url.path), default: 0] += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        let usage = StorageUsage(bytes: bytes)
        cached.withLock { $0 = (usage, Date()) }
        return usage
    }

    /// By the folder a file is in (DownloadLibrary.defaultRoot, MangaLibrary, the plugin hosts' storage roots).
    nonisolated static func kind(of path: String) -> Kind {
        if path.contains("/Library/Application Support/Downloads/") { return .downloads }
        // Cache is exactly what Clear Local Cache removes (#6426), the comic page cache included (#4985), so clearing
        // empties it. Counting all of Caches and tmp, the slice stayed as large after clearing.
        if LocalCacheFiles.clears(path) { return .cache }
        if ["/com.tvbox.yingxia/Manga", "/com.tvbox.yingxia/Novel"].contains(where: path.contains) { return .reading }
        if ["/com.tvbox.yingxia/Embedded", "/com.tvbox.yingxia/JarHost", "/com.tvbox.yingxia/PluginDownloads",
            "/com.tvbox.yingxia/LXSources", "/com.tvbox.yingxia/MusicExtensions",
            "/com.tvbox.yingxia/Scripts"].contains(where: path.contains) { return .plugins }
        // The rest of Caches and tmp: Clear Local Cache never touches it (`LocalCacheFiles`).
        return .other
    }
}

/// The Settings storage card: the total, one bar split by kind, and the kinds' colours. Opens Local Cache.
struct StorageUsageCard: View {
    @State private var usage = StorageUsage.last
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L10n.text("Storage")).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(usage.map { Self.format($0.total) } ?? "—")
                    .font(.title3.weight(.semibold)).monospacedDigit()
                    .contentTransition(.numericText())
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            bar.frame(height: 12)
            FlowLayout(spacing: 12) {
                ForEach(kinds, id: \.self) { kind in
                    HStack(spacing: 5) {
                        Circle().fill(kind.color).frame(width: 8, height: 8)
                        Text(kind.title).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .settingsCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .task {
            let measured = await Task.detached(priority: .utility) { StorageUsage.measure() }.value
            StorageUsage.last = measured
            withAnimation(.smooth(duration: 0.5)) { usage = measured }
        }
    }

    /// The kinds that take any room, largest first; all of them while measuring, so the legend doesn't jump much.
    private var kinds: [StorageUsage.Kind] {
        guard let usage else { return StorageUsage.Kind.allCases }
        let shown = StorageUsage.Kind.allCases.filter { (usage.bytes[$0] ?? 0) > 0 }
        return shown.isEmpty ? StorageUsage.Kind.allCases : shown
    }

    private var bar: some View {
        GeometryReader { proxy in
            let total = Double(max(usage?.total ?? 0, 1))
            let shown = kinds.filter { (usage?.bytes[$0] ?? 0) > 0 }
            let gaps = CGFloat(max(shown.count - 1, 0)) * 2
            HStack(spacing: 2) {
                ForEach(shown, id: \.self) { kind in
                    // Each kind at least a sliver, so a small one still shows its colour.
                    Rectangle().fill(kind.color)
                        .frame(width: max(4, (proxy.size.width - gaps) * Double(usage?.bytes[kind] ?? 0) / total))
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.primary.opacity(0.08))
            .clipShape(Capsule())
        }
    }

    private var accessibilityText: String {
        guard let usage else { return L10n.text("Storage") }
        let parts = kinds.map { "\($0.title) \(Self.format(usage.bytes[$0] ?? 0))" }
        return ([L10n.text("Storage"), Self.format(usage.total)] + parts).joined(separator: ", ")
    }

    static func format(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

// MARK: Tiles

/// A half-width tile with a state: its icon, its name, and a dot with the state under it (iCloud Sync, Trakt).
struct StatusTile: View {
    let artwork: String
    let title: String
    let status: String
    let on: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GlyphTile(symbol: artwork, tint: .primary, size: 46)
            Spacer(minLength: 14)
            Text(title).font(.headline).foregroundStyle(.primary).lineLimit(1)
            HStack(spacing: 6) {
                Circle().fill(on ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color.secondary.opacity(0.55)).frame(width: 8, height: 8)
                Text(status).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.top, 4)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
        .settingsCard()
        .accessibilityElement(children: .combine)
    }
}

/// A square tile in the grid of the app's own pages: the icon over its name. Its icon moves while held.
struct ShortcutTile: View {
    let artwork: String
    let title: String
    var body: some View {
        VStack(spacing: 10) {
            GlyphTile(symbol: artwork, tint: .primary, size: 42)
            Text(title).font(.footnote.weight(.medium)).foregroundStyle(.primary)
                .lineLimit(1).minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 6).padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .settingsCard(radius: 20)
    }
}

// MARK: iCloud Sync page

/// The iCloud switch, Sync Now and what it keeps, opened from the iCloud tile.
struct ICloudSyncSettingsView: View {
    var body: some View {
        SettingsPage(title: L10n.text("iCloud Sync"), symbol: "icloud.fill", glassCards: true) {
            ICloudSyncSection()
        }
    }
}
#endif
