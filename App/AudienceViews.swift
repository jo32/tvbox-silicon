import SwiftUI
import TVCore

// MARK: Who watched a title, on screen
// Discover's covers stack the latest three people who watched a title, with a "+N" circle behind them when more did;
// the title's page opens its Audience page, everyone newest first (Sources/TVCore/Audience.swift, App/WatchAudience.swift).

/// A person's picture in an audience: their photo, or their initial on a colour of their own.
struct AudienceAvatar: View {
    let person: Audience.Person
    let size: CGFloat

    var body: some View {
        AccountAvatar(name: person.shownName, url: person.avatar, size: size,
                      initialFont: .system(size: size * 0.42, weight: .semibold, design: .rounded),
                      foreground: .white, background: Self.gradient(person.shownName))
    }

    /// Gold for Pro, violet for Core (the member card's colours); nil for everyone else.
    static func tierStyle(_ person: Audience.Person) -> AnyShapeStyle? {
        person.isPro ? AnyShapeStyle(MemberCard.gold) : person.isCore ? AnyShapeStyle(MemberCard.violet) : nil
    }

    /// The same two colours for the same name on every launch (`hashValue` changes between launches).
    static func gradient(_ name: String) -> LinearGradient {
        let seed = name.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value }
        let hue = Double(seed % 360) / 360
        return LinearGradient(colors: [Color(hue: hue, saturation: 0.5, brightness: 0.95),
                                       Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.62)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Three pictures, overlapping, the newest in front; a "+N" pill tucked behind when more people watched. When the
/// summary has more than three people, the stack keeps turning: every few seconds the next one comes in at the front
/// and the one at the back goes, round and round (the newest three first, then the rest).
struct AudienceStack: View {
    let summary: Audience.Summary
    var size: CGFloat = 22
    /// The thin ring that keeps overlapping pictures apart.
    var ring: Color = .white
    @State private var turn = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let interval = 2.8
    private var people: [Audience.Person] { summary.people }
    private var shown: [(key: String, person: Audience.Person)] {
        let count = people.count
        let indices: [Int]
        if count > 3 {
            // The order they come in: the newest three back to front, then the rest; the window shows three of it.
            let order = [2, 1, 0] + Array(3..<count)
            indices = (0..<3).map { order[(turn + 2 - $0) % count] }
        } else {
            indices = Array(people.indices)
        }
        return indices.map { (people[$0].id ?? "\($0):\(people[$0].name)", people[$0]) }
    }
    private var more: Int { max(0, summary.count - min(3, people.count)) }
    private var ringWidth: CGFloat { max(1.2, size * 0.07) }

    var body: some View {
        HStack(spacing: -size * 0.34) {
            let shown = shown
            ForEach(Array(shown.enumerated()), id: \.element.key) { index, item in
                // Pro and Core people are ringed in their colour instead of the plain ring.
                AudienceAvatar(person: item.person, size: size)
                    .padding(ringWidth).background(AudienceAvatar.tierStyle(item.person) ?? AnyShapeStyle(ring), in: Circle())
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
                    .zIndex(Double(shown.count - index))
            }
            if more > 0 {
                Text(verbatim: Self.moreText(more))
                    .font(.system(size: size * 0.38, weight: .bold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).fixedSize()
                    .foregroundStyle(.white)
                    // A circle for "+8", a pill that grows for "+35" or "+1.2K".
                    .padding(.horizontal, size * 0.2)
                    .frame(minWidth: size, minHeight: size, maxHeight: size)
                    .background(Color(white: 0.16).opacity(0.92), in: Capsule())
                    .padding(ringWidth).background(ring, in: Capsule())
                    .zIndex(0)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("People who watched: %lld", summary.count))
        .task(id: people.count) {
            guard people.count > 3 else { return }
            // Each stack starts at a moment of its own, so a row of covers doesn't turn in step. Off screen the task
            // ends, so only the covers in view ever redraw.
            try? await Task.sleep(for: .seconds(Self.interval * Double.random(in: 0.6...1.6)))
            while !Task.isCancelled {
                if !reduceMotion { withAnimation(.spring(duration: 0.55, bounce: 0.25)) { turn += 1 } }
                try? await Task.sleep(for: .seconds(Self.interval))
            }
        }
    }

    static func moreText(_ count: Int) -> String {
        count < 1000 ? "+\(count)" : "+" + count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }
}

/// Settings › Account › Audience › Show Who Watched (#5976): on by default. Off, Discover's covers and
/// lists, search, browse, person and Upcoming pages and the cover's toolbar faces show no line-up and ask
/// for none; a title's own page still has its Audience row (its own switch: `titlePageKey`). Separate from the sharing switch, which is
/// about what this person shares. Read in a view's body, it redraws when the switch moves (StoredSetting's signal).
enum AudienceFaces {
    static let key = "audience.showFaces"
    /// Settings › Account › Audience › Show Who Watched on Title Pages (#6311, #6312): on by default, so a title's
    /// own page keeps its Audience row until someone turns this off. Off, that row isn't shown or asked for.
    /// Apart from Show Who Watched, which stays about covers and lists.
    static let titlePageKey = "audience.showOnTitlePages"
}

@MainActor var audienceLineupsVisible: Bool {
    let store = UserDefaults.standard
    StoredSettingSignal.signal(for: AudienceFaces.key, in: store).track()
    return store.object(forKey: AudienceFaces.key) == nil ? true : store.bool(forKey: AudienceFaces.key)
}

/// Whether a title's own page shows its Audience row (`AudienceFaces.titlePageKey`, on unless turned off).
@MainActor var audienceTitlePageVisible: Bool {
    let store = UserDefaults.standard
    StoredSettingSignal.signal(for: AudienceFaces.titlePageKey, in: store).track()
    return store.object(forKey: AudienceFaces.titlePageKey) == nil ? true : store.bool(forKey: AudienceFaces.titlePageKey)
}

/// A cover's line-up, asked for when the cover appears and faded in when it comes; nothing when nobody watched.
struct AudienceCoverBadge: View {
    let work: String
    var size: CGFloat = 22
    @State private var entry: AudienceStore.Entry

    init(work: String, size: CGFloat = 22) {
        self.work = work
        self.size = size
        _entry = State(initialValue: AudienceStore.shared.entry(work))
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if audienceLineupsVisible, let summary = entry.summary, !summary.people.isEmpty {
                AudienceStack(summary: summary, size: size, ring: .white.opacity(0.92))
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .bottomLeading)))
            }
        }
        .animation(.spring(duration: 0.4, bounce: 0.25), value: entry.summary)
        .onAppear { if audienceLineupsVisible { AudienceStore.shared.want(work) } }
        .onChange(of: audienceLineupsVisible) { _, visible in if visible { AudienceStore.shared.want(work) } }
        .allowsHitTesting(false)
    }
}

