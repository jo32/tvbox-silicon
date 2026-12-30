import SwiftUI
import TVCore

// The room before and after the film: a small cinema. Its screen lights the hall in the title's own colours, people take
// their seats under it, and when the host presses Play the lights go down, the screen comes forward and becomes the player.

struct WatchLobby: View {
    @Environment(Store.self) private var store
    @State private var together = WatchTogether.shared
    @State private var token = UUID()
    @State private var screen = CGRect.zero
    @State private var lit = false
    @State private var copied = false
    @State private var copyReset: Task<Void, Never>?
    @State private var signsIn = false
    @State private var asksCode = false
    @State private var typed = ""
    @State private var asksToLeave = false
    #if os(tvOS)
    @FocusState private var playFocused: Bool
    #endif

    private var title: WatchTitle? { together.title }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                Group {
                    switch together.stage {
                    case .room: room(size)
                    case .signIn: message(symbol: watchTogetherSymbol, title: L10n.text("Sign In to Watch Together"), text: L10n.text("Friends see your name and picture in the room."),
                                          action: L10n.text("Sign In")) { signsIn = true }
                    case .failed(let failure):
                        let words = Self.words(failure)
                        message(symbol: words.symbol, title: words.title, text: words.text, action: words.retries ? L10n.text("Try Again") : nil) { together.retry() }
                    case .none, .opening:
                        VStack(spacing: 22) {
                            if title != nil { WatchScreen(lit: true).frame(maxWidth: 520).padding(.horizontal, 40) }
                            ProgressView().appControlSize(.large).tint(.white)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .transition(.opacity)
                if together.countdown != nil { WatchCurtain(screen: screen).transition(.opacity) }
            }
            .frame(width: size.width, height: size.height)
            .coordinateSpace(.named("watch.hall"))
        }
        .background { WatchHall(title: title, lit: lit).allowsHitTesting(false).background { Color.black }.contentShape(Rectangle()).putsKeyboardAway() }
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .animation(ContinuousMotion.settle, value: together.stage)
        .onAppear { withAnimation(ContinuousMotion.reduced ? nil : .easeOut(duration: 1.1).delay(0.15)) { lit = true } }
        .onChange(of: AccountStore.shared.signedIn) { _, signed in if signed { signsIn = false; together.signedIn() } }
        #if os(tvOS)
        .onExitCommand { if together.inRoom { asksToLeave = true } else { together.hide() } }
        .fullScreenCover(isPresented: $signsIn) { NavigationStack { AccountView() } }
        #else
        .sheet(isPresented: $signsIn) {
            NavigationStack {
                AccountView().toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Close")) { signsIn = false } } }
            }
            #if os(macOS)
            .frame(width: 560, height: 620)
            #endif
        }
        #endif
        .alert(L10n.text("Join Another Room"), isPresented: $asksCode) {
            TextField(L10n.text("Room Code"), text: $typed)
                #if !os(macOS)
                .textInputAutocapitalization(.characters)
                #endif
                .autocorrectionDisabled()
            Button(L10n.text("Join")) { if let code = WatchRoom.code(in: typed) { together.join(code, store: store) } }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { Text(L10n.text("The eight letters and numbers from the invitation.")) }
        .confirmationDialog(L10n.text("Leave this room?"), isPresented: $asksToLeave, titleVisibility: .visible) {
            Button(L10n.text("Leave Room"), role: .destructive) { together.leave() }
            #if os(tvOS)
            Button(L10n.text("Keep Room Open")) { together.hide() }
            #endif
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        #if !os(macOS)
        .onAppear { store.catalogSearchSheets.append(token) }
        .onDisappear {
            store.catalogSearchSheets.removeAll { $0 == token }
            // #11026: whether the old lobby goes away before or after the pill asks for it again is
            // one of the things that separates the possible causes; say which it was.
            Diagnostics.shared.record(.info, "watch", "lobby disappeared showsLobby=\(together.showsLobby) inRoom=\(together.inRoom)")
            if !together.showsLobby { together.lobbyGone() }
        }
        // The player opens from here, out of the dark, and closes back to the room (as in `DiscoverSearchView`).
        .fullScreenCover(item: Binding(get: { store.catalogSearchSheets.last == token ? store.playing.map(PlayerSlot.init) : nil },
                                       set: { if $0 == nil { store.playing = nil } })) {
            PlaybackView(channel: $0.channel).environment(store)
        }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watch.lobby")
    }

    // MARK: Layout

    @ViewBuilder private func room(_ size: CGSize) -> some View {
        #if os(tvOS)
        HStack(alignment: .top, spacing: 70) {
            VStack(spacing: 34) {
                WatchScreen(lit: lit).modifier(MeasuresScreen(frame: $screen)).frame(maxHeight: 440)
                heading
                WatchSeats(invite: {}).padding(.top, 22)
                primary.frame(width: 620)
            }
            .frame(maxWidth: .infinity).focusSection()
            tvSide.frame(width: 560).focusSection()
        }
        .padding(.horizontal, 80).padding(.vertical, 56)
        .defaultFocus($playFocused, true)
        #else
        // Short: the keyboard is up, or a phone on its side.
        let wide = size.width >= 700 && size.width > size.height, short = size.height < 560, pad = size.width >= 600
        if wide {
            HStack(spacing: 0) {
                VStack(spacing: short ? 12 : 24) {
                    WatchScreen(lit: lit).modifier(MeasuresScreen(frame: $screen)).frame(maxWidth: 760).layoutPriority(-1).padding(.top, short ? 0 : 8)
                    if !short { heading } else if let title {
                        HStack(spacing: 8) {
                            Text(ContentText.display(title.name)).font(.system(size: WatchLook.words, weight: .semibold)).lineLimit(1)
                            if title.isLive { WatchLiveTag() }
                        }
                    }
                    WatchSeats(invite: copyLink, size: short ? 44 : min(76, size.width / 15))
                    if !short { inviteRow }
                    primary.frame(maxWidth: 380)
                }
                .padding(.horizontal, short ? 16 : 36).padding(.bottom, short ? 8 : 30).padding(.top, short ? 8 : 56)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                chat.padding(.horizontal, 16).padding(.top, short ? 48 : 60).padding(.bottom, 14)
                    .frame(width: min(400, size.width * 0.38))
                    .background { Rectangle().fill(.black.opacity(0.22)).ignoresSafeArea() }
            }
            .overlay(alignment: .top) { bar.padding(.horizontal, 16).padding(.top, 10) }
        } else {
            VStack(spacing: 0) {
                bar.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
                if !short {
                    WatchScreen(lit: lit).modifier(MeasuresScreen(frame: $screen)).frame(maxWidth: pad ? 720 : nil).padding(.horizontal, 24).padding(.top, pad ? 12 : 0)
                    heading.padding(.top, pad ? 28 : 14).padding(.horizontal, 20)
                }
                WatchSeats(invite: copyLink, size: short ? 44 : min(pad ? 84 : WatchLook.face, (size.width - 40) / 6.2)).padding(.top, short ? 34 : pad ? 44 : 30).padding(.horizontal, 20)
                if !short { inviteRow.padding(.top, pad ? 26 : 12).padding(.horizontal, 20) }
                chat.frame(maxWidth: pad ? 640 : nil).padding(.horizontal, 16).padding(.top, 6)
                if !short { primary.frame(maxWidth: pad ? 640 : nil).padding(.horizontal, 16).padding(.top, 10) }
            }
            .padding(.bottom, 8)
            .animation(ContinuousMotion.settle, value: short)
        }
        #endif
    }

    // MARK: Parts

    #if !os(tvOS)
    private var bar: some View {
        HStack {
            Button { together.hide() } label: { plate("chevron.down") }
                .buttonStyle(PressedPop())
                #if os(macOS)
                .keyboardShortcut(.cancelAction)
                #endif
                .accessibilityLabel(L10n.text("Close")).accessibilityIdentifier("watch.close")
            Spacer()
            if together.reconnecting {
                Label(L10n.text("Reconnecting\u{2026}"), systemImage: "wifi.exclamationmark").font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 12).frame(height: 32).glassSurface(.regular, in: Capsule()).transition(.opacity)
                Spacer()
            }
            Menu { menu } label: { plate("ellipsis") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .accessibilityLabel(L10n.text("More")).accessibilityIdentifier("watch.more")
        }
        .animation(ContinuousMotion.settle, value: together.reconnecting)
    }
    private func plate(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).frame(width: 40, height: 40)
            .glassSurface(.regular.interactive(), in: Circle()).contentShape(Circle())
    }
    #endif

    @ViewBuilder private var menu: some View {
        if together.isHost {
            Toggle(L10n.text("Only Host Controls Playback"), menuIcon: "lock.fill", isOn: Binding(get: { together.room?.locked ?? false }, set: { together.setLocked($0) }))
            Toggle(L10n.text("Share My Source with the Room"), menuIcon: "square.and.arrow.up", isOn: Binding(get: { together.sharesSource }, set: { together.setSharesSource($0) }))
        }
        Button(L10n.text("Join Another Room\u{2026}"), menuIcon: "arrow.right") { typed = ""; asksCode = true }
        Button(L10n.text("Leave Room"), menuIcon: "rectangle.portrait.and.arrow.right", role: .destructive) { together.leave() }
    }

    private var heading: some View {
        VStack(spacing: 7) {
            Text(ContentText.display(title?.name ?? "")).font(.system(size: WatchLook.title, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.opacity)
            HStack(spacing: 8) {
                if let title {
                    if title.isLive { WatchLiveTag() } else { episode(title) }
                }
                // A Bilibili part can have a whole sentence for a name: that is what gives way.
                source.layoutPriority(1)
            }
            .font(.system(size: WatchLook.small, weight: .medium)).foregroundStyle(.white.opacity(0.75))
        }
        .multilineTextAlignment(.center)
    }

    /// Which episode, for whoever may choose it.
    @ViewBuilder private func episode(_ title: WatchTitle) -> some View {
        let words = WatchTogether.episodeText(title) ?? title.year.map(String.init)
        if let words {
            if let copy = together.copy, copy.line.count > 1, together.controls {
                Menu {
                    Picker(L10n.text("Episodes"), selection: Binding(get: { copy.episode.id }, set: { id in if let episode = copy.line.first(where: { $0.id == id }) { together.choose(episode) } })) {
                        ForEach(copy.line) { Text(EpisodeRow.title($0.name)).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                } label: { capsule(words, symbol: "chevron.down") }
                    .modifier(CapsuleMenu()).accessibilityIdentifier("watch.episode")
            } else {
                Text(words)
            }
        }
    }

    /// Where this viewer's own copy comes from, and how looking for it goes.
    @ViewBuilder private var source: some View {
        switch together.finding {
        case .looking:
            HStack(spacing: 6) {
                ProgressView().appControlSize(.small)
                Text(together.borrowing ? L10n.text("Opening %@'s source\u{2026}", lender) : L10n.text("Finding it in your sources\u{2026}")).lineLimit(1)
            }
            .transition(.opacity)
        case .ready:
            if let copy = together.copy {
                let matches = together.sources?.matches ?? []
                if matches.count > 1 || (together.offers != nil && !(copy.isLent && matches.isEmpty)) {
                    Menu {
                        ForEach(matches) { match in
                            Button { together.choose(match) } label: {
                                if match.site.key == copy.client.site.key, match.video.id == copy.video.id { Label(SourceLabel(match.site.name).text, menuIcon: "checkmark") }
                                else { Text(SourceLabel(match.site.name).text) }
                            }
                        }
                        if together.offers != nil {
                            Button { if !copy.isLent { together.borrow() } } label: {
                                if copy.isLent { Label(L10n.text("%@'s Source", lender), menuIcon: "checkmark") } else { Text(L10n.text("%@'s Source", lender)) }
                            }
                        }
                    } label: { capsule(copy.isLent ? L10n.text("%@'s Source", lender) : copy.sourceName, symbol: "chevron.up.chevron.down") }
                        .modifier(CapsuleMenu()).accessibilityLabel(L10n.text("Change Source")).accessibilityValue(copy.sourceName)
                } else {
                    Text(copy.isLent ? L10n.text("%@'s Source", lender) : copy.sourceName).lineLimit(1)
                }
            } else if together.station?.isLent == true {
                Text(L10n.text("%@'s Source", lender)).lineLimit(1)
            } else if let list = together.station?.lineup.title, !list.isEmpty {
                Text(list).lineLimit(1)
            }
        case .missing, .noSources:
            Text(together.borrowFailed && together.offers != nil ? L10n.text("Couldn't open %@'s source", lender) : together.title?.isLive == true ? L10n.text("Not in your live playlists") : L10n.text("Not found in your sources")).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.4))
        }
    }

    /// Who lends the room their source. They may have left since: what they lent plays on.
    private var lender: String { together.offers.map { WatchTogether.name($0) } ?? L10n.text("Host") }

    private func capsule(_ text: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Text(text).lineLimit(1)
            Image(systemName: symbol).font(.system(size: WatchLook.small * 0.72, weight: .bold)).opacity(0.7)
        }
        .padding(.horizontal, 11).padding(.vertical, 5)
        .background(.white.opacity(0.13), in: Capsule()).contentShape(Capsule())
    }

    #if !os(tvOS)
    private var inviteRow: some View {
        HStack(spacing: 10) {
            Button(action: copyLink) {
                pill(copied ? L10n.text("Link Copied") : L10n.text("Copy Link"), symbol: copied ? "checkmark" : "link")
            }
            .buttonStyle(PressedPop(scale: 0.95)).accessibilityIdentifier("watch.copyLink")
            if let link = together.room?.link {
                ShareLink(item: link) { pill(L10n.text("Share"), symbol: "square.and.arrow.up") }
                    .buttonStyle(PressedPop(scale: 0.95)).accessibilityIdentifier("watch.share")
            }
            if WatchSharePlay.supported {
                Button { WatchSharePlay.shared.begin() } label: {
                    pill(WatchSharePlay.shared.active ? L10n.text("SharePlay On") : "SharePlay", symbol: "shareplay", on: WatchSharePlay.shared.active)
                }
                .buttonStyle(PressedPop(scale: 0.95)).accessibilityIdentifier("watch.sharePlay")
            }
        }
    }
    private func pill(_ text: String, symbol: String, on: Bool = false) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).contentTransition(.symbolEffect(.replace))
            Text(text).font(.system(size: 14, weight: .semibold)).lineLimit(1).contentTransition(.opacity)
        }
        .foregroundStyle(on ? Color.black : .white)
        .padding(.horizontal, 15).frame(height: 38)
        .glassSurface(on ? .regular.tint(WatchLook.good) : .regular, in: Capsule()).contentShape(Capsule())
    }

    private func copyLink() {
        guard let link = together.room?.link else { return }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.absoluteString, forType: .string)
        #else
        UIPasteboard.general.string = link.absoluteString
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
        withAnimation(WatchLook.pop) { copied = true }
        copyReset?.cancel()
        copyReset = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { withAnimation(WatchLook.pop) { copied = false } }
        }
    }

    private var chat: some View {
        VStack(spacing: 6) {
            WatchLines()
            WatchReactions()
            WatchComposer()
        }
    }
    #endif

    // MARK: Play

    @ViewBuilder private var primary: some View {
        VStack(spacing: 9) {
            if let error = together.playError {
                Text(error).font(.system(size: WatchLook.small)).foregroundStyle(Color(red: 1, green: 0.62, blue: 0.55)).lineLimit(2).multilineTextAlignment(.center).transition(.opacity)
            }
            if canBorrow {
                big(L10n.text("Use %@'s Source", lender), symbol: "play.fill") { together.borrow() }
            } else if notHere {
                big(together.finding == .noSources ? L10n.text("Add a Source") : title?.isLive == true ? L10n.text("Find a Channel") : L10n.text("Search Sources"), symbol: together.finding == .noSources ? "plus" : "magnifyingglass") { lookElsewhere() }
            } else if together.room?.started == true {
                big(together.someoneWatches ? L10n.text("Join In") : L10n.text("Play"), symbol: "play.fill") { together.watch() }
            } else if together.isHost {
                big(L10n.text("Play for Everyone"), symbol: "play.fill") { together.begin() }
            } else {
                HStack(spacing: 9) {
                    if let host = together.host { WatchFace(person: host, size: WatchLook.words * 1.7, badge: false) }
                    Text(L10n.text("Starts when %@ presses Play", together.host.map { WatchTogether.name($0) } ?? ""))
                        .font(.system(size: WatchLook.words, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: .infinity).frame(height: bigHeight)
                .background(.white.opacity(0.08), in: Capsule())
                #if os(tvOS)
                .focusable().focused($playFocused)
                #endif
            }
            if canBorrow {
                Text(L10n.text("Only in this room. Nothing is added to your subscriptions.")).font(.system(size: WatchLook.small)).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center).transition(.opacity)
            }
            // Who the host would leave behind by starting now.
            // Its line is always kept, so Play stays where it is as people come.
            if together.isHost, together.room?.started == false {
                Text(waiting.isEmpty ? " " : waiting.count == 1 ? L10n.text("%@ is still getting ready", WatchTogether.name(waiting[0])) : L10n.text("%lld people are still getting ready", waiting.count))
                    .font(.system(size: WatchLook.small)).foregroundStyle(.white.opacity(0.6)).contentTransition(.opacity).accessibilityHidden(waiting.isEmpty)
            }
        }
        .animation(ContinuousMotion.settle, value: together.finding)
        .animation(ContinuousMotion.settle, value: together.offers?.id)
        .animation(ContinuousMotion.settle, value: together.room?.started)
        .animation(ContinuousMotion.settle, value: waiting.map(\.id))
    }
    /// The title is in none of this viewer's own sources.
    private var notHere: Bool { together.finding == .missing || together.finding == .noSources }
    private var canBorrow: Bool {
        notHere && together.offers != nil && !(together.borrowFailed && together.playError != nil)
    }
    private var waiting: [WatchPerson] { together.others.filter { !$0.isAway && [.choosing, .finding, .missing].contains($0.status) } }
    #if os(tvOS)
    private let bigHeight: CGFloat = 82
    #elseif os(macOS)
    private let bigHeight: CGFloat = 44
    #else
    private let bigHeight: CGFloat = 54
    #endif

    private func big(_ text: String, symbol: String, action: @escaping () -> Void) -> some View {
        // Signing in and trying again wait for nothing.
        let ready = together.stage != .room || together.finding != .looking
        return Button(action: action) {
            #if os(tvOS)
            Label(text, systemImage: symbol).frame(maxWidth: .infinity)
            #else
            HStack(spacing: 9) {
                if ready { Image(systemName: symbol) } else { ProgressView().controlSize(.small).tint(.black).environment(\.colorScheme, .light) }
                Text(text)
            }
            .font(.system(size: bigHeight * 0.32, weight: .bold)).foregroundStyle(.black)
            .frame(maxWidth: .infinity).frame(height: bigHeight)
            .background(.white.opacity(ready ? 1 : 0.6), in: Capsule()).contentShape(Capsule())
            #endif
        }
        #if os(tvOS)
        .buttonStyle(DiscoverTVActionStyle(height: 82, font: 30)).focused($playFocused)
        #else
        .buttonStyle(PressedPop(scale: 0.97))
        #endif
        .disabled(!ready)
        .accessibilityIdentifier("watch.play")
    }

    private func lookElsewhere() {
        let name = title?.name ?? "", live = title?.isLive == true, none = together.finding == .noSources
        together.hide()
        if none { store.section = .sites } else if live { store.section = .live } else { store.searchVideos(name) }
    }

    // MARK: Without a room

    private func message(symbol: String, title: String, text: String, action: String?, perform: @escaping () -> Void) -> some View {
        VStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: WatchLook.title * 1.7, weight: .medium)).foregroundStyle(.white.opacity(0.9)).padding(.bottom, 4)
            Text(title).font(.system(size: WatchLook.title, weight: .bold))
            Text(text).font(.system(size: WatchLook.words)).foregroundStyle(.white.opacity(0.7))
            VStack(spacing: 10) {
                if let action { big(action, symbol: "arrow.right", action: perform) }
                Button(L10n.text("Close")) { together.leave() }
                    #if os(tvOS)
                    .buttonStyle(DiscoverTVActionStyle(height: 70, font: 26))
                    #else
                    .buttonStyle(.plain).font(.system(size: WatchLook.words, weight: .medium)).foregroundStyle(.white.opacity(0.75)).frame(minHeight: 44)
                    #endif
            }
            .frame(maxWidth: 340).padding(.top, 12)
        }
        .multilineTextAlignment(.center).padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func words(_ failure: WatchRoomService.Failure) -> (symbol: String, title: String, text: String, retries: Bool) {
        switch failure {
        case .replaced: ("person.crop.circle", L10n.text("Watch Together"), failure.localizedDescription, false)
        case .gone: ("door.left.hand.closed", L10n.text("This Room Has Closed"), L10n.text("Ask for a new link, or open a room of your own from any title."), false)
        case .full: ("person.3.fill", L10n.text("This Room Is Full"), L10n.text("Ten people are in it already."), true)
        case .removed: ("hand.raised.fill", L10n.text("You Were Removed"), L10n.text("The host asked you to leave this room."), false)
        case .tooMany: ("hourglass", L10n.text("Too Many Tries"), L10n.text("Wait a minute, then try again."), true)
        default: ("wifi.exclamationmark", L10n.text("Couldn't Reach the Room"), L10n.text("Check your connection, then try again."), true)
        }
    }

    // MARK: Apple TV

    #if os(tvOS)
    private var tvSide: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 28) {
                if let link = together.room?.link { WatchQR(url: link).frame(width: 190, height: 190) }
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.text("Scan to join")).font(.system(size: 25, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                    Text(WatchRoom.spaced(together.room?.code ?? "")).font(.system(size: 38, weight: .bold, design: .monospaced)).minimumScaleFactor(0.7).lineLimit(1)
                    Menu { menu } label: { Image(systemName: "ellipsis") }
                        .buttonStyle(DiscoverTVActionStyle(height: 62, font: 26, padding: 24)).accessibilityLabel(L10n.text("More"))
                }
            }
            WatchLines()
            WatchReactions()
            WatchComposer()
        }
    }
    #endif
}

