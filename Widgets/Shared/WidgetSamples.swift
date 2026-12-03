#if os(iOS) || os(macOS)
import CoreGraphics
import Foundation
import WidgetData

/// Made-up content for the widget gallery's previews, placeholders and the QA gallery: titles that are no real show,
/// with painted artwork, so nothing has to be fetched.
enum WidgetSamples {
    static let profile = WidgetProfile(id: "main", name: "Main")

    private static let titles = ["Northern Lights", "The Quiet Harbor", "Paper Moon", "City of Rain", "Summer Tide",
                                 "Blue Hour", "Lanterns", "Far Shore"]
    private static let hues: [Double] = [0.58, 0.07, 0.75, 0.52, 0.12, 0.66, 0.95, 0.33]

    private static func items(_ prefix: String, count: Int = 8, subtitle: (Int) -> String?, caption: (Int) -> String? = { _ in nil },
                              progress: (Int) -> Double? = { _ in nil }, date: (Int) -> Date? = { _ in nil }) -> [WidgetItem] {
        (0..<count).map { index in
            WidgetItem(id: "\(prefix)-\(index)", title: titles[index % titles.count], subtitle: subtitle(index), caption: caption(index),
                       progress: progress(index), date: date(index), image: "sample-\(index % titles.count)",
                       link: .section(.home))
        }
    }

    static func library(now: Date = Date(), playing: Bool = true) -> WidgetLibrary {
        let watching = items("watch", subtitle: { "Episode \($0 + 3)" }, caption: { ["Cloud Drive", "Demo Source"][$0 % 2] },
                             progress: { [0.62, 0.35, 0.8, 0.15, 0.5, 0.9, 0.25, 0.7][$0] })
        let comics = items("comic", subtitle: { "Chapter \($0 * 7 + 12)" }, caption: { "\($0 * 7 + 12)/120" },
                           progress: { Double($0 * 7 + 12) / 120 })
        let novels = items("novel", subtitle: { "Chapter \($0 + 21)" }, caption: { "\($0 + 21)/300" }, progress: { Double($0 + 21) / 300 })
        let days = ["Tonight", "Tomorrow", "Thu", "Fri", "Sat", "Sun", "Mon", "Tue"]
        let upNext = items("show", subtitle: { days[$0] }, caption: { "S\($0 % 3 + 1) E\($0 + 4)" },
                           date: { now.addingTimeInterval(Double($0) * 86400) })
        let favorites = items("favorite", count: 14, subtitle: { _ in nil })
        let channels = ["CCTV-1", "CCTV-5", "Hunan TV", "Dragon TV", "Jiangsu TV", "Phoenix", "BBC News", "NHK World", "CNA", "DW News",
                        "France 24", "Arirang"].enumerated().map {
            WidgetItem(id: "channel-\($0.offset)", title: $0.element, subtitle: "Favorites", link: .section(.live))
        }
        let songs = items("song", subtitle: { ["Aurora Lane", "The Weekdays", "Mira"][$0 % 3] })
        let profile = WidgetProfileSnapshot(profile: profile, watching: watching, favorites: favorites, upNext: upNext,
                                            channels: channels, likedSongs: songs, updated: now)
        let shared = WidgetSharedSnapshot(currentProfile: profile.profile.id, profiles: [profile.profile], comics: comics, novels: novels,
                                          airingToday: upNext, updated: now)
        let nowPlaying = WidgetNowPlaying(title: "Lanterns", artist: "Aurora Lane", collection: "Liked Songs", image: "sample-6",
                                          isPlaying: playing, canPlay: true, updated: now)
        return WidgetLibrary(shared: shared, profile: profile, nowPlaying: nowPlaying)
    }

    /// The painted artwork, one per sample title.
    static var images: WidgetImageSet {
        var set = WidgetImageSet()
        for (index, hue) in hues.enumerated() {
            if let image = poster(hue: hue, square: false) { set.images["sample-\(index)"] = image }
        }
        return set
    }

    /// A poster-shaped gradient with a soft sun and hills: reads as artwork without being anyone's.
    static func poster(hue: Double, square: Bool) -> CGImage? {
        let width = 200, height = square ? 200 : 300
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        func color(_ h: Double, _ s: Double, _ b: Double) -> CGColor {
            let (r, g, bl) = rgb(h, s, b)
            return CGColor(srgbRed: r, green: g, blue: bl, alpha: 1)
        }
        let top = color(hue, 0.55, 0.85), bottom = color((hue + 0.08).truncatingRemainder(dividingBy: 1), 0.7, 0.3)
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: Double(height)), end: CGPoint(x: 0, y: 0), options: [])
        }
        context.setFillColor(color((hue + 0.5).truncatingRemainder(dividingBy: 1), 0.35, 1))
        context.fillEllipse(in: CGRect(x: Double(width) * 0.55, y: Double(height) * 0.62, width: 56, height: 56))
        context.setFillColor(color(hue, 0.6, 0.22))
        context.move(to: CGPoint(x: 0, y: Double(height) * 0.4))
        context.addCurve(to: CGPoint(x: Double(width), y: Double(height) * 0.3), control1: CGPoint(x: Double(width) * 0.3, y: Double(height) * 0.6),
                         control2: CGPoint(x: Double(width) * 0.6, y: Double(height) * 0.15))
        context.addLine(to: CGPoint(x: Double(width), y: 0)); context.addLine(to: .zero); context.closePath(); context.fillPath()
        return context.makeImage()
    }

    private static func rgb(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
        let i = Int(h * 6) % 6, f = h * 6 - Double(Int(h * 6)), p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }
}
#endif