/// Asks for a title's line-up and hands it to a view that can't observe it itself (Discover's toolbar).
struct AudienceReader: View {
    let work: String
    let changed: (Audience.Summary?) -> Void
    @State private var entry: AudienceStore.Entry

    init(work: String, changed: @escaping (Audience.Summary?) -> Void) {
        self.work = work
        self.changed = changed
        _entry = State(initialValue: AudienceStore.shared.entry(work))
    }

    var body: some View {
        Color.clear
            .onAppear { AudienceStore.shared.want(work) }
            .onChange(of: entry.summary, initial: true) { _, summary in changed(summary) }
            .accessibilityHidden(true)
    }
}

/// On a title's page: the line-up and who watched, opening the Audience page.
struct AudienceRow: View {
    let item: TMDBCatalog.Item
    @State private var entry: AudienceStore.Entry

    init(item: TMDBCatalog.Item) {
        self.item = item
        _entry = State(initialValue: AudienceStore.shared.entry(item.key))
    }

    var body: some View {
        ZStack {
            if audienceTitlePageVisible, let summary = entry.summary, summary.count > 0 {
                RouteLink { AudienceView(item: item) } label: {
                    HStack(spacing: 10) {
                        AudienceStack(summary: summary, size: Self.size, ring: .white.opacity(0.9))
                        Text(Self.caption(summary)).font(.system(size: Self.font, weight: .medium)).lineLimit(1)
                        Image(systemName: "chevron.forward").font(.system(size: Self.font * 0.85, weight: .semibold)).opacity(0.55)
                    }
                    .padding(.vertical, 5).padding(.leading, 5).padding(.trailing, 14)
                    #if !os(tvOS)
                    .glassSurface(.regular, in: Capsule())
                    .contentShape(Capsule())
                    #endif
                }
                #if os(tvOS)
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                #else
                .buttonStyle(.plain)
                #endif
                .accessibilityIdentifier("discover.detail.audience")
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.3), value: entry.summary)
        // Off, the row asks for nothing; turned back on while the page is open, it asks then (#6494, Kieux).
        .onAppear { if audienceTitlePageVisible { AudienceStore.shared.want(item.key) } }
        .onChange(of: audienceTitlePageVisible) { _, visible in if visible { AudienceStore.shared.want(item.key) } }
    }

    #if os(tvOS)
    static let size: CGFloat = 40, font: CGFloat = 26
    #else
    static let size: CGFloat = 26, font: CGFloat = 13
    #endif

    /// "Ann watched", "Ann and Bo watched", "Ann and 11 others watched".
    static func caption(_ summary: Audience.Summary) -> String {
        let names = summary.people.map(\.shownName)
        switch (summary.count, names.count) {
        case (_, 0): return L10n.text("People who watched: %lld", summary.count)
        case (1, _): return L10n.text("%@ watched", names[0])
        case (2, 2...): return L10n.text("%@ and %@ watched", names[0], names[1])
        default: return L10n.text("%@ and %lld others watched", names[0], summary.count - 1)
        }
    }
}