#if !os(tvOS)
private struct CapsuleMenu: ViewModifier {
    func body(content: Content) -> some View { content.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true) }
}
#else
private struct CapsuleMenu: ViewModifier {
    func body(content: Content) -> some View { content.buttonStyle(AudienceTVFocusStyle(corner: 24, inset: 6)) }
}
/// The invitation, for a phone's camera.
private struct WatchQR: View {
    let url: URL
    @State private var image: CGImage?
    var body: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.white)
            .overlay { if let image { Image(decorative: image, scale: 1).interpolation(.none).resizable().padding(14) } }
            .task(id: url) { image = QRCode.image(url.absoluteString) }
            .accessibilityLabel(url.absoluteString)
    }
}
#endif

struct WatchLiveTag: View {
    var body: some View {
        Text(L10n.text("LIVE")).font(.system(size: WatchLook.small * 0.82, weight: .heavy)).foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 2.5).background(Color(red: 0.93, green: 0.2, blue: 0.24), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

private struct MeasuresScreen: ViewModifier {
    @Binding var frame: CGRect
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("watch.hall")) } action: { frame = $0 }
    }
}

// MARK: The screen

/// The title's picture, as large as its place allows, 16 by 9.
struct WatchPicture: View {
    @State private var together = WatchTogether.shared
    /// Kept small where it is only light.
    var pixels = 1600
    var body: some View {
        let title = together.title
        if let url = title?.backdrop ?? title?.poster {
            TMDBArtwork(url: url, maxPixels: pixels)
        } else if title?.isLive == true {
            ZStack {
                AudienceAvatar.gradient(title?.name ?? "")
                if let channel = together.station?.channel, pixels > 600 { ChannelLogo(channel: channel, size: 108) }
                else if pixels > 600 { Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 54, weight: .medium)).foregroundStyle(.white.opacity(0.9)) }
            }
        } else if let video = together.copy?.video, let cover = video.poster {
            // The cover this viewer's own source has: nobody is told of it.
            PosterImage(url: cover, headers: video.posterHeaders, symbol: nil, pixels: pixels, shape: 16 / 9)
        } else {
            ZStack {
                AudienceAvatar.gradient(title?.name ?? "")
                if pixels > 600 { Text(ContentText.display(title?.name ?? "")).font(.system(size: 34, weight: .heavy)).multilineTextAlignment(.center).minimumScaleFactor(0.4).padding(26) }
            }
        }
    }
}

