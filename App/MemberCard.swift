import SwiftUI
import TVCore

/// The card that leads Settings › Account, like a membership card in a wallet: black with gold foil for Pro, deep purple
/// with violet foil for Core (Pro's feedback perks, given by the developer), midnight
/// blue with silver for everyone else (and always in App Store builds, which never show Pro). It carries the points,
/// the person, and how long Pro lasts, and catches the light once when it appears.
struct MemberCard: View {
    enum Tier: Equatable {
        case member
        /// `until` is nil for life.
        case pro(until: Date?)
        /// Pro's feedback perks, given by the developer; `until` is nil for good.
        case core(until: Date?)
    }

    let name: String
    /// "apple", "telegram": the ways this person signs in, as small marks.
    let providers: [String]
    let points: Int
    let tier: Tier
    var memberSince: Date? = nil
    var avatarURL: URL? = nil
    /// The viewer's own picture (#4038), shown in place of the Telegram one.
    var customAvatar: CGImage? = nil
    /// What a long press on the picture (a right click on Mac) offers: choosing the viewer's own picture, and taking
    /// it away again.
    var avatarActions: AvatarActions? = nil

    struct AvatarActions {
        let choose: () -> Void
        /// nil while the viewer has no picture of their own.
        let remove: (() -> Void)?

        var title: String { L10n.text(remove == nil ? "Choose Image…" : "Change Image…") }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sheen: CGFloat = -0.7

