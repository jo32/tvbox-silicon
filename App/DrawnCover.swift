import SwiftUI
import TVCore

/// A cover drawn for a book or comic without a picture: its title over a printed scene on coloured cloth. The title picks
/// the cloth and the scene, so a book looks the same on every page, device and launch.
struct DrawnCover: View {
    let title: String
    var author = ""
    /// The scene alone, for a place too small to read.
    var wordless = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width, cloth = Cloth.of(title)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    var size = size
                    if wordless {
                        // Without the words' room, the scene alone fills the place.
                        context.translateBy(x: 0, y: -size.height * 0.55); size.height *= 1.55
                    }
                    Self.paint(&context, size, cloth, scene: Self.scene(title), framed: !wordless)
                }
                .clipped()
                if !wordless {
                    VStack(alignment: .leading, spacing: width * 0.035) {
                        Text(ContentText.display(title)).font(.system(size: max(9, width * 0.128), weight: .heavy, design: .serif))
                            .lineSpacing(width * 0.008).lineLimit(4).minimumScaleFactor(0.6)
                        if !author.isEmpty {
                            Text(ContentText.display(author)).font(.system(size: max(7, width * 0.062), weight: .medium)).lineLimit(1).opacity(0.72)
                        }
                    }
                    .foregroundStyle(cloth.ink)
                    .frame(width: width * 0.76, height: width * 0.54, alignment: .topLeading)
                    // Clear of the ribbon a shelf puts across this corner.
                    .padding(.leading, width * 0.13).padding(.top, width * 0.27)
                }
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: Cloth

    struct Cloth {
        /// The spine wears this one too.
        let ground: MangaTint
        let deep: Color, accent: Color, pale: Color, ink: Color
        init(_ ground: (Double, Double, Double), deep: (Double, Double, Double), accent: (Double, Double, Double), pale: (Double, Double, Double), dark: Bool = false) {
            func color(_ c: (Double, Double, Double)) -> Color { Color(red: c.0, green: c.1, blue: c.2) }
            self.ground = MangaTint(red: ground.0, green: ground.1, blue: ground.2)
            self.deep = color(deep); self.accent = color(accent); self.pale = color(pale)
            ink = dark ? Color(red: 0.15, green: 0.13, blue: 0.14) : color(pale)
        }
        static let all = [
            Cloth((0.16, 0.27, 0.46), deep: (0.09, 0.16, 0.31), accent: (0.95, 0.66, 0.32), pale: (0.95, 0.91, 0.82)),
            Cloth((0.55, 0.16, 0.18), deep: (0.37, 0.09, 0.13), accent: (0.96, 0.70, 0.40), pale: (0.98, 0.91, 0.82)),
            Cloth((0.15, 0.36, 0.30), deep: (0.08, 0.23, 0.20), accent: (0.92, 0.74, 0.42), pale: (0.93, 0.93, 0.82)),
            Cloth((0.83, 0.80, 0.72), deep: (0.67, 0.62, 0.52), accent: (0.78, 0.27, 0.20), pale: (0.97, 0.95, 0.90), dark: true),
            Cloth((0.32, 0.25, 0.45), deep: (0.20, 0.15, 0.31), accent: (0.96, 0.58, 0.48), pale: (0.95, 0.90, 0.93)),
            Cloth((0.80, 0.59, 0.25), deep: (0.62, 0.40, 0.13), accent: (0.62, 0.17, 0.14), pale: (0.99, 0.94, 0.82), dark: true),
            Cloth((0.25, 0.42, 0.56), deep: (0.14, 0.27, 0.39), accent: (0.98, 0.76, 0.50), pale: (0.93, 0.96, 0.96)),
        ]
        static func of(_ title: String) -> Cloth { all[min(all.count - 1, Int(MangaBookshelf.build(title, salt: 3) * Double(all.count)))] }
    }

    // MARK: Scenes

    static let scenes = 6
    static func scene(_ title: String) -> Int { min(scenes - 1, Int(MangaBookshelf.build(title, salt: 7) * Double(scenes))) }

    private static func paint(_ context: inout GraphicsContext, _ size: CGSize, _ cloth: Cloth, scene: Int, framed: Bool) {
        let w = size.width, h = size.height, all = CGRect(origin: .zero, size: size)
        let ground = cloth.ground.color
        func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }
        context.fill(Path(all), with: .color(ground))
        context.fill(Path(all), with: .linearGradient(Gradient(colors: [.white.opacity(0.10), .clear, .black.opacity(0.12)]), startPoint: .zero, endPoint: CGPoint(x: w * 0.6, y: h)))
        switch scene {
        case 0: // Sea: a low sun over rows of waves.
            context.fill(disc(w * 0.66, h * 0.67, w * 0.21), with: .color(cloth.accent))
            let r = w / 6
            for row in 0..<7 {
                let y = h * 0.76 + CGFloat(row) * r * 0.5
                for column in -1...4 {
                    let x = CGFloat(column) * r * 2 + (row % 2 == 0 ? 0 : r)
                    for (ring, part) in [1, 0.78, 0.56, 0.34].enumerated() {
                        context.fill(disc(x, y + r * 0.4, r * part), with: .color(ring % 2 == 0 ? cloth.deep : cloth.pale.opacity(0.85)))
                    }
                }
            }
        case 1: // Peaks under a moon.
            context.fill(disc(w * 0.70, h * 0.60, w * 0.13), with: .color(cloth.accent))
            func ridge(_ points: [(CGFloat, CGFloat)], _ color: Color) {
                var path = Path(); path.move(to: CGPoint(x: 0, y: h))
                for point in points { path.addLine(to: CGPoint(x: point.0 * w, y: point.1 * h)) }
                path.addLine(to: CGPoint(x: w, y: h)); path.closeSubpath()
                context.fill(path, with: .color(color))
            }
            ridge([(0, 0.78), (0.16, 0.70), (0.30, 0.76), (0.52, 0.62), (0.74, 0.76), (0.88, 0.71), (1, 0.77)], cloth.pale.opacity(0.32))
            var snow = Path(); snow.move(to: CGPoint(x: 0.52 * w, y: 0.62 * h))
            for point in [(0.62, 0.684), (0.565, 0.675), (0.52, 0.70), (0.475, 0.672), (0.425, 0.68)] { snow.addLine(to: CGPoint(x: point.0 * w, y: point.1 * h)) }
            snow.closeSubpath(); context.fill(snow, with: .color(cloth.pale))
            ridge([(0, 0.84), (0.22, 0.75), (0.44, 0.86), (0.70, 0.77), (1, 0.88)], cloth.deep.opacity(0.75))
            ridge([(0, 0.92), (0.30, 0.86), (0.58, 0.94), (0.84, 0.86), (1, 0.90)], cloth.deep)
        case 2: // Rays of a rising sun.
            let centre = CGPoint(x: w * 0.5, y: h), reach = h * 0.46
            for ray in 0..<11 where ray % 2 == 0 {
                let from = Double.pi + Double(ray) * .pi / 11, to = from + .pi / 11
                var path = Path(); path.move(to: centre)
                path.addArc(center: centre, radius: reach, startAngle: .radians(from), endAngle: .radians(to), clockwise: false)
                path.closeSubpath(); context.fill(path, with: .color(cloth.deep))
            }
            context.fill(disc(centre.x, centre.y, w * 0.36), with: .color(ground))
            context.fill(disc(centre.x, centre.y, w * 0.31), with: .color(cloth.accent))
        case 3: // Printer's dots growing to the foot, with a planet.
            let step = w / 13
            for row in 0..<Int(h * 0.5 / step) + 2 {
                let y = h - CGFloat(row) * step * 0.87
                let grow = max(0, (y - h * 0.52) / (h * 0.48))
                for column in 0...14 {
                    let x = CGFloat(column) * step - (row % 2 == 0 ? 0 : step / 2)
                    context.fill(disc(x, y, step * 0.56 * grow), with: .color(cloth.deep))
                }
            }
            context.fill(disc(w * 0.62, h * 0.74, w * 0.22), with: .color(cloth.accent))
            var ring = context; ring.translateBy(x: w * 0.62, y: h * 0.74); ring.rotate(by: .degrees(-18))
            let oval = CGRect(x: -w * 0.35, y: -w * 0.075, width: w * 0.7, height: w * 0.15)
            ring.stroke(Path(ellipseIn: oval), with: .color(cloth.pale), lineWidth: w * 0.018)
            // The far half of the ring passes behind.
            var upper = ring; upper.clip(to: Path(CGRect(x: -w, y: -w, width: w * 2, height: w)))
            upper.fill(disc(0, 0, w * 0.22), with: .color(cloth.accent))
        case 4: // Arches, one in another.
            for (at, color) in [cloth.deep, cloth.pale, cloth.accent, cloth.deep, cloth.pale.opacity(0.9), ground].enumerated() {
                let half = w * (0.37 - CGFloat(at) * 0.06), top = h * 0.55 + CGFloat(at) * w * 0.06
                var path = Path(); path.move(to: CGPoint(x: w / 2 - half, y: h)); path.addLine(to: CGPoint(x: w / 2 - half, y: top + half))
                path.addArc(center: CGPoint(x: w / 2, y: top + half), radius: half, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                path.addLine(to: CGPoint(x: w / 2 + half, y: h)); path.closeSubpath()
                context.fill(path, with: .color(color))
            }
        default: // A moon over still water.
            let line = h * 0.75, r = w * 0.25
            var sky = context; sky.clip(to: Path(CGRect(x: 0, y: 0, width: w, height: line)))
            sky.fill(disc(w / 2, line, r), with: .color(cloth.accent))
            context.fill(Path(CGRect(x: 0, y: line, width: w, height: h - line)), with: .color(cloth.deep))
            for (at, part) in [0.94, 0.74, 0.84, 0.52, 0.62, 0.30].enumerated() {
                let wide = r * 2 * part, tall = w * 0.022
                let bar = CGRect(x: w / 2 - wide / 2 + (at % 2 == 0 ? -1 : 1) * w * 0.02, y: line + w * 0.03 + CGFloat(at) * w * 0.05, width: wide, height: tall)
                context.fill(Path(roundedRect: bar, cornerRadius: tall / 2), with: .color(cloth.accent.opacity(1 - Double(at) * 0.11)))
            }
        }
        guard framed else { return }
        let inset = w * 0.05
        context.stroke(Path(roundedRect: all.insetBy(dx: inset, dy: inset), cornerRadius: w * 0.012), with: .color(cloth.ink.opacity(0.38)), lineWidth: max(0.5, w * 0.006))
        // Where the board folds at the spine.
        context.fill(Path(CGRect(x: 0, y: 0, width: w * 0.045, height: h)), with: .linearGradient(Gradient(colors: [.black.opacity(0.22), .white.opacity(0.10), .black.opacity(0.10), .clear]), startPoint: .zero, endPoint: CGPoint(x: w * 0.045, y: 0)))
    }

    // MARK: As a picture

    @MainActor private static let pictures: NSCache<NSString, MangaCoverCache.CGImageBox> = {
        let cache = NSCache<NSString, MangaCoverCache.CGImageBox>(); cache.countLimit = 80; return cache
    }()

    /// The whole cover as one picture, for what draws covers from pictures. Kept, as a card asks for it at every redraw.
    @MainActor static func picture(title: String, author: String = "", wordless: Bool = false) -> CGImage? {
        let key = "\(title)\n\(author)\n\(wordless)" as NSString
        if let kept = pictures.object(forKey: key) { return kept.image }
        let renderer = ImageRenderer(content: DrawnCover(title: title, author: author, wordless: wordless).frame(width: 260, height: 390))
        renderer.scale = wordless ? 1 : 2
        guard let image = renderer.cgImage else { return nil }
        pictures.setObject(.init(image), forKey: key)
        return image
    }
}