private struct WatchScreen: View {
    let lit: Bool
    private let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    var body: some View {
        Color.black.aspectRatio(16 / 9, contentMode: .fit)
            .overlay { WatchPicture().opacity(lit ? 1 : 0) }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 1) }
            // The picture's own light, falling out of it into the hall.
            .background {
                GeometryReader { geometry in
                    WatchPicture(pixels: 240).frame(width: geometry.size.width, height: geometry.size.height).clipped()
                        .blur(radius: geometry.size.width * 0.09, opaque: false).saturation(1.5)
                        .scaleEffect(x: 1.06, y: 1.16).offset(y: geometry.size.height * 0.1)
                        .opacity(lit ? 0.75 : 0)
                }
                .allowsHitTesting(false)
            }
            .scaleEffect(lit || ContinuousMotion.reduced ? 1 : 0.94)
            .accessibilityHidden(true)
    }
}

/// The dark room, with the title's colours moving slowly on its walls. Moved by Core Animation (`DriftingGlows`), so an open
/// lobby costs nothing while everyone waits.
private struct WatchHall: View {
    let title: WatchTitle?
    let lit: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var colors: [Color] = []
    private static let house = [Color(red: 0.36, green: 0.3, blue: 0.62), Color(red: 0.62, green: 0.28, blue: 0.42), Color(red: 0.16, green: 0.36, blue: 0.56)]
    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.035, blue: 0.055)
            GeometryReader { geometry in
                let size = geometry.size, reach = max(size.width, size.height)
                let found = colors.isEmpty ? Self.house : colors
                let at: [(CGPoint, CGPoint)] = [(CGPoint(x: size.width * 0.15, y: size.height * 0.1), CGPoint(x: size.width * 0.4, y: size.height * 0.28)),
                                                (CGPoint(x: size.width * 0.95, y: size.height * 0.32), CGPoint(x: size.width * 0.66, y: size.height * 0.14)),
                                                (CGPoint(x: size.width * 0.35, y: size.height * 0.95), CGPoint(x: size.width * 0.75, y: size.height * 0.82))]
                DriftingGlows(glows: at.enumerated().map { index, way in
                    let color = found[index % found.count], strength = index == 2 ? 0.2 : 0.36
                    return .init(colors: [1, 0.72, 0.36, 0.1, 0].map { color.opacity(strength * $0).resolve(in: EnvironmentValues()) }, locations: [0, 0.25, 0.5, 0.78, 1],
                                 size: CGSize(width: reach * 1.15, height: reach * 0.95), from: way.0, to: way.1)
                }, duration: 14, curve: [1 / 3, 0, 2 / 3, 1], still: reduceMotion)
            }
            .opacity(lit ? 1 : 0)
        }
        .ignoresSafeArea()
        .task(id: title?.backdrop ?? title?.poster) {
            guard let url = title?.backdrop ?? title?.poster else { colors = []; return }
            let found = await PosterPalette.colors(url, count: 3)
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.8)) { colors = found } }
        }
    }
}