    /// Pro or Core: foil rather than silver.
    private var isPro: Bool { tier != .member }
    private var isCore: Bool { if case .core = tier { true } else { false } }
    private var foil: LinearGradient { isCore ? MemberCard.violet : MemberCard.gold }
    private var foilGlow: Color { isCore ? MemberCard.violetGlow : MemberCard.goldGlow }
    private var foilInk: Color { isCore ? MemberCard.violetInk : MemberCard.ink }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            header
            Spacer(minLength: Metrics.gap)
            pointsBlock
            Spacer(minLength: Metrics.gap)
            footer
        }
        .padding(Metrics.padding)
        // Mac fills the column like iPhone and iPad, level with the rows below (#5512).
        #if os(iOS) || os(macOS)
        .frame(maxWidth: .infinity, minHeight: Metrics.minHeight)
        #else
        .frame(maxWidth: Metrics.maxWidth, minHeight: Metrics.minHeight)
        #endif
        // Its own height, never stretched (Apple TV's left column is as tall as the screen).
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.white)
        .background { background.clipShape(shape) }
        .overlay { sheenLayer.clipShape(shape).allowsHitTesting(false) }
        .overlay { shape.strokeBorder(border, lineWidth: 1) }
        // Only a small lift: a list row cuts any wider glow or shadow off in a hard-edged box around the card.
        .shadow(color: .black.opacity(0.3), radius: 3, y: 2)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        // The card reads as one element, so the picture's menu is offered as its actions.
        .accessibilityActions {
            #if !os(tvOS)
            if let avatarActions {
                Button(avatarActions.title, action: avatarActions.choose)
                if let remove = avatarActions.remove { Button(L10n.text("Remove"), action: remove) }
            }
            #endif
        }
        .onAppear {
            guard !reduceMotion else { return }
            sheen = -0.7
            withAnimation(.easeInOut(duration: 1.9).delay(0.35)) { sheen = 1.4 }
        }
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: Metrics.small) {
            AppMark(size: Metrics.mark)
            Text(L10n.text("Yingxia")).font(.system(size: Metrics.brand, weight: .semibold)).tracking(1.5)
            Spacer(minLength: 8)
            badge
        }
    }

    @ViewBuilder private var badge: some View {
        if isPro {
            HStack(spacing: 5) {
                Image(systemName: isCore ? "sparkles" : "crown.fill")
                Text(verbatim: isCore ? "CORE" : "PRO").tracking(1.6)
            }
            .font(.system(size: Metrics.badge, weight: .heavy))
            .foregroundStyle(foilInk)
            .padding(.horizontal, Metrics.badge * 0.9).padding(.vertical, Metrics.badge * 0.42)
            .background(foil, in: Capsule())
            .shadow(color: foilGlow.opacity(0.5), radius: 6)
        } else {
            Text(L10n.text("Member"))
                .font(.system(size: Metrics.badge, weight: .semibold)).tracking(0.8)
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, Metrics.badge * 0.9).padding(.vertical, Metrics.badge * 0.42)
                .background(.white.opacity(0.1), in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.8) }
        }
    }

    private var pointsBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.text("Points")).font(.system(size: Metrics.caption, weight: .medium)).tracking(1)
                .foregroundStyle(.white.opacity(0.6))
            Text(points.formatted())
                .font(.system(size: Metrics.points, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(isPro ? AnyShapeStyle(foil) : AnyShapeStyle(LinearGradient(colors: [.white, Color(white: 0.78)], startPoint: .top, endPoint: .bottom)))
                .contentTransition(.numericText())
                .lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    private var footer: some View {
        HStack(alignment: .bottom, spacing: 12) {
            HStack(spacing: Metrics.small) {
                avatar
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.system(size: Metrics.name, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 7) {
                        ForEach(providers, id: \.self) { provider in
                            Image(systemName: provider == "apple" ? "apple.logo" : "paperplane.fill")
                        }
                    }
                    .font(.system(size: Metrics.caption))
                    .foregroundStyle(.white.opacity(0.55))
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            if let status {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(status.caption).font(.system(size: Metrics.caption, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                    Text(status.value).font(.system(size: Metrics.value, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(isPro ? AnyShapeStyle(foil) : AnyShapeStyle(.white))
                }
                .lineLimit(1).minimumScaleFactor(0.75)
            }
        }
    }

    private var status: (caption: String, value: String)? {
        switch tier {
        case .pro(let until?): (L10n.text("Valid Until"), until.formatted(.dateTime.year().month().day()))
        case .pro(.none): (L10n.text("Yingxia Pro"), L10n.text("Lifetime"))
        case .core(let until?): (L10n.text("Valid Until"), until.formatted(.dateTime.year().month().day()))
        case .core(.none): (L10n.text("Yingxia Core"), L10n.text("Lifetime"))
        case .member: memberSince.map { (L10n.text("Member Since"), $0.formatted(.dateTime.year().month())) }
        }
    }

    @ViewBuilder private var avatar: some View {
        #if os(tvOS)
        picture
        #else
        if let avatarActions {
            #if os(iOS)
            // A menu, not a context menu: iOS lifted the round picture into a pointed, diamond-like preview whatever
            // preview shape it was given. A long press opens the menu from the picture; a tap picks a picture at once.
            Menu { avatarMenu(avatarActions) } label: { picture } primaryAction: { avatarActions.choose() }
                .menuStyle(.button).buttonStyle(.plain)
                .accessibilityIdentifier("account.card.avatar")
            #else
            picture.contextMenu { avatarMenu(avatarActions) }
            #endif
        } else {
            picture
        }
        #endif
    }

    #if !os(tvOS)
    @ViewBuilder private func avatarMenu(_ actions: AvatarActions) -> some View {
        Button(action: actions.choose) { Label(actions.title, systemImage: "photo") }
        if let remove = actions.remove {
            Button(role: .destructive, action: remove) { Label(L10n.text("Remove"), systemImage: "trash") }
        }
    }
    #endif

    private var picture: some View {
        AccountAvatar(name: name, url: avatarURL, size: Metrics.avatar,
                      initialFont: .system(size: Metrics.avatar * 0.44, weight: .semibold, design: .rounded),
                      foreground: isPro ? foilInk : .white,
                      background: isPro ? foil
                                        : LinearGradient(colors: [Color(red: 0.42, green: 0.55, blue: 1),
                                                                  Color(red: 0.25, green: 0.78, blue: 0.95)],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing),
                      border: .white.opacity(0.35), picture: customAvatar)
    }

    // MARK: Surface

    /// The light in the card's top corner.
    private var glow: Color { isPro ? foilGlow : Color(red: 0.32, green: 0.48, blue: 1) }

    private var background: some View {
        ZStack {
            LinearGradient(colors: isPro
                           ? (isCore ? [Color(red: 0.16, green: 0.11, blue: 0.27), Color(red: 0.05, green: 0.035, blue: 0.1)]
                                     : [Color(red: 0.16, green: 0.14, blue: 0.11), Color(red: 0.05, green: 0.045, blue: 0.04)])
                           : [Color(red: 0.15, green: 0.21, blue: 0.47), Color(red: 0.05, green: 0.07, blue: 0.19)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [glow.opacity(isPro ? 0.38 : 0.5), .clear], center: .topTrailing, startRadius: 0, endRadius: Metrics.maxWidth * 0.75)
            // Fine engraved rings, like the guilloche on a banknote, rising from the lower right.
            Canvas { context, size in
                let center = CGPoint(x: size.width * 1.02, y: size.height * 1.18)
                for ring in 0..<22 {
                    let radius = size.height * (0.3 + Double(ring) * 0.07)
                    let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                    context.stroke(circle, with: .color((isPro ? foilGlow : .white).opacity(ring.isMultiple(of: 2) ? 0.11 : 0.06)),
                                   lineWidth: 0.7)
                }
            }
        }
    }

    private var border: LinearGradient {
        LinearGradient(colors: isPro
                       ? [foilGlow.opacity(0.85), foilGlow.opacity(0.12), foilGlow.opacity(0.55)]
                       : [.white.opacity(0.32), .white.opacity(0.05), .white.opacity(0.2)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var sheenLayer: some View {
        GeometryReader { proxy in
            LinearGradient(colors: [.clear, .white.opacity(isPro ? 0.26 : 0.14), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: proxy.size.width * 0.32, height: proxy.size.height * 2.2)
                .rotationEffect(.degrees(20))
                .offset(x: sheen * proxy.size.width, y: -proxy.size.height * 0.6)
        }
    }

    // MARK: Colours and sizes

    /// Gold foil: light and dark bands, so it reads as metal rather than yellow.
    static let gold = LinearGradient(colors: [Color(red: 0.99, green: 0.91, blue: 0.67), Color(red: 0.85, green: 0.67, blue: 0.31),
                                              Color(red: 0.98, green: 0.86, blue: 0.57), Color(red: 0.73, green: 0.53, blue: 0.2)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
    static let goldGlow = Color(red: 0.88, green: 0.69, blue: 0.33)
    /// Text on gold.
    static let ink = Color(red: 0.17, green: 0.12, blue: 0.04)
    /// Core's violet foil, banded like the gold.
    static let violet = LinearGradient(colors: [Color(red: 0.9, green: 0.84, blue: 1), Color(red: 0.62, green: 0.46, blue: 0.96),
                                                Color(red: 0.86, green: 0.78, blue: 1), Color(red: 0.5, green: 0.33, blue: 0.88)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
    static let violetGlow = Color(red: 0.66, green: 0.5, blue: 1)
    /// Text on violet.
    static let violetInk = Color(red: 0.15, green: 0.07, blue: 0.3)

    private enum Metrics {
        #if os(tvOS)
        static let maxWidth: CGFloat = 540, minHeight: CGFloat = 330, radius: CGFloat = 34, padding: CGFloat = 34, gap: CGFloat = 18
        static let mark: CGFloat = 46, brand: CGFloat = 28, badge: CGFloat = 20, caption: CGFloat = 20, points: CGFloat = 76
        static let name: CGFloat = 28, value: CGFloat = 26, avatar: CGFloat = 60, small: CGFloat = 14
        #else
        static let maxWidth: CGFloat = 440, minHeight: CGFloat = 214, radius: CGFloat = 24, padding: CGFloat = 20, gap: CGFloat = 12
        static let mark: CGFloat = 28, brand: CGFloat = 16, badge: CGFloat = 12, caption: CGFloat = 12, points: CGFloat = 46
        static let name: CGFloat = 17, value: CGFloat = 15, avatar: CGFloat = 40, small: CGFloat = 10
        #endif
    }
}

/// A person's picture, with their initial underneath it while it loads or when Telegram has no public picture.
struct AccountAvatar: View {
    let name: String
    let url: URL?
    let size: CGFloat
    let initialFont: Font
    let foreground: Color
    let background: LinearGradient
    var border: Color = .clear
    /// A picture already at hand (the viewer's own, #4038), shown instead of the one at `url`.
    var picture: CGImage? = nil

    @State private var image: CGImage?

    private var initial: String {
        name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "•"
    }

    /// A picture loaded by this view or already decoded by the shared poster cache.
    private var shown: CGImage? {
        picture ?? image ?? url.flatMap { PosterPalette.cachedImage($0) }
    }

    var body: some View {
        ZStack {
            Text(initial).font(initialFont).foregroundStyle(foreground)
            if let shown {
                Image(decorative: shown, scale: 1).resizable().scaledToFill()
            }
        }
        .frame(width: size, height: size)
        .background(background, in: Circle())
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(border, lineWidth: 1) }
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            guard let url, PosterPalette.cachedImage(url) == nil else { return }
            let loaded = await PosterPalette.image(url)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

/// One way to earn points, as a tile: what it gave so far, large, then the rule. The tiles of a row share one height.
struct EarnTile: View {
    let symbol: String
    let tint: Color
    /// The Kubai still drawn instead of the symbol (in the tint's colour).
    let artwork: String
    let title: String
    let detail: String
    let earned: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                KubaiArt(artwork: artwork, side: 30) {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 30, height: 30)
                        .background(tint.opacity(0.16), in: Circle())
                }
                Spacer(minLength: 6)
                Text(verbatim: earned > 0 ? "+\(earned.formatted())" : earned.formatted())
                    .font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(earned > 0 ? tint : .secondary)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.bottom, 4)
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85)
            // "rule · count": the rule, then how often it was earned on a line of its own, so neither breaks mid-phrase.
            let parts = detail.components(separatedBy: " · ")
            VStack(alignment: .leading, spacing: 1) {
                Text(parts[0]).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
                if parts.count > 1 { Text(parts.dropFirst().joined(separator: " · ")).foregroundStyle(.tertiary).lineLimit(1) }
            }
            .font(.caption)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #if os(iOS)
        .background { SettingsStyle.glassPlate(radius: 18) }
        #else
        .background(SettingsStyle.rowFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        #endif
        .accessibilityElement(children: .combine)
    }
}

/// A short status in a tinted capsule, at the end of a row.
struct StatusPill: View {
    let text: String
    let tint: Color
    var body: some View {
        Text(text)
            #if os(tvOS)
            .font(.system(size: 22, weight: .semibold))
            .padding(.horizontal, 14).padding(.vertical, 5)
            #else
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9).padding(.vertical, 3)
            #endif
            .foregroundStyle(tint)
            .background(tint.opacity(0.15), in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

/// The tag of a member with Pro's feedback perks: gold Pro (paid) or purple Core (given by the developer). Next to the
/// name in Settings, and on their feedback, which is taken first.
struct MemberTag: View {
    enum Kind: Equatable {
        case pro, core

        /// From the server's `tier`: "pro" or "core". Nil for anything else, and for Pro where Pro isn't offered.
        @MainActor init?(tier: String?) {
            switch tier {
            case "pro" where AccountStore.shared.proAvailable: self = .pro
            case "core": self = .core
            default: return nil
            }
        }

        var title: String { self == .pro ? L10n.text("Pro") : L10n.text("Core") }
        var note: String {
            self == .pro ? L10n.text("Feedback from Pro members is handled first.") : L10n.text("Feedback from Core members is handled first.")
        }
        var gradient: LinearGradient {
            LinearGradient(colors: self == .pro ? [Color(red: 1, green: 0.72, blue: 0.2), Color(red: 1, green: 0.5, blue: 0.2)]
                                                : [Color(red: 0.69, green: 0.47, blue: 1), Color(red: 0.45, green: 0.3, blue: 0.95)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        /// Words in its colour, readable on light and dark.
        var accent: Color { self == .pro ? Color(red: 0.9, green: 0.55, blue: 0.1) : Color(red: 0.55, green: 0.36, blue: 0.95) }
    }

    let kind: Kind
    var body: some View {
        Text(kind.title)
            #if os(tvOS)
            .font(.system(size: 20, weight: .bold))
            .padding(.horizontal, 12).padding(.vertical, 4)
            #else
            .font(.caption.weight(.bold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            #endif
            .foregroundStyle(.white)
            .background(kind.gradient, in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

/// Gold, for the one button on the page that brings Pro.
struct GoldButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(MemberCard.ink)
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(MemberCard.gold, in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

enum AccountColors {
    static let telegram = Color(red: 0x22 / 255, green: 0x9E / 255, blue: 0xD9 / 255)
}
