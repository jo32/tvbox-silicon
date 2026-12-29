#if os(tvOS)
import SwiftUI
import TVCore

// MARK: Year in Review on Apple TV
// Apple TV has no web view, so the film the other devices show as a web page is drawn here, from the same material
// (RecapStore). It never leaves the device: nothing is shared, and nobody has to sign in. The tab's page is the cover;
// Play opens the film over the whole screen. It runs by itself, and the remote moves through it: up and down for the
// scenes, left and right for what is in one.

struct RecapTVPage: View {
    private let year = RecapStore.tabYear
    @State private var playing = false

    var body: some View {
        Group {
            if let material = RecapStore.shared.material[.year] {
                if material.isEmpty {
                    ContentUnavailableView(L10n.text("Nothing to Show Yet"), systemImage: "sparkles.tv",
                                           description: Text(L10n.text("Watch, listen or read something, and it appears here.")))
                        .screenBackdrop()
                } else {
                    cover(material)
                }
            } else {
                VStack(spacing: 24) {
                    ProgressView()
                    Text(L10n.text("Looking back…")).foregroundStyle(.secondary)
                }
                .screenBackdrop()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await RecapStore.shared.load(.year, year: year)
            #if DEBUG
            // QA: `-qaRecapScene <n>` opens the film, stopped at that scene.
            if UserDefaults.standard.object(forKey: "qaRecapScene") != nil { playing = true }
            #endif
        }
        .fullScreenCover(isPresented: $playing) {
            if let material = RecapStore.shared.material[.year] { RecapTVFilm(year: year, material: material) }
        }
    }

    private func cover(_ material: Recap.Material) -> some View {
        ZStack {
            Color.black
            RecapTVLanes(posters: material.recent.compactMap(\.poster)).opacity(0.4)
            RadialGradient(colors: [.black.opacity(0.85), .black.opacity(0.25)], center: .center, startRadius: 200, endRadius: 1100)
            VStack(spacing: 0) {
                Text(String(year)).font(.system(size: 400, weight: .black)).tracking(-22).foregroundStyle(RecapInk.red).lineLimit(1)
                Text(L10n.text("A year on Yingxia")).font(.system(size: 44, weight: .semibold)).padding(.top, -24)
                Button { playing = true } label: { Label(L10n.text("Play"), systemImage: "play.fill").padding(.horizontal, 24) }
                    .padding(.top, 64)
                    .accessibilityIdentifier("recap.play")
            }
            .foregroundStyle(.white)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }
}

// MARK: The film

private struct RecapTVFilm: View {
    enum Scene: Hashable { case title, top, wall, months, songs, books, wish }
    private struct Beat: Hashable { let scene: Int, item: Int, paused: Bool }

    let year: Int
    let material: Recap.Material
    private let scenes: [Scene]
    private let top: [Recap.Title], songs: [Recap.Song], books: [Recap.Book], posters: [URL]
    @State private var scene = 0
    @State private var item = 0
    @State private var paused = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(year: Int, material: Recap.Material) {
        self.year = year
        self.material = material
        // What was chosen on this device, else the app's own choices, as on the web page.
        let draft = RecapStore.draft(.year)
        top = Recap.titles(.top, of: material, draft: draft)
        songs = Recap.songs(of: material, draft: draft)
        books = Recap.books(of: material, draft: draft)
        posters = Recap.titles(.wall, of: material, draft: draft).compactMap(\.poster)
        var scenes: [Scene] = [.title]
        if !top.isEmpty { scenes.append(.top) }
        if posters.count >= 6 { scenes.append(.wall) }
        if material.months.count(where: { $0 > 0 }) > 1 { scenes.append(.months) }
        if !songs.isEmpty { scenes.append(.songs) }
        if !books.isEmpty { scenes.append(.books) }
        self.scenes = scenes + [.wish]
        #if DEBUG
        if UserDefaults.standard.object(forKey: "qaRecapScene") != nil {
            _scene = State(initialValue: min(max(0, UserDefaults.standard.integer(forKey: "qaRecapScene")), scenes.count))
            _paused = State(initialValue: true)
        }
        #endif
    }

    private var now: Scene { scenes[scene] }
    private var count: Int {
        switch now { case .top: top.count; case .songs: songs.count; case .books: books.count; default: 1 }
    }

    var body: some View {
        ZStack {
            Color.black
            // One scene melts into the next.
            ZStack { picture(now) }
                .id(now)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 1.05)), removal: .opacity))
        }
        .overlay(alignment: .bottom) { places.padding(.bottom, 44) }
        .foregroundStyle(.white)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .contentShape(.rect)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onMoveCommand { direction in
            switch direction {
            case .down: go(to: scene + 1)
            case .up: go(to: scene - 1)
            case .right: if item + 1 < count { turn(to: item + 1) } else { go(to: scene + 1) }
            case .left: if item > 0 { turn(to: item - 1) } else { go(to: scene - 1) }
            @unknown default: break
            }
        }
        .onTapGesture { now == .wish ? go(to: 0) : go(to: scene + 1) }
        .onPlayPauseCommand { paused.toggle() }
        .onExitCommand { dismiss() }
        // Every move starts the wait again, so the film never turns away right after one.
        .task(id: Beat(scene: scene, item: item, paused: paused)) {
            guard !paused, now != .wish else { return }
            try? await Task.sleep(for: .seconds(stay))
            guard !Task.isCancelled else { return }
            // By itself it shows the first five of a row; the remote shows them all.
            if item + 1 < min(count, 5) { turn(to: item + 1) } else { go(to: scene + 1) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("recap.film")
    }

    /// Seconds until the film goes on.
    private var stay: Double {
        switch now { case .title: 5; case .top: 5; case .wall: 10; case .months: 8; case .songs, .books: 3; case .wish: 0 }
    }
    private func go(to next: Int) {
        guard scenes.indices.contains(next), next != scene else { return }
        withAnimation(.easeInOut(duration: 0.9)) { scene = next; item = 0 }
    }
    private func turn(to next: Int) { withAnimation(now == .top ? .easeInOut(duration: 0.9) : .spring(duration: 0.7, bounce: 0.12)) { item = next } }

    /// Where in the film this is.
    private var places: some View {
        HStack(spacing: 10) {
            if paused { Image(systemName: "pause.fill").font(.system(size: 18)).padding(.trailing, 6) }
            ForEach(scenes.indices, id: \.self) { index in
                Capsule().fill(.white.opacity(index == scene ? 0.95 : 0.3)).frame(width: index == scene ? 44 : 12, height: 6)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func picture(_ scene: Scene) -> some View {
        switch scene {
        case .title: RecapTVTitle(year: year, name: Audience.Person.me?.shownName ?? "")
        case .top: RecapTVTop(titles: top, index: min(item, top.count - 1))
        case .wall:
            RecapTVLanes(posters: posters)
            heading("Poster Wall", fades: true)
        case .months: RecapTVMonths(material: material)
        case .songs:
            RecapTVRow(tiles: songs.map { .init(id: $0.id, title: $0.title, detail: $0.artists, count: $0.plays > 0 ? L10n.text("%lld plays", $0.plays) : "", cover: $0.artwork) },
                       index: item, square: true, symbol: "music.note")
            heading("Songs")
        case .books:
            RecapTVRow(tiles: books.map { .init(id: $0.id, title: $0.title, detail: $0.author ?? "", count: $0.chapters > 0 ? L10n.text("%lld chapters", $0.chapters) : "", cover: $0.cover) },
                       index: item, square: false, symbol: "book.closed")
            heading("Novels and Comics")
        case .wish: RecapTVWish(year: year + 1, posters: posters)
        }
    }
    private func heading(_ words: String, fades: Bool = false) -> some View {
        ZStack(alignment: .topLeading) {
            if fades { LinearGradient(stops: [.init(color: .black.opacity(0.95), location: 0), .init(color: .black.opacity(0.85), location: 0.4), .init(color: .clear, location: 1)], startPoint: .topLeading, endPoint: .center) }
            Text(L10n.text(words)).font(.system(size: 60, weight: .black)).padding(.leading, 90).padding(.top, 70)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: Its scenes

/// The year, a digit at a time.
private struct RecapTVTitle: View {
    let year: Int
    let name: String
    @State private var up = false
    @State private var said = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: -34) {
                ForEach(Array(String(year).enumerated()), id: \.offset) { place, digit in
                    Text(String(digit)).font(.system(size: 620, weight: .black)).foregroundStyle(RecapInk.red)
                        .offset(y: up || reduceMotion ? 0 : 760)
                        .animation(.spring(duration: 1.3, bounce: 0.18).delay(Double(place) * 0.13), value: up)
                }
            }
            .frame(height: 620).clipped()
            VStack(spacing: 10) {
                if !name.isEmpty { Text(name).font(.system(size: 56, weight: .bold)).lineLimit(1) }
                Text(L10n.text("A year on Yingxia")).font(.system(size: 40, weight: .medium)).foregroundStyle(.white.opacity(0.7))
            }
            .opacity(said ? 1 : 0)
        }
        .onAppear {
            up = true
            withAnimation(.easeOut(duration: 0.9).delay(reduceMotion ? 0 : 1.3)) { said = true }
        }
    }
}

/// What was watched most, one at a time, as wide as the screen.
private struct RecapTVTop: View {
    let titles: [Recap.Title]
    let index: Int

    var body: some View {
        let title = titles[index]
        ZStack(alignment: .bottomLeading) {
            RecapTVDrift(url: title.backdrop ?? title.poster).id(title.id).transition(.opacity)
            LinearGradient(colors: [.black.opacity(0.92), .black.opacity(0.35), .clear], startPoint: .bottomLeading, endPoint: .topTrailing)
            VStack(alignment: .leading, spacing: 0) {
                Text(L10n.text("Most Watched")).font(.system(size: 34, weight: .bold)).foregroundStyle(.white.opacity(0.75))
                HStack(alignment: .firstTextBaseline, spacing: 36) {
                    Text(String(index + 1)).font(.system(size: 260, weight: .black)).foregroundStyle(RecapInk.red).contentTransition(.numericText())
                    VStack(alignment: .leading, spacing: 10) {
                        Text(title.name).font(.system(size: 92, weight: .black)).lineLimit(2).minimumScaleFactor(0.5)
                        if title.episodes > 0 { Text(L10n.text("%lld episodes", title.episodes)).font(.system(size: 38, weight: .semibold)).foregroundStyle(.white.opacity(0.75)) }
                    }
                    .id(title.id).transition(.opacity)
                }
            }
            .padding(.leading, 90).padding(.trailing, 200).padding(.bottom, 90)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A picture over the whole screen that comes slowly closer.
private struct RecapTVDrift: View {
    let url: URL?
    @State private var near = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Color.black
            .overlay { PosterImage(url: url, symbol: nil, pixels: 1920) }
            .scaleEffect(near ? 1.1 : 1)
            .clipped()
            .onAppear { if !reduceMotion { withAnimation(.linear(duration: 12)) { near = true } } }
    }
}

/// Rows of posters that drift past each other, leaning. The movement is one animation a row, which costs no drawing.
private struct RecapTVLanes: View {
    let posters: [URL]
    private static let size = CGSize(width: 250, height: 375), gap: CGFloat = 26

    var body: some View {
        let lanes = (0..<3).map { lane in filled(posters.enumerated().filter { $0.offset % 3 == lane }.map(\.element)) }
        // As an overlay the rows, wider than the screen, leave its size alone.
        Color.clear.overlay {
            VStack(spacing: Self.gap) {
                ForEach(lanes.indices, id: \.self) { Lane(posters: lanes[$0], back: $0 == 1) }
            }
            .rotationEffect(.degrees(-7))
        }
        .clipped()
        .accessibilityHidden(true)
    }
    /// Enough posters to reach across the leaning screen.
    private func filled(_ lane: [URL]) -> [URL] {
        let lane = lane.isEmpty ? posters : lane
        guard !lane.isEmpty else { return [] }
        return (0..<max(lane.count, 9)).map { lane[$0 % lane.count] }
    }

    private struct Lane: View {
        let posters: [URL]
        let back: Bool
        @State private var gone = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            let length = CGFloat(posters.count) * (size.width + gap)
            HStack(spacing: gap) {
                ForEach(0..<posters.count * 2, id: \.self) { place in
                    PosterImage(url: posters[place % posters.count], symbol: nil, pixels: 480)
                        .frame(width: size.width, height: size.height)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .fixedSize()
            // Half of it is the other half again: at the end it is where it began.
            .offset(x: (gone != back ? -length / 2 : length / 2))
            .onAppear {
                guard !reduceMotion, !posters.isEmpty else { return }
                withAnimation(.linear(duration: Double(posters.count) * 7).repeatForever(autoreverses: false)) { gone = true }
            }
        }
    }
}

/// The months as columns, and the year's numbers under them.
private struct RecapTVMonths: View {
    let material: Recap.Material
    @State private var grown = false

    private var numbers: [(Int, String)] {
        [(material.movies, "Movies"), (material.shows, "Series"), (material.episodes, "Episodes Watched"), (material.songs.count, "Songs"),
         (material.novels, "Novels"), (material.comics, "Comics")].filter { $0.0 > 0 }
    }

    var body: some View {
        let most = max(1, material.months.max() ?? 1), best = material.months.firstIndex(of: most)
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.text("Month by Month")).font(.system(size: 60, weight: .black))
            HStack(alignment: .bottom, spacing: 26) {
                ForEach(0..<12, id: \.self) { month in
                    let count = material.months[month]
                    VStack(spacing: 14) {
                        Text(count > 0 ? String(count) : "").font(.system(size: 34, weight: .heavy)).monospacedDigit().opacity(grown ? 1 : 0)
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(month == best ? RecapInk.red : .white.opacity(count > 0 ? 0.26 : 0.1))
                            .frame(height: count > 0 && grown ? max(28, 460 * CGFloat(count) / CGFloat(most)) : 8)
                        Text(Self.names[month]).font(.system(size: 26, weight: .medium)).foregroundStyle(.white.opacity(month == best ? 1 : 0.6)).lineLimit(1).fixedSize()
                    }
                    .frame(maxWidth: .infinity)
                    .animation(.spring(duration: 0.9, bounce: 0.15).delay(0.35 + Double(month) * 0.05), value: grown)
                }
            }
            .frame(height: 590, alignment: .bottom)
            .padding(.top, 20)
            HStack(alignment: .firstTextBaseline, spacing: 52) {
                ForEach(numbers, id: \.1) { value, word in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(value.formatted()).font(.system(size: 58, weight: .black))
                        Text(L10n.text(word)).font(.system(size: 28, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                    }
                }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .padding(.top, 44)
        }
        .padding(.horizontal, 90).padding(.top, 70).padding(.bottom, 100)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { grown = true }
    }
    private static var names: [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: L10n.resolvedLanguage(nil))
        return calendar.shortStandaloneMonthSymbols
    }
}

/// Records or books in a row that turns around the one in the middle.
private struct RecapTVRow: View {
    struct Tile: Identifiable { let id: String, title: String, detail: String, count: String, cover: URL? }
    let tiles: [Tile]
    let index: Int
    let square: Bool
    let symbol: String

    /// How far a tile is from the middle. The row closes in a ring, so the first one has neighbours on both sides.
    private func away(_ place: Int) -> CGFloat {
        let count = tiles.count
        guard count > 2 else { return CGFloat(place - index) }
        let half = (count - 1) / 2
        return CGFloat((place - index + half + count) % count - half)
    }

    var body: some View {
        let size = square ? CGSize(width: 480, height: 480) : CGSize(width: 360, height: 540)
        let now = tiles[min(index, tiles.count - 1)]
        ZStack {
            // The room takes the colours of what is in the middle.
            Color.black.overlay { PosterImage(url: now.cover, symbol: nil, pixels: 240).blur(radius: 110, opaque: true).opacity(0.5) }
                .clipped().id(now.id).transition(.opacity)
            ZStack {
                ForEach(Array(tiles.enumerated()), id: \.element.id) { place, tile in
                    let away = away(place), side: CGFloat = away < 0 ? -1 : 1
                    if abs(away) <= 5 {
                        ZStack {
                            if square { RecapTVRecord(turns: away == 0).frame(width: size.width * 0.94).offset(x: away == 0 ? size.width * 0.36 : 0) }
                            Rectangle().fill(Color(white: 0.14))
                                .overlay { PosterImage(url: tile.cover, symbol: symbol) }
                                .clipShape(RoundedRectangle(cornerRadius: square ? 14 : 10, style: .continuous))
                                .shadow(color: .black.opacity(0.5), radius: 24, y: 16)
                        }
                        .frame(width: size.width, height: size.height)
                        .rotation3DEffect(.degrees(away == 0 ? 0 : -side * 52), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
                        .scaleEffect(away == 0 ? 1 : 0.8)
                        .offset(x: away == 0 ? (square ? -size.width * 0.14 : 0) : side * (size.width * (square ? 1.02 : 0.98) + (abs(away) - 1) * 170))
                        .opacity(abs(away) > 4 ? 0 : 1)
                        .zIndex(-Double(abs(away)))
                    }
                }
            }
            .offset(y: -50)
            VStack(spacing: 8) {
                Text(now.title).font(.system(size: 56, weight: .black)).lineLimit(1).minimumScaleFactor(0.6)
                Text([now.detail, now.count].filter { !$0.isEmpty }.joined(separator: "  ·  ")).font(.system(size: 32, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            .id(now.id).transition(.opacity)
            .padding(.horizontal, 200)
            .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 104)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The record half out of its sleeve; it turns while it is the one in the middle.
private struct RecapTVRecord: View {
    let turns: Bool
    @State private var angle = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            Circle().fill(Color(white: 0.05))
            ForEach(0..<6, id: \.self) { ring in Circle().strokeBorder(.white.opacity(0.07), lineWidth: 1.5).padding(CGFloat(ring) * 24 + 14) }
            Circle().fill(AngularGradient(colors: [.clear, .white.opacity(0.22), .clear, .clear, .white.opacity(0.22), .clear], center: .center))
            Circle().fill(RecapInk.red).padding(158)
            Circle().fill(.black).padding(216)
        }
        .aspectRatio(1, contentMode: .fit)
        .rotationEffect(.degrees(angle))
        .onChange(of: turns, initial: true) { _, turns in
            guard turns, !reduceMotion else { angle = 0; return }
            withAnimation(.linear(duration: 4).repeatForever(autoreverses: false)) { angle = 360 }
        }
    }
}

/// A wish for the next year.
private struct RecapTVWish: View {
    let year: Int
    let posters: [URL]
    @State private var said = false
    var body: some View {
        ZStack {
            if posters.count >= 6 { RecapTVLanes(posters: posters).opacity(0.22) }
            VStack(spacing: 34) {
                Text(L10n.text("Happy New Year")).font(.system(size: 170, weight: .black)).tracking(-5).foregroundStyle(RecapInk.red).lineLimit(1).minimumScaleFactor(0.5)
                Text(L10n.text("May %@ bring you good films, good songs and good books", String(year))).font(.system(size: 46, weight: .semibold)).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 140)
            .opacity(said ? 1 : 0).scaleEffect(said ? 1 : 0.94)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { withAnimation(.easeOut(duration: 1.4).delay(0.5)) { said = true } }
    }
}
#endif