/// The lights go down and the screen comes towards everyone; at nought it fills the room and goes dark, and the player opens.
private struct WatchCurtain: View {
    /// Where the lobby's screen is.
    let screen: CGRect
    @State private var together = WatchTogether.shared
    private var number: Int { together.countdown ?? 0 }

    var body: some View {
        GeometryReader { geometry in
            let full = CGRect(origin: .zero, size: geometry.size)
            let start = screen.width > 1 ? screen : full.insetBy(dx: full.width * 0.2, dy: full.height * 0.3)
            // A little closer with each number.
            let near = number == 0 ? 1 : CGFloat(3 - min(3, number)) * 0.09
            let frame = ContinuousMotion.reduced && number > 0 ? start : CGRect(x: start.minX + (full.minX - start.minX) * near, y: start.minY + (full.minY - start.minY) * near,
                                                                              width: start.width + (full.width - start.width) * near, height: start.height + (full.height - start.height) * near)
            ZStack {
                Color.black.opacity(number == 0 ? 1 : 0.72).ignoresSafeArea()
                WatchPicture().frame(width: frame.width, height: frame.height).clipShape(RoundedRectangle(cornerRadius: number == 0 ? 0 : 16, style: .continuous))
                    .overlay { Color.black.opacity(number == 0 ? 1 : 0.42).clipShape(RoundedRectangle(cornerRadius: number == 0 ? 0 : 16, style: .continuous)) }
                    .position(x: frame.midX, y: frame.midY)
                if number > 0 {
                    CountRing(number: number, size: min(150, start.height * 0.62)).id(number)
                        .transition(ContinuousMotion.reduced ? .opacity : .asymmetric(insertion: .scale(scale: 1.7).combined(with: .opacity), removal: .scale(scale: 0.6).combined(with: .opacity)))
                        .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(number > 0 ? "\(number)" : L10n.text("Loading\u{2026}"))
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .medium), trigger: number)
        #endif
    }
}

/// The number inside a ring that empties in its second.
private struct CountRing: View {
    let number: Int
    let size: CGFloat
    @State private var spent = false
    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: size * 0.035)
            Circle().trim(from: 0, to: spent ? 0 : 1).stroke(.white, style: StrokeStyle(lineWidth: size * 0.035, lineCap: .round)).rotationEffect(.degrees(-90))
            Text("\(number)").font(.system(size: size * 0.56, weight: .bold, design: .rounded)).monospacedDigit()
        }
        .frame(width: size, height: size).foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 14)
        .onAppear { if !ContinuousMotion.reduced { withAnimation(.linear(duration: 0.95)) { spent = true } } }
    }
}

