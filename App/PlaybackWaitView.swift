import SwiftUI
import TVCore

/// The episode's artwork for the waiting screen.
struct PlaybackArtwork: Equatable {
    var poster: URL?
    var headers: [String: String] = [:]
}

/// What the waiting screen says: one calm line, and a second one only when there is something to try.
struct PlaybackWait: Equatable {
    var message: String
    var caption: String?
    /// Points to the other lines, under the ⋯ button, drawn with that button's own symbol.
    var suggestsLines = false
    /// The other lines are a live channel's, in the Channel List rather than under Episodes.
    var linesInChannelList = false
    /// The small print, once the wait has run `detailsAfter`: the download's speed and size, and the player's last steps.
    var detail: String?
    var steps: [String] = []
    /// Short waits show only the spinner and the line; longer ones say how they are going.
    static let detailsAfter: TimeInterval = 3
}

/// The player's wait, ready to drop into a player's content overlay.
@MainActor struct PlaybackWaitContent {
    let artwork: PlaybackArtwork
    /// The first load shows the artwork; a stall during playback keeps the frame and shows only the words.
    let starting: Bool
    var showsWords = true
    var appearAfter: TimeInterval = 0
    /// When the wait began, if it began before this view (see `PlaybackWaitView.init`).
    var since: Date? = nil
    /// Whether the other lines are a live channel's, for the player that owns the sheet to open.
    var linesInChannelList = false
    /// Opens the Episodes or Channel List sheet, where the player offers one; nil leaves the hint as words.
    var openLines: (() -> Void)? = nil
    /// iPhone and iPad, sideways: where the player's top row ends while its controls show, from the top of the screen.
    /// The words go under it then, a stall's (12-17) and the first load's alike (#8439): at the bottom they sat on the
    /// time and Speed/Episodes row and the seek bar (`PlaybackWaitPlacement`).
    var controlsTop: CGFloat? = nil
    let state: @MainActor (TimeInterval) -> PlaybackWait
    /// Whether the player still waits, asked while the words show: they stayed up over the next episode while it played,
    /// when the queue moved on to it (#10624).
    var waits: @MainActor () -> Bool = { true }
    /// Fades in, but goes at once: the start's wait leaves through its dots by itself (`PlaybackWaitLayer`).
    static let transition = AnyTransition.asymmetric(insertion: .opacity, removal: .identity)
    var view: some View {
        PlaybackWaitView(artwork: artwork, starting: starting, showsWords: showsWords, appearAfter: appearAfter,
                         since: since, openLines: openLines, controlsTop: controlsTop, waits: waits, state: state).id(starting)
    }
}

/// While a video gets ready: its artwork across the whole player, blurred, and one line of words over it. It sits in
/// the player's content overlay, under AVKit's own controls, so a tap still reaches them, and nothing of it covers
/// their rows. Only the line hint itself takes a tap, when the player gives it somewhere to go (#5117).
struct PlaybackWaitView: View {
    let artwork: PlaybackArtwork
    let starting: Bool
    var showsWords = true
    var appearAfter: TimeInterval = 0
    var openLines: (() -> Void)? = nil
    /// `PlaybackWaitContent.controlsTop`.
    var controlsTop: CGFloat? = nil
    /// `PlaybackWaitContent.waits`.
    var waits: @MainActor () -> Bool = { true }
    let state: @MainActor (TimeInterval) -> PlaybackWait
    @State private var started: Date
    @State private var poster: CGImage?
    /// Settings › Playback › Loading Animation, read once a wait begins.
    @State private var pattern = DotPattern.current
    /// Classic (`LoadingStyle`): the spinner and the light sweep from before the dots.
    @State private var classic = LoadingStyle.isClassic

