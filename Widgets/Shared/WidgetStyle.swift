#if os(iOS) || os(macOS)
import SwiftUI
import WidgetData
import WidgetKit

// The widgets' look and words, shared by the extension and the app (which renders them for QA: -qaWidgetGallery).

/// The widgets' text, in Widgets/Resources/<language>.lproj/Widgets.strings, in the language the app is shown in.
struct WidgetStrings: Sendable {
    var language: String?

    func text(_ key: String, _ arguments: CVarArg...) -> String {
        let bundle = language.flatMap { Bundle.main.path(forResource: $0, ofType: "lproj") }.flatMap(Bundle.init(path:)) ?? .main
        let format = bundle.localizedString(forKey: key, value: key, table: "Widgets")
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: Locale(identifier: language ?? "en"), arguments: arguments)
    }
}

extension EnvironmentValues {
    @Entry var widgetStrings = WidgetStrings()
    @Entry var widgetPalette = WidgetPalette(.classic)
    /// Drawn by the app for QA rather than by WidgetKit: the view draws its own background and margins.
    @Entry var widgetGallery = false
}

extension Color {
    init(_ rgb: WidgetRGB) { self.init(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue) }
}

/// The app's colour theme, light and dark.
struct WidgetPalette: Sendable {
    let theme: WidgetTheme
    init(_ theme: WidgetTheme) { self.theme = theme }
    func accent(_ scheme: ColorScheme) -> Color { Color(scheme == .dark ? theme.accentDark : theme.accentLight) }
    func canvas(_ scheme: ColorScheme) -> Color { Color(scheme == .dark ? theme.canvasDark : theme.canvasLight) }
    func panel(_ scheme: ColorScheme) -> Color { Color(scheme == .dark ? theme.panelDark : theme.panelLight) }
}

/// The decoded thumbnails an entry draws, by file name.
struct WidgetImageSet: @unchecked Sendable {
    var images: [String: CGImage] = [:]
    subscript(name: String?) -> CGImage? { name.flatMap { images[$0] } }

    /// Decodes the thumbnails `items` name from the container.
    static func load(_ items: [WidgetItem], extra: [String?] = [], from storage: WidgetStorage?) -> WidgetImageSet {
        guard let storage else { return WidgetImageSet() }
        var set = WidgetImageSet()
        for name in items.map(\.image) + extra {
            guard let name, set.images[name] == nil, let image = WidgetImages.load(storage.imageFile(name)) else { continue }
            set.images[name] = image
        }
        return set
    }
}

// MARK: Building blocks

/// Fills the widget's background: WidgetKit's container background, or in the QA gallery a card of its own.
struct WidgetSurface<Background: View>: ViewModifier {
    @Environment(\.widgetGallery) private var gallery
    let padding: CGFloat
    @ViewBuilder let background: () -> Background

    func body(content: Content) -> some View {
        if gallery {
            // Like a container background: behind the content and sized by the widget, never by a picture it fills.
            content.padding(padding)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { background() }
                .clipped()
        } else {
            content.containerBackground(for: .widget) { background() }
        }
    }
}

/// The theme's canvas, a little lighter at the top.
struct WidgetCanvas: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetPalette) private var palette
    var body: some View {
        LinearGradient(colors: [palette.panel(scheme), palette.canvas(scheme)], startPoint: .top, endPoint: .bottom)
    }
}

extension View {
    /// The theme's canvas behind the widget.
    func widgetCanvas(padding: CGFloat = 16) -> some View {
        modifier(WidgetSurface(padding: padding) { WidgetCanvas() })
    }
}

extension Image {
    /// Pictures go grey in the tinted and clear Home Screens (iOS 18+) rather than flat white.
    @ViewBuilder func widgetPicture() -> some View {
        if #available(iOS 18, macOS 15, *) { self.widgetAccentedRenderingMode(.desaturated) } else { self }
    }
}

/// A poster, cover, logo or artwork thumbnail; without one, a tinted tile with a symbol and the title's first letter.
struct WidgetArtwork: View {
    let image: CGImage?
    let title: String
    let symbol: String
    var fit = false

    var body: some View {
        if let image {
            Image(decorative: image, scale: 1)
                .resizable()
                .widgetPicture()
                .aspectRatio(contentMode: fit ? .fit : .fill)
        } else {
            ZStack {
                LinearGradient(colors: [Self.hue(title).opacity(0.95), Self.hue(title, shift: 0.08).opacity(0.75)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            }
        }
    }

    /// A calm colour picked by the title, the same every time.
    static func hue(_ title: String, shift: Double = 0) -> Color {
        let seed = title.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        let hue = (Double(seed % 360) / 360 + shift).truncatingRemainder(dividingBy: 1)
        return Color(hue: hue, saturation: 0.45, brightness: 0.55)
    }
}

/// A thumbnail cut to `ratio` (width / height) with rounded corners.
struct WidgetThumb: View {
    let item: WidgetItem
    let images: WidgetImageSet
    let symbol: String
    var ratio: CGFloat = 2.0 / 3.0
    var radius: CGFloat = 6
    var fit = false

    var body: some View {
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .overlay { WidgetArtwork(image: images[item.image], title: item.title, symbol: symbol, fit: fit) }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// A thin progress bar in the theme's highlight.
struct WidgetProgressBar: View {
    let value: Double
    var height: CGFloat = 4
    var tint: Color?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetPalette) private var palette

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.18))
                Capsule().fill(tint ?? palette.accent(scheme))
                    .frame(width: max(height, proxy.size.width * min(1, max(0, value))))
                    .widgetAccentable()
            }
        }
        .frame(height: height)
    }
}

/// A widget's heading: a symbol in the highlight and the widget's name.
struct WidgetHeader: View {
    let title: String
    let symbol: String
    var trailing: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetPalette) private var palette

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold))
                .foregroundStyle(palette.accent(scheme)).widgetAccentable()
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
            if let trailing {
                Text(trailing).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// What a widget says with nothing to show.
struct WidgetEmptyState: View {
    let symbol: String
    let title: String
    let message: String?
    var compact = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 5) {
            Image(systemName: symbol).font(.system(size: compact ? 20 : 24, weight: .semibold))
                .foregroundStyle(palette.accent(scheme)).widgetAccentable()
            Spacer(minLength: 0)
            Text(title).font(.system(size: compact ? 14 : 15, weight: .semibold)).lineLimit(2)
            if let message {
                Text(message).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(compact ? 3 : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
#endif