// MARK: Where it opens

#if os(macOS)
/// The lobby over the library window; the player has a window of its own.
struct WatchLobbyOverlay: View {
    @Environment(Store.self) private var store
    @State private var together = WatchTogether.shared
    var body: some View {
        ZStack {
            if together.showsLobby {
                WatchLobby().transition(ContinuousMotion.reduced ? .opacity : .opacity.combined(with: .scale(scale: 1.03)))
            }
        }
        .animation(ContinuousMotion.settle, value: together.showsLobby)
    }
}
#else
/// A view UIKit presents never hears whether the app is in front: SwiftUI tells it "background" throughout. The room, and the
/// player it opens, need to know: a pause while the app is away is not the viewer's.
private struct FollowsAppPhase: ViewModifier {
    @State private var phase = ScenePhase.active
    private func on(_ name: Notification.Name) -> NotificationCenter.Publisher { NotificationCenter.default.publisher(for: name) }
    func body(content: Content) -> some View {
        content.environment(\.scenePhase, phase)
            .onReceive(on(UIApplication.didBecomeActiveNotification)) { _ in phase = .active }
            .onReceive(on(UIApplication.willResignActiveNotification)) { _ in phase = .inactive }
            .onReceive(on(UIApplication.didEnterBackgroundNotification)) { _ in phase = .background }
            .onReceive(on(UIApplication.willEnterForegroundNotification)) { _ in phase = .inactive }
    }
}