/// One person on the Audience page: their picture ringed with how far they got (gold for Pro, a check once finished),
/// their name, the episode or share of the movie, and when. Core is violet with sparkles instead.
struct AudiencePersonCell: View {
    let person: Audience.Person
    let isShow: Bool
    #if os(tvOS)
    private let avatar: CGFloat = 130, ring: CGFloat = 6, name: CGFloat = 24, detail: CGFloat = 20
    #else
    private let avatar: CGFloat = 64, ring: CGFloat = 3.5, name: CGFloat = 14, detail: CGFloat = 11.5
    #endif

    private var progress: Double { min(1, max(0, (person.progress ?? 0) / 100)) }
    private var tint: AnyShapeStyle {
        AudienceAvatar.tierStyle(person)
            ?? AnyShapeStyle(LinearGradient(colors: [Color(red: 0.45, green: 0.7, blue: 1), Color(red: 0.3, green: 0.9, blue: 0.85)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(.white.opacity(0.14), lineWidth: ring)
                Circle().trim(from: 0, to: max(0.02, progress))
                    .stroke(tint, style: StrokeStyle(lineWidth: ring, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                AudienceAvatar(person: person, size: avatar)
            }
            .frame(width: avatar + ring * 3.4, height: avatar + ring * 3.4)
            .overlay(alignment: .bottomTrailing) {
                if person.finished {
                    Image(systemName: "checkmark")
                        .font(.system(size: avatar * 0.15, weight: .black))
                        .foregroundStyle(person.isPro ? MemberCard.ink : person.isCore ? MemberCard.violetInk : .black)
                        .frame(width: avatar * 0.3, height: avatar * 0.3)
                        .background(tint, in: Circle())
                        .overlay { Circle().strokeBorder(.black.opacity(0.35), lineWidth: 1) }
                        .offset(x: -ring * 0.4, y: -ring * 0.4)
                }
            }
            HStack(spacing: 3) {
                if person.isPro {
                    Image(systemName: "crown.fill").font(.system(size: name * 0.7)).foregroundStyle(MemberCard.gold)
                } else if person.isCore {
                    Image(systemName: "sparkles").font(.system(size: name * 0.75, weight: .semibold)).foregroundStyle(MemberCard.violet)
                }
                Text(person.shownName).font(.system(size: name, weight: .semibold)).lineLimit(1)
            }
            VStack(spacing: 1) {
                Text(detailText).font(.system(size: detail, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                if let last = person.last {
                    Text(Date(timeIntervalSince1970: last), format: .relative(presentation: .named))
                        .font(.system(size: detail)).foregroundStyle(.white.opacity(0.45))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        #if os(tvOS)
        .padding(14)
        #endif
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// "S1 · E3" for a show, "Finished" or "45%" for a movie.
    private var detailText: String {
        if isShow, let season = person.season, let episode = person.episode {
            return L10n.text("S%lld · E%lld", season, episode)
        }
        if person.finished { return L10n.text("Finished") }
        return progress.formatted(.percent.precision(.fractionLength(0)))
    }
}

#if os(tvOS)
/// Apple TV focus for a person on the Audience page and a recommendation card on a profile: a light glass plate
/// with a white rim behind the label, lifted. `.cardButton()`'s borderless style only lifts a label's poster, and a
/// person cell has none (its face and ring are drawn), so focus did not show at all. The plate sits `inset` outside
/// the label, so focusing it moves nothing around it.
struct AudienceTVFocusStyle: ButtonStyle {
    var corner: CGFloat = 30
    var inset: CGFloat = 16
    var scale: CGFloat = 1.08
    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration, style: self) }
    private struct Plate: View {
        let configuration: ButtonStyleConfiguration
        let style: AudienceTVFocusStyle
        @Environment(\.isFocused) private var focused
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: style.corner, style: .continuous)
            configuration.label
                .background {
                    ZStack {
                        if focused {
                            Color.clear.glassSurface(.regular.tint(.white.opacity(0.22)), in: shape)
                            shape.strokeBorder(.white.opacity(0.6), lineWidth: 2.5)
                        }
                    }
                    .padding(-style.inset)
                }
                .scaleEffect(configuration.isPressed ? 0.97 : focused ? style.scale : 1)
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 22, y: 12)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}

/// The top of an Audience page or profile on the TV: the first thing on the page to take focus, lifting while it has it,
/// so the page opens at its top and Up from the rows below always scrolls back to it.
struct AudienceTopFocus: ViewModifier {
    var scale: CGFloat = 1.04
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focused($focused)
            .scaleEffect(focused ? scale : 1)
            .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 24, y: 14)
            .animation(.easeOut(duration: 0.18), value: focused)
    }
}
#endif

/// The title's art, blurred and darkened, behind the whole Audience page.
struct AudienceBackdrop: View {
    let url: URL?
    var body: some View {
        ZStack {
            Color.black
            // No placeholder symbol: blurred over the whole page it was a grey square in the middle of the screen, over
            // the profile's points on Apple TV, until the picture came, and for good when there is none.
            PosterImage(url: url, symbol: nil)
                .scaleEffect(1.3)
                .blur(radius: 60, opaque: true)
                .opacity(0.85)
            LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.55), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
