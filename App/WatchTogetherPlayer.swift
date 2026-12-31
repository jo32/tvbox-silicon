import SwiftUI
import TVCore

/// Everyone over the picture: their faces with the controls, what they say as it is said, and the whole conversation in a
/// panel at the side. It also keeps this player where the room is (`WatchTogether.tick`).
struct WatchTogetherPlayer: View {
    let channel: Channel
    let session: PlaybackSession
    /// The player's controls are on screen.
    let controls: Bool
    /// Room for the controls' own rows.
    var top: CGFloat = 76
    var bottom: CGFloat = 150
    @State private var together = WatchTogether.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if together.covers(channel) { content.transition(.opacity) }
        }
        .animation(ContinuousMotion.settle, value: together.covers(channel))
        #if !os(tvOS)
        .asksToLend(inPlayer: true)
        #endif
        .task(id: scenePhase == .active) {
            while !Task.isCancelled {
                if together.covers(channel) { together.tick(session, active: isActive) }
                else if session.roomSpeed != nil { session.followRoom(at: nil) }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
    private var isActive: Bool {
        #if os(macOS)
        // A player behind another window still plays for its viewer.
        true
        #else
        scenePhase == .active
        #endif
    }

    private var content: some View {
        GeometryReader { geometry in
            let size = geometry.size, side = size.width > size.height
            ZStack {
                overPicture(size)
                #if !os(tvOS)
                if together.chatOpen {
                    // A tap beside it closes it.
                    Color.black.opacity(0.001).contentShape(Rectangle()).onTapGesture { close() }.ignoresSafeArea().accessibilityHidden(true)
                    WatchChatPanel(close: close)
                        .frame(width: side ? min(380, size.width * 0.44) : nil, height: side ? nil : max(300, size.height * 0.58))
                        .padding(side ? 10 : 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side ? .trailing : .bottom)
                        .transition(ContinuousMotion.reduced ? .opacity : .move(edge: side ? .trailing : .bottom).combined(with: .opacity))
                }
                #endif
            }
            .animation(ContinuousMotion.nowPlaying, value: together.chatOpen)
        }
        .environment(\.colorScheme, .dark).foregroundStyle(.white)
    }
    private func close() { together.chatOpen = false }

    @ViewBuilder private func overPicture(_ size: CGSize) -> some View {
        // What someone just did: paused, moved, joined.
        ZStack {
            if let notice = together.notice {
                Text(notice).font(.system(size: WatchLook.words * 0.94, weight: .semibold)).lineLimit(1)
                    .padding(.horizontal, 16).padding(.vertical, 9).glassSurface(.regular, in: Capsule())
                    .id(notice).transition(ContinuousMotion.reduced ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .accessibilityIdentifier("watch.notice")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, controls ? top : 18)
        .allowsHitTesting(false)

        // Reactions rise at the right, each with who sent it.
        ZStack(alignment: .bottomTrailing) {
            ForEach(together.waves) { wave in
                WaveRising(wave: wave, size: WatchLook.face * 0.62, height: size.height * 0.42,
                           from: wave.by == together.you ? nil : together.person(wave.by))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, together.chatOpen && size.width > size.height ? min(380, size.width * 0.44) + 40 : 40).padding(.bottom, controls ? bottom : 60)
        .allowsHitTesting(false).accessibilityHidden(true)

        if !together.chatOpen {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(together.fresh) { message in
                    FloatingWords(message: message)
                        .transition(ContinuousMotion.reduced ? .opacity : .asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .opacity))
                }
            }
            .frame(maxWidth: min(460 * WatchLook.words / 16, size.width * 0.7), alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, 18).padding(.bottom, controls ? bottom : 34)
            .animation(ContinuousMotion.settle, value: controls)
            .allowsHitTesting(false)
        }

        faces
            .opacity(controls && !together.chatOpen ? 1 : 0)
            .allowsHitTesting(controls && !together.chatOpen)
            .animation(.easeInOut(duration: 0.25), value: controls)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.leading, 16).padding(.top, top)
    }

    @ViewBuilder private var faces: some View {
        #if os(tvOS)
        WatchFaceStack(people: together.people, size: 58, shown: 8, badge: true)
        #else
        Button { together.chatOpen = true } label: {
            HStack(spacing: 10) {
                WatchFaceStack(people: together.people, size: 32, shown: 5, badge: true)
                PlayerIcon.image("bubble.left.fill").font(.system(size: 15, weight: .semibold)).frame(width: 24)
                    .overlay(alignment: .topTrailing) {
                        if together.unread > 0 {
                            Text("\(together.unread)").font(.system(size: 10, weight: .bold)).monospacedDigit().padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                                .background(.red, in: Capsule()).offset(x: 9, y: -8).transition(WatchLook.arrive)
                        }
                    }
            }
            .padding(.leading, 8).padding(.trailing, 14).frame(height: 48)
            .glassSurface(.regular.interactive(), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(PressedPop(scale: 0.95))
        .animation(WatchLook.pop, value: together.unread)
        .accessibilityLabel(L10n.text("Chat")).accessibilityValue(L10n.text("%lld people", together.people.count))
        .accessibilityIdentifier("watch.player.faces")
        #endif
    }
}

/// Someone's words over the picture for a few seconds.
private struct FloatingWords: View {
    let message: WatchMessage
    var body: some View {
        let face = WatchLook.words * 1.6
        HStack(alignment: .top, spacing: 8) {
            AccountAvatar(name: WatchTogether.name(message.name), url: message.avatar, size: face, initialFont: .system(size: face * 0.42, weight: .semibold, design: .rounded),
                          foreground: .white, background: AudienceAvatar.gradient(WatchTogether.name(message.name)))
            Text(message.text).font(.system(size: WatchLook.words, weight: .medium)).lineLimit(3).padding(.vertical, WatchLook.words * 0.22)
        }
        .padding(.leading, 5).padding(.trailing, 14).padding(.vertical, 5)
        .background(.black.opacity(0.46), in: RoundedRectangle(cornerRadius: face * 0.5 + 5, style: .continuous))
        .accessibilityElement(children: .ignore).accessibilityLabel("\(WatchTogether.name(message.name)): \(message.text)")
        .accessibilityIdentifier("watch.floating")
    }
}

#if !os(tvOS)
private struct WatchChatPanel: View {
    let close: () -> Void
    @State private var together = WatchTogether.shared
    @State private var linesUp = false
    /// A phone on its side with the keyboard up: the words come before the reactions.
    @State private var short = false

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                ScrollView(.horizontal) {
                    HStack(spacing: 9) {
                        ForEach(together.people) { person in
                            if person.id == together.you { WatchFace(person: person, isHost: together.isHost, size: 34) } else {
                                Menu { WatchPersonMenu(person: person, inPlayer: true) } label: { WatchFace(person: person, isHost: person.id == together.room?.host, size: 34) }
                                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                            }
                        }
                    }
                    .padding(4)
                }
                .scrollIndicators(.hidden)
                Menu {
                    WatchTrackMenu()
                    if together.isHost {
                        Toggle(L10n.text("Only Host Controls Playback"), menuIcon: "lock.fill", isOn: Binding(get: { together.room?.locked ?? false }, set: { together.setLocked($0) }))
                    }
                    if together.title?.isLive == false {
                        Button(L10n.text("Line Up My Copy\u{2026}"), menuIcon: "arrow.left.and.right") { withAnimation(ContinuousMotion.settle) { linesUp = true } }
                    }
                } label: { plate("ellipsis") }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .opacity(together.isHost || together.title?.isLive == false ? 1 : 0)
                    .accessibilityLabel(L10n.text("More"))
                Button(action: close) { plate("xmark") }.buttonStyle(PressedPop()).accessibilityLabel(L10n.text("Close")).accessibilityIdentifier("watch.chat.close")
            }
            if linesUp { lineUp.transition(ContinuousMotion.panelTransition) }
            WatchLines()
            if !short { WatchReactions().transition(.opacity) }
            WatchComposer()
        }
        .padding(12)
        .onGeometryChange(for: Bool.self) { $0.size.height < 230 } action: { now in withAnimation(ContinuousMotion.settle) { short = now } }
        .glassSurface(.regular.tint(.black.opacity(0.35)), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .accessibilityElement(children: .contain).accessibilityIdentifier("watch.chat")
    }
    private func plate(_ symbol: String) -> some View {
        PlayerIcon.image(symbol).font(.system(size: 13, weight: .bold)).frame(width: 32, height: 32).background(.white.opacity(0.13), in: Circle()).contentShape(Circle())
    }

    /// Another release of the film can start a few seconds earlier or later than everyone's.
    private var lineUp: some View {
        VStack(spacing: 8) {
            Text(L10n.text("If your copy starts earlier or later than the others', move it until the scenes match.")).font(.system(size: WatchLook.small)).foregroundStyle(.white.opacity(0.65)).multilineTextAlignment(.center)
            HStack(spacing: 8) {
                step(-5); step(-1)
                Text(together.ahead == 0 ? "0 s" : String(format: "%+.0f s", together.ahead)).font(.system(size: 15, weight: .semibold)).monospacedDigit().frame(minWidth: 52).contentTransition(.numericText())
                step(1); step(5)
                Button { withAnimation(ContinuousMotion.settle) { linesUp = false } } label: { plate("checkmark") }.buttonStyle(PressedPop()).accessibilityLabel(L10n.text("Done"))
            }
        }
        .padding(12).frame(maxWidth: .infinity).background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
    private func step(_ seconds: Int) -> some View {
        Button { withAnimation(ContinuousMotion.rows) { together.lineUp(by: Double(seconds)) } } label: {
            Text(seconds > 0 ? "+\(seconds)" : "\u{2212}\(-seconds)").font(.system(size: 14, weight: .semibold)).monospacedDigit().frame(width: 38, height: 32).background(.white.opacity(0.13), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(PressedPop())
    }
}
#endif

#if os(tvOS)
extension WatchTogether {
    /// On the transport bar: a word or a reaction without leaving the picture.
    static func transportMenu() -> UIMenu? {
        let together = shared
        guard let channel = together.store?.playing, together.covers(channel) else { return nil }
        let follow = UIDeferredMenuElement.uncached { complete in
            guard !together.isHost, together.title?.isLive == false else { return complete([]) }
            complete([
                UIAction(title: L10n.text("Follow Host Subtitles"), image: PlayerIcon.uiImage("captions.bubble"), state: together.followsSubtitles ? .on : .off) { _ in together.followsSubtitles.toggle() },
                UIAction(title: L10n.text("Follow Host Audio"), image: PlayerIcon.uiImage("speaker.wave.2"), state: together.followsAudio ? .on : .off) { _ in together.followsAudio.toggle() }
            ])
        }
        let chat = UIDeferredMenuElement.uncached { complete in
            if together.isMuted {
                return complete([UIAction(title: L10n.text("The host muted you."), attributes: .disabled) { _ in }])
            }
            let reactions = UIMenu(options: .displayInline, children: WatchReaction.allCases.map { reaction in
                UIAction(title: "\(reaction.emoji)  \(WatchReactions.name(reaction))") { _ in together.react(reaction) }
            })
            let words = UIMenu(options: .displayInline, children: quickWords.map { words in UIAction(title: words) { _ in together.send(words) } })
            complete([reactions, words])
        }
        return UIMenu(title: L10n.text("Watch Together"), image: PlayerIcon.uiImage(watchTogetherSymbol), children: [follow, chat])
    }
    private static var quickWords: [String] {
        [L10n.text("Haha!"), L10n.text("Did you see that?"), L10n.text("Pause for a moment, please"), L10n.text("I'm back"), L10n.text("This is so good")]
    }
}
#endif

struct WatchTrackMenu: View {
    @State private var together = WatchTogether.shared

    var body: some View {
        if !together.isHost, together.title?.isLive == false {
            Toggle(L10n.text("Follow Host Subtitles"), menuIcon: "captions.bubble", isOn: $together.followsSubtitles)
            Toggle(L10n.text("Follow Host Audio"), menuIcon: "speaker.wave.2", isOn: $together.followsAudio)
        }
    }
}