/// Puts the lobby over whatever is on screen: a tab's page, a sheet, the catalog search.
@MainActor final class WatchLobbyPresenter {
    static let shared = WatchLobbyPresenter()
    private weak var host: UIViewController?
    private var task: Task<Void, Never>?
    /// A dismissal is still running. The pill is back as soon as the lobby starts going (#11026:
    /// back, then tap the pill, and the app froze), so a tap can ask for the lobby again while
    /// UIKit is still taking the old one away. `host` stays set until that finishes, and a
    /// request made meanwhile waits here instead of presenting over the dismissal.
    private var dismissing = false
    private var wanted: Store?

    func present(_ store: Store) {
        if dismissing {
            guard wanted == nil else {
                Diagnostics.shared.record(.warning, "watch", "lobby present asked again while dismissal runs; ignored")
                return
            }
            wanted = store
            Diagnostics.shared.record(.warning, "watch", "lobby present asked while dismissal runs; waiting for it")
            return
        }
        task?.cancel()
        guard host == nil else {
            Diagnostics.shared.record(.warning, "watch", "lobby present asked while a lobby host is still set; ignored")
            return
        }
        task = Task {
            // A page still opening or a player still closing goes first; at launch, the window and the app's lock do.
            for _ in 0..<150 {
                guard !Task.isCancelled, WatchTogether.shared.showsLobby else { return }
                if !AppLock.shared.hidesContent, let top = Self.top() {
                    let lobby = UIHostingController(rootView: WatchLobby().environment(store).modifier(FollowsAppPhase()))
                    lobby.modalPresentationStyle = .fullScreen
                    lobby.view.backgroundColor = UIColor(red: 0.035, green: 0.035, blue: 0.055, alpha: 1)
                    lobby.overrideUserInterfaceStyle = .dark
                    if UIAccessibility.isReduceMotionEnabled { lobby.modalTransitionStyle = .crossDissolve }
                    host = lobby
                    Diagnostics.shared.record(.info, "watch", "lobby presenting over \(type(of: top))")
                    top.present(lobby, animated: true)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            Diagnostics.shared.record(.warning, "watch", "lobby never found a presenter; giving up")
            WatchTogether.shared.lobbyGone()
        }
    }
    func dismiss() {
        task?.cancel(); task = nil
        wanted = nil
        guard let closing = host else {
            Diagnostics.shared.record(.warning, "watch", "lobby dismiss asked with no host set")
            return
        }
        guard !dismissing else {
            Diagnostics.shared.record(.warning, "watch", "lobby dismiss asked again while dismissal runs; ignored")
            return
        }
        dismissing = true
        Diagnostics.shared.record(.info, "watch", "lobby dismissal started")
        // `closing` is held by the completion, and `host` is only cleared there: clearing it up
        // front let a pill tap present a new lobby over this dismissal (#11026).
        closing.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            self.dismissing = false
            if self.host === closing { self.host = nil }
            Diagnostics.shared.record(.info, "watch", "lobby dismissal finished wanted=\(self.wanted != nil) showsLobby=\(WatchTogether.shared.showsLobby)")
            guard let wanted = self.wanted, WatchTogether.shared.showsLobby else { self.wanted = nil; return }
            self.wanted = nil
            self.present(wanted)
        }
    }

    /// The view controller in front, unless something is still coming or going.
    private static func top() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter { $0.activationState == .foregroundActive }
        guard let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow), var top = window.rootViewController else { return nil }
        while let next = top.presentedViewController { top = next }
        return top.isBeingPresented || top.isBeingDismissed || top.transitionCoordinator != nil ? nil : top
    }
}
#endif