    /// A view made again mid-wait (the Mac's player view is remade when its controls come) picks up where the last one
    /// was: the wait's own start, and the cover already decoded, in its first frame. Starting over, the cover went and
    /// faded back and the words hid again, as if the video had loaded and then gone back to waiting.
    init(artwork: PlaybackArtwork, starting: Bool, showsWords: Bool = true, appearAfter: TimeInterval = 0, since: Date? = nil,
         openLines: (() -> Void)? = nil, controlsTop: CGFloat? = nil, waits: @escaping @MainActor () -> Bool = { true },
         state: @escaping @MainActor (TimeInterval) -> PlaybackWait) {
        self.controlsTop = controlsTop
        self.artwork = artwork
        self.starting = starting
        self.showsWords = showsWords
        self.appearAfter = appearAfter
        self.openLines = openLines
        self.waits = waits
        self.state = state
        _started = State(initialValue: since ?? Date())
        _poster = State(initialValue: starting ? artwork.poster.flatMap { PosterPalette.cachedImage($0, headers: artwork.headers) } : nil)
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let picture = Self.picture(in: proxy.size)
            let layout = Self.layout(size: proxy.size, picture: picture, controlsTop: controlsTop)
            ZStack {
                if starting {
                    Group {
                    // Behind an error only the colours stay, so the message has the stage to itself.
                    if showsWords { artwork(in: proxy.size, picture: picture) } else { ambient }
                }
                .allowsHitTesting(false)
                }
                if showsWords { words(in: proxy.size, layout: layout) }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .task(id: artwork.poster) {
            guard starting, poster == nil, let url = artwork.poster else { return }
            let image = await PosterPalette.image(url, headers: artwork.headers)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.6)) { poster = image }
        }
    }

    /// Where the video will appear: 16:9, fitted and centred, as the players lay it out.
    static func picture(in size: CGSize) -> CGRect {
        let width = min(size.width, size.height * 16 / 9), height = width * 9 / 16
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    /// The artwork's colours, blurred, so the room around the picture is never black.
    private var ambient: some View {
        Color.black.overlay {
            if let poster {
                Image(decorative: poster, scale: 1).resizable().scaledToFill()
                    .blur(radius: 70).opacity(0.55)
                    .overlay(Color.black.opacity(0.32))
                    .transition(.opacity)
            }
        }
        .clipped()
    }

    /// The artwork filling the whole player, blurred, whatever its shape, or plain black when
    /// there is none (Classic: a dark band where the picture will be); either way the chosen pattern's dots breathe across the whole player (`BreathingField`).
    private func artwork(in size: CGSize, picture: CGRect) -> some View {
        ZStack {
            if let poster {
                Color.black.overlay {
                    Image(decorative: poster, scale: 1).resizable().scaledToFill()
                        .blur(radius: max(16, min(size.width, size.height) * 0.04), opaque: true)
                        .overlay(Color.black.opacity(0.3))
                }
                .frame(width: size.width, height: size.height).clipped()
                .transition(.opacity)
            } else {
                Color.black
                // Classic marks where the picture will be with a lighter band; the dots fill the player on plain black.
                if classic {
                    LinearGradient(colors: [Color(white: 0.15), Color(white: 0.06)], startPoint: .top, endPoint: .bottom)
                        .overlay { if !reduceMotion { LightSweep() } }
                        .frame(width: picture.width, height: picture.height).clipped()
                        .position(x: picture.midX, y: picture.midY)
                }
            }
            if !classic {
                // Over the whole player, not just where the picture will be: in portrait that left a band of dots
                // across the middle of a blurred screen.
                BreathingField(pattern: pattern)
                    .frame(width: size.width, height: size.height)
                    .position(x: size.width / 2, y: size.height / 2)
            }
        }
    }

    /// Where the card and the words go.
    private struct WaitLayout {
        /// Room for a tall poster; the card is fitted inside it, centred.
        var card: CGRect
        /// The horizontal centre shared by the card and the words.
        var axis: CGFloat
        /// The words hang from this line when it is set; otherwise they stand `wordsBottom` above the bottom edge.
        var wordsTop: CGFloat?
        var wordsBottom: CGFloat = 0
        /// One line: the hint joins the message, so nothing changes height when it appears.
        var inlineCaption = false
        /// The small print over the words (sideways at the bottom, #6504) rather than under them.
        var detailsAbove = false
    }

    @MainActor private static func layout(size: CGSize, picture: CGRect, controlsTop: CGFloat? = nil) -> WaitLayout {
        #if os(iOS)
        // The player draws its own play/pause button dead centre of the picture; centre the words on that axis.
        let axis = size.width / 2, centre = picture.midY
        if size.height > size.width * 1.2 {
            // Upright: clear of the title bar above, with the words hanging under the card, clear of the scrubber.
            let half = max(40, min(size.height * 0.19, centre - 176, size.height - 230 - centre))
            let card = CGRect(x: axis - (picture.width - 48) / 2, y: centre - half, width: picture.width - 48, height: half * 2)
            return WaitLayout(card: card, axis: axis, wordsTop: card.maxY + 24)
        }
        // Sideways: between the title bar and one line of words, with its small print above the words and clear of
        // the subtitles' band (#6504), just above the scrubber (its top is about 62 pt up). The small print is one
        // detail line and one step at most (`WaitDetails`), lifted out of the stack with `detailsReserve`.
        // While the controls show, the time and the Speed and Episodes buttons sit there, with the title and tags over
        // them: the words hang under the top row instead, clear of the play button, and go back when they hide. The
        // first load's too, once its stream has a timeline and the seek bar is up but no picture has come yet (#8439).
        if let controlsTop {
            return WaitLayout(card: picture, axis: axis, wordsTop: controlsTop + 12, inlineCaption: true, detailsAbove: false)
        }
        let wordsBottom: CGFloat = 68, wordsTop = size.height - wordsBottom - 74 - Self.detailsReserve
        let half = max(40, min(size.height * 0.3, centre - 111, wordsTop - 10 - centre))
        let card = CGRect(x: axis - picture.width * 0.3, y: centre - half, width: picture.width * 0.6, height: half * 2)
        return WaitLayout(card: card, axis: axis, wordsBottom: wordsBottom, inlineCaption: true, detailsAbove: true)
        #elseif os(macOS)
        // Play/pause and ±10 (68 pt high) sit in the middle whenever the controls are up, and they come up with any
        // mouse move, while the video first loads too: the words always hang under them, so they never overlap and
        // don't jump when the controls come and go.
        return WaitLayout(card: picture, axis: size.width / 2, wordsTop: size.height / 2 + 34 + 22)
        #else
        // The words stay low, above the transport bar. AVKit's own wheel in the middle is hidden while they or the dots
        // show (`TitleSafePlayerController.hidesLoadingIndicator`).
        return WaitLayout(card: picture, axis: size.width / 2, wordsBottom: bottomGap)
        #endif
    }

    private func words(in size: CGSize, layout: WaitLayout) -> some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let elapsed = max(0, timeline.date.timeIntervalSince(started))
            let wait = elapsed >= appearAfter && waits() ? state(elapsed) : nil
            let stack = VStack(spacing: 10) {
                if let wait {
                    // Sideways, the small print goes above the words, out of the subtitles' band (#6504). Upright,
                    // there is room under them.
                    if layout.detailsAbove { details(wait, layout: layout) }
                    message(wait, layout: layout)
                    if !layout.detailsAbove { details(wait, layout: layout) }
                }
            }
            .animation(.smooth(duration: 0.45), value: wait)
            .padding(.horizontal, 24)
            .accessibilityElement(children: wait?.suggestsLines == true && openLines != nil ? .contain : .combine)
            VStack(spacing: 0) {
                if let top = layout.wordsTop { Spacer(minLength: 0).frame(height: top) } else { Spacer(minLength: 0) }
                stack
                if layout.wordsTop == nil { Spacer(minLength: 0).frame(height: layout.wordsBottom) } else { Spacer(minLength: 0) }
            }
            .frame(width: size.width, height: size.height)
            .offset(x: layout.axis - size.width / 2)
            .animation(.easeOut(duration: 0.25), value: layout.wordsTop)
        }
    }

    /// The wait's small print: how the download goes and the newest step. Sideways it sits above the words (#6504).
    @ViewBuilder private func details(_ wait: PlaybackWait, layout: WaitLayout) -> some View {
        if wait.detail != nil || !wait.steps.isEmpty {
            WaitDetails(detail: wait.detail, steps: Array(wait.steps.suffix(layout.inlineCaption ? 1 : 2)))
                .frame(maxWidth: Self.captionWidth)
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func message(_ wait: PlaybackWait, layout: WaitLayout) -> some View {
        let content = VStack(spacing: 10) {
            HStack(spacing: 10) {
                if classic { ProgressView().appControlSize(.small).tint(.white) }
                else { BreathingDots(size: Self.markSize, color: .white) }
                // A new message replaces the old with a soft blur rather than two lines crossing.
                line(wait, inline: layout.inlineCaption).lineLimit(1)
                    .id("\(wait.message)|\(wait.caption ?? "")|\(wait.suggestsLines)").transition(.blurReplace)
            }
            .font(Self.pillFont)
            .foregroundStyle(.white)
            .padding(.horizontal, Self.pillPadding * 1.6).padding(.vertical, Self.pillPadding)
            .playerSurface(.regular, in: Capsule(), backed: true)
            if !layout.inlineCaption, let caption = caption(wait) {
                caption.font(Self.captionFont).foregroundStyle(.white.opacity(0.66))
                    .multilineTextAlignment(.center).lineLimit(2)
                    .frame(maxWidth: Self.captionWidth)
                    .transition(.opacity)
            }
        }
        // The whole message is a button (#5117) when it suggests another line.
        // No contentShape: the pill and caption take the tap, the gap between them does not.
        if wait.suggestsLines, let openLines {
            Button(action: openLines) { content }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player.wait.openLines")
        } else {
            content.allowsHitTesting(false)
        }
    }

    private func line(_ wait: PlaybackWait, inline: Bool) -> Text {
        guard inline, let caption = caption(wait) else { return Text(wait.message) }
        return Text(wait.message) + Text("   ") + caption.font(Self.captionFont).foregroundStyle(.white.opacity(0.62))
    }

    /// The second line: a note on a switch the player made, or the way to another line, shown with the button's symbol.
    private func caption(_ wait: PlaybackWait) -> Text? {
        if let caption = wait.caption { return Text(caption) }
        guard wait.suggestsLines else { return nil }
        #if os(tvOS)
        return Text(L10n.text("Another line may be faster:")) + Text(" ") + Text(Image(systemName: "ellipsis.circle")) + Text(" › " + L10n.text("Episodes"))
        #else
        // The player's Episodes button (#524), or for a live channel's lines its Channel List button.
        let (symbol, button) = wait.linesInChannelList ? (PlayerChannelsSheet.symbol, L10n.text("Channel List")) : (PlayerEpisodesSheet.symbol, L10n.text("Episodes"))
        return Text(L10n.text("Another line may be faster:")) + Text(" ") + Text(Image(systemName: symbol)) + Text(" " + button)
        #endif
    }

    #if os(tvOS)
    private static let pillFont = Font.callout.weight(.medium)
    private static let captionFont = Font.caption
    private static let pillPadding: CGFloat = 16
    private static let markSize: CGFloat = 30
    private static let captionWidth: CGFloat = 900
    /// Clears the transport bar, which tvOS shows by itself while a video loads: its scrubber sits about 175 pt up, and
    /// the row of round buttons over it reaches about 280 pt up, so the words and their small print end above that.
    private static let bottomGap: CGFloat = 320
    #elseif os(macOS)
    private static let pillFont = Font.callout.weight(.medium)
    private static let captionFont = Font.footnote
    private static let pillPadding: CGFloat = 10
    private static let markSize: CGFloat = 16
    private static let captionWidth: CGFloat = 520
    #else
    private static let pillFont = Font.subheadline.weight(.medium)
    private static let captionFont = Font.footnote
    private static let pillPadding: CGFloat = 11
    private static let markSize: CGFloat = 18
    private static let captionWidth: CGFloat = 520
    /// Sideways, the small print's room above the words: one detail line and one step (caption and caption2, spaced
    /// 3 pt) and the stack's 10 pt gap, so the words stay about where they were while their small print moves above
    /// them (#6504). With fewer lines the words sit a little higher, away from the subtitles, which is no harm.
    private static let detailsReserve: CGFloat = 44
    #endif
}

/// A wait's small print, under its words or loading mark: how the download goes, then the last steps, the newest brightest.
struct WaitDetails: View {
    var detail: String?
    var steps: [String] = []
    var body: some View {
        VStack(spacing: 3) {
            if let detail { Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.75)) }
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                Text(step).font(.caption2).foregroundStyle(.white.opacity(index == steps.count - 1 ? 0.55 : 0.35))
            }
        }
        .lineLimit(1)
        .multilineTextAlignment(.center)
        .shadow(color: .black.opacity(0.45), radius: 6)
    }
}

/// Classic's wait (`LoadingStyle`): a soft band of warm light that crosses the artwork every few seconds, as if the
/// picture were developing.
private struct LightSweep: View {
    private static let light = Color(red: 1, green: 0.93, blue: 0.83)
    var body: some View {
        GeometryReader { proxy in
            // 30 frames a second is plenty for a slow band of light, and half the work of the display rate.
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                let period = 2.9, travel = 2.2
                let phase = min(1, timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / travel)
                let eased = phase * phase * (3 - 2 * phase)
                let band = max(120, proxy.size.width * 0.4)
                LinearGradient(stops: [.init(color: Self.light.opacity(0), location: 0), .init(color: Self.light.opacity(0.17), location: 0.5),
                                       .init(color: Self.light.opacity(0), location: 1)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: band, height: proxy.size.height * 1.9)
                    .rotationEffect(.degrees(16))
                    .position(x: -band + (proxy.size.width + band * 2) * eased, y: proxy.size.height / 2)
                    .blendMode(.screen)
            }
        }
        .allowsHitTesting(false)
    }
}
