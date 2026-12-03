#if os(iOS) || os(macOS)
import SwiftUI
import WidgetData
import WidgetKit

/// One moment of a widget: the container's data and the thumbnails it draws.
struct YingxiaEntry: TimelineEntry {
    let date: Date
    let library: WidgetLibrary
    let images: WidgetImageSet
    /// The widget gallery's preview, or a placeholder: sample content.
    var isSample = false

    var strings: WidgetStrings { WidgetStrings(language: library.shared?.language) }
}

extension View {
    /// The language, theme and locale of the app, for every widget view.
    func widgetEnvironment(_ entry: YingxiaEntry) -> some View {
        let language = entry.library.shared?.language
        return self
            .environment(\.widgetStrings, entry.strings)
            .environment(\.widgetPalette, WidgetPalette(entry.library.shared?.theme ?? .classic))
            .environment(\.locale, language.map { Locale(identifier: $0) } ?? .current)
    }
}

/// The family-dependent numbers the list widgets lay out with.
enum WidgetMetrics {
    /// Rows a list shows in a family.
    static func rows(_ family: WidgetFamily) -> Int {
        switch family {
        case .systemMedium: 2
        case .systemLarge: 5
        case .systemExtraLarge: 8
        default: 1
        }
    }

    /// A row's thumbnail height.
    static func rowHeight(_ family: WidgetFamily) -> CGFloat {
        switch family {
        case .systemMedium: 50
        default: 52
        }
    }

    /// The size the QA gallery draws a family at (an iPhone 17 Pro's, an 11-inch iPad's extra large).
    static func gallerySize(_ family: WidgetFamily) -> CGSize {
        switch family {
        case .systemSmall: CGSize(width: 170, height: 170)
        case .systemMedium: CGSize(width: 364, height: 170)
        case .systemLarge: CGSize(width: 364, height: 382)
        case .systemExtraLarge: CGSize(width: 715, height: 342)
        #if os(iOS)
        case .accessoryCircular: CGSize(width: 76, height: 76)
        case .accessoryRectangular: CGSize(width: 172, height: 76)
        case .accessoryInline: CGSize(width: 260, height: 26)
        #endif
        default: CGSize(width: 170, height: 170)
        }
    }
}
#endif