#if !os(tvOS)
/// The room, still open while the viewer looks around: who is in it, and what was said meanwhile. A tap goes back.
struct WatchTogetherPill: View {
    @State private var together = WatchTogether.shared
    var body: some View {
        ZStack {
            if together.inRoom, !together.showsLobby {
                Button {
                    Diagnostics.shared.record(.info, "watch", "lobby pill tapped inRoom=\(together.inRoom) showsLobby=\(together.showsLobby)")
                    together.show()
                } label: {
                    HStack(spacing: 10) {
                        WatchFaceStack(people: together.people, size: 30, shown: 3)
                        Text(together.title.map { ContentText.display($0.name) } ?? "").font(.system(size: 14, weight: .semibold)).lineLimit(1).frame(maxWidth: 130, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                        if together.unread > 0 {
                            Text("\(together.unread)").font(.system(size: 12, weight: .bold)).monospacedDigit().foregroundStyle(.white)
                                .padding(.horizontal, 7).frame(minWidth: 21, minHeight: 21).background(Color.red, in: Capsule()).transition(WatchLook.arrive)
                        }
                    }
                    .padding(.leading, 8).padding(.trailing, 14).frame(height: 46)
                    .glassSurface(.regular.interactive(), in: Capsule()).contentShape(Capsule())
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
                }
                .buttonStyle(PressedPop(scale: 0.95))
                .accessibilityLabel(L10n.text("Watch Together")).accessibilityIdentifier("watch.pill")
                .transition(ContinuousMotion.reduced ? .opacity : .scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .animation(WatchLook.pop, value: together.inRoom && !together.showsLobby)
        .animation(WatchLook.pop, value: together.unread)
    }
}
#endif

/// Faces side by side, each over the next.
struct WatchFaceStack: View {
    let people: [WatchPerson]
    let size: CGFloat
    var shown = 5
    var badge = false
    @State private var together = WatchTogether.shared
    var body: some View {
        let first = people.prefix(shown)
        HStack(spacing: badge ? size * 0.14 : -size * 0.26) {
            ForEach(Array(first.enumerated()), id: \.element.id) { index, person in
                WatchFace(person: person, isHost: person.id == together.room?.host, size: size, badge: badge).zIndex(Double(shown - index)).transition(WatchLook.arrive)
            }
            if people.count > shown {
                Text("+\(people.count - shown)").font(.system(size: size * 0.36, weight: .bold)).frame(width: size, height: size).background(.black.opacity(0.55), in: Circle())
            }
        }
        .animation(WatchLook.pop, value: people.map(\.id))
    }
}
