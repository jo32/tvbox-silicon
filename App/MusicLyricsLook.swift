import CoreText
import SwiftUI
import TVCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The faces lyrics can be set in (#4604): each style's own (the system face), rounded, and the book faces the novel
/// reader already offers (Songti and Kaiti, downloaded from Apple on first use on iPhone, iPad and Apple TV, and the
/// font file a reader added in Novels, when there is one).
enum MusicLyricsFace: String, CaseIterable, Identifiable {
    case standard = "", rounded, songti, kaiti, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: L10n.text("Default")
        case .rounded: L10n.text("Rounded")
        case .songti: L10n.text("Songti")
        case .kaiti: L10n.text("Kaiti")
        case .custom: L10n.text("My Font")
        }
    }

    private var book: NovelFontChoice? {
        switch self {
        case .standard, .rounded: nil
        case .songti: .songti
        case .kaiti: .kaiti
        case .custom: .custom
        }
    }

    /// The faces to choose from: My Font only once a font file was added in Novels.
    @MainActor static var offered: [MusicLyricsFace] {
        allCases.filter { $0 != .custom || NovelFonts.shared.hasCustomFont }
    }

    /// Starts the download of a book face the device doesn't have yet; lines show in the system face until it arrives.
    @MainActor func prepare() {
        if let book { NovelFonts.shared.prepare(book) }
    }

    @MainActor var isDownloading: Bool { book.map { NovelFonts.shared.downloading.contains($0) } ?? false }

    func font(size: CGFloat, weight: Font.Weight) -> Font {
        switch self {
        case .standard: .system(size: size, weight: weight)
        case .rounded: .system(size: size, weight: weight, design: .rounded)
        default: Font(platformFont(size: size, bold: Self.bold.contains(weight)) as CTFont)
        }
    }

    /// A picked weight by its saved name (#10038), or nil for each style's own.
    static func weight(_ name: String) -> Font.Weight? {
        switch name {
        case "light": .light
        case "regular": .regular
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        default: nil
        }
    }

    private static let bold: Set<Font.Weight> = [.semibold, .bold, .heavy, .black]

    /// The face for word-timed lines at a picked weight (#10038); book faces have only regular and bold.
    func ctFont(size: CGFloat, weight: Font.Weight) -> CTFont {
        guard book == nil else { return platformFont(size: size, bold: Self.bold.contains(weight)) as CTFont }
        let uiWeight: NovelPlatformFont.Weight = switch weight {
        case .light: .light
        case .medium: .medium
        case .semibold: .semibold
        case .bold, .heavy, .black: .bold
        default: .regular
        }
        var font = NovelPlatformFont.systemFont(ofSize: size, weight: uiWeight)
        if self == .rounded, let rounded = font.fontDescriptor.withDesign(.rounded) {
            #if os(macOS)
            font = NSFont(descriptor: rounded, size: size) ?? font
            #else
            font = UIFont(descriptor: rounded, size: size)
            #endif
        }
        return font as CTFont
    }

    /// The face for word-timed lines, which CoreText draws (MusicLyricDrawing): always the bold weight.
    func boldFont(size: CGFloat) -> CTFont {
        switch self {
        case .standard:
            CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        default: platformFont(size: size, bold: true) as CTFont
        }
    }

    private func platformFont(size: CGFloat, bold: Bool) -> NovelPlatformFont {
        if let book { return book.platformFont(size: Double(size), bold: bold) }
        let system = NovelPlatformFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        guard self == .rounded, let rounded = system.fontDescriptor.withDesign(.rounded) else { return system }
        #if os(macOS)
        return NSFont(descriptor: rounded, size: size) ?? system
        #else
        return UIFont(descriptor: rounded, size: size)
        #endif
    }
}

extension Color {
    init(_ color: MusicLyricsColor) {
        self.init(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
    }
}

extension MusicLyricsColor {
    /// The colour a colour well picked, in sRGB.
    init?(_ color: Color) {
        let resolved = color.resolve(in: EnvironmentValues())
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = resolved.cgColor.converted(to: space, intent: .defaultIntent, options: nil),
              let parts = converted.components, parts.count >= 3 else { return nil }
        self.init(red: Double(parts[0]), green: Double(parts[1]), blue: Double(parts[2]), alpha: Double(converted.alpha))
    }
}

/// The listener's lyrics options, read by every lyrics view: one copy, so a change in Music Settings shows at once in
/// whatever is on screen, including the preview beside it. Saved as it changes.
@MainActor @Observable final class MusicLyricsLook {
    static let shared = MusicLyricsLook()

    var appearance: MusicLyricsAppearance {
        didSet {
            guard appearance != oldValue else { return }
            appearance.save()
            if appearance.font != oldValue.font { face.prepare() }
        }
    }
    var floating: MusicFloatingLyricsSettings {
        didSet { if floating != oldValue { floating.save() } }
    }

    private init() {
        appearance = .load()
        floating = .load()
        // Registers a font file added in Novels, and fetches a book face picked on another launch.
        face.prepare()
    }

    /// The CoreText face for word-timed lines: nil keeps the drawing's own bold system face, as before;
    /// a picked face or a picked weight (#10038) is handed over explicitly.
    func lineFont(size: CGFloat) -> CTFont? {
        if let pickedWeight { return face.ctFont(size: size, weight: pickedWeight) }
        return face == .standard ? nil : face.boldFont(size: size)
    }

    var face: MusicLyricsFace {
        let face = MusicLyricsFace(rawValue: appearance.font) ?? .standard
        return face == .custom && !NovelFonts.shared.hasCustomFont ? .standard : face
    }
    var scale: CGFloat { CGFloat(appearance.scale) }
    var lineSpacing: CGFloat { CGFloat(appearance.lineSpacing) }
    var showsNextLine: Bool { appearance.showsNextLine }

    /// The face at `size` (already scaled), the style's own system face by default. Reading it follows a book face's
    /// download, so lines set in the stand-in are set again when it arrives.
    func font(size: CGFloat, weight: Font.Weight) -> Font {
        _ = NovelFonts.shared.generation
        return face.font(size: size, weight: pickedWeight ?? weight)
    }

    /// The side the listener picked for every line (#10038), or nil for each style's own.
    var pickedAlignment: MusicLyricAlignment? {
        switch appearance.alignment {
        case "leading": .leading
        case "center": .center
        case "trailing": .trailing
        default: nil
        }
    }

    /// The weight the listener picked for every line (#10038), or nil for each style's own.
    var pickedWeight: Font.Weight? {
        MusicLyricsFace.weight(appearance.weight)
    }

    /// Changes when the face or a downloaded face does, for layouts kept between frames (MusicLyricDrawing).
    var faceKey: String { "\(appearance.font)#\(appearance.weight)#\(NovelFonts.shared.generation)" }

    /// The line being sung: the listener's colour, or the style's own.
    func sung(_ style: Color) -> Color { appearance.sungColor.map(Color.init) ?? style }
    /// The other lines: the listener's colour, or the style's own.
    func upcoming(_ style: Color) -> Color { appearance.upcomingColor.map(Color.init) ?? style }
    /// The listener's word-by-word colour, if any (nil sweeps in the sung colour, as before).
    var highlight: Color? { appearance.highlightColor.map(Color.init) }
    /// The listener's colour for the other lines, if any.
    var upcomingOverride: Color? { appearance.upcomingColor.map(Color.init) }
}
