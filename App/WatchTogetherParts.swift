import SwiftUI
import TVCore

// What the lobby and the player share: faces with what they are doing, the row of seats, waves rising from a face, and the
// conversation.

@MainActor enum WatchLook {
    #if os(tvOS)
    static let face: CGFloat = 104, name: CGFloat = 23, words: CGFloat = 26, small: CGFloat = 22, title: CGFloat = 46, corner: CGFloat = 34
    #elseif os(macOS)
    static let face: CGFloat = 60, name: CGFloat = 12, words: CGFloat = 13.5, small: CGFloat = 12, title: CGFloat = 25, corner: CGFloat = 22
    #else
    static let face: CGFloat = 58, name: CGFloat = 12, words: CGFloat = 16, small: CGFloat = 13, title: CGFloat = 23, corner: CGFloat = 24
    #endif
    static let good = Color(red: 0.24, green: 0.86, blue: 0.52)
    /// Someone sits down, a badge changes.
    static var pop: Animation { ContinuousMotion.reduced ? .easeInOut(duration: 0.15) : .spring(response: 0.42, dampingFraction: 0.62) }
    static var arrive: AnyTransition { ContinuousMotion.reduced ? .opacity : .scale(scale: 0.3).combined(with: .opacity) }
}

/// A person's picture in the room: gold around the host, and what they are doing in the corner.
struct WatchFace: View {
    let person: WatchPerson
    var isHost = false
    var size = WatchLook.face
    /// Their state in the corner; without it only the face.
    var badge = true

    var body: some View {
        AccountAvatar(name: WatchTogether.name(person), url: person.avatar, size: size,
                      initialFont: .system(size: size * 0.42, weight: .semibold, design: .rounded),
                      foreground: .white, background: AudienceAvatar.gradient(WatchTogether.name(person)))
            .overlay {
                if isHost { Circle().strokeBorder(MemberCard.gold, lineWidth: max(1.5, size * 0.05)).padding(-size * 0.075) }
            }
            .overlay(alignment: .topLeading) {
                if isHost, size > 40 {
                    Image(systemName: "crown.fill").font(.system(size: size * 0.27, weight: .bold))
                        .foregroundStyle(MemberCard.gold)
                        .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                        .rotationEffect(.degrees(-24))
                        .offset(x: -size * 0.1, y: -size * 0.17)
                        .transition(WatchLook.arrive)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if badge, !person.isAway { WatchBadge(status: person.status, size: size * 0.36).offset(x: size * 0.05, y: size * 0.05) }
            }
            .opacity(person.isAway ? 0.38 : 1)
            .animation(WatchLook.pop, value: person)
            .animation(WatchLook.pop, value: isHost)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibility)
    }

    private var accessibility: String {
        let name = WatchTogether.name(person), state = person.isAway ? L10n.text("Reconnecting\u{2026}") : Self.words(person.status)
        return [name, isHost ? L10n.text("Host") : nil, state].compactMap { $0 }.joined(separator: ", ")
    }

    static func words(_ status: WatchPerson.Status) -> String {
        switch status {
        case .choosing, .finding: L10n.text("Getting Ready")
        case .ready: L10n.text("Ready")
        case .missing: L10n.text("Looking for a Source")
        case .watching: L10n.text("Watching")
        case .paused: L10n.text("Paused")
        case .buffering: L10n.text("Loading\u{2026}")
        }
    }
}

/// Ready is a green tick, waiting three dots, trouble an amber mark.
private struct WatchBadge: View {
    let status: WatchPerson.Status
    let size: CGFloat

    private var look: (symbol: String, fill: Color, ink: Color) {
        switch status {
        case .choosing, .finding: ("ellipsis", Color(white: 0.28), .white)
        case .ready: ("checkmark", WatchLook.good, .black)
        case .missing: ("questionmark", Color(red: 1, green: 0.72, blue: 0.27), .black)
        case .watching: ("play.fill", WatchLook.good, .black)
        case .paused: ("pause.fill", Color(white: 0.92), .black)
        case .buffering: ("ellipsis", Color(red: 1, green: 0.72, blue: 0.27), .black)
        }
    }

    var body: some View {
        let look = look
        Image(systemName: look.symbol)
            .font(.system(size: size * 0.5, weight: .black))
            .foregroundStyle(look.ink)
            .frame(width: size, height: size)
            .background(look.fill, in: Circle())
            .overlay { Circle().strokeBorder(.black.opacity(0.55), lineWidth: max(1.5, size * 0.1)).padding(-max(1, size * 0.07)) }
            .id(look.symbol)
            .transition(WatchLook.arrive)
    }
}

// MARK: Seats

/// Rows of five, each bent like the rows of a cinema: its middle is furthest from the screen above.
struct SeatRows: SwiftUI.Layout {
    var spacing: CGFloat = 14
    var line: CGFloat = 16
    var bend: CGFloat = 9
    private static let row = 5

    private func rows(_ count: Int) -> [Range<Int>] {
        stride(from: 0, to: count, by: Self.row).map { $0..<min(count, $0 + Self.row) }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }, tallest = sizes.map(\.height).max() ?? 0, widest = sizes.map(\.width).max() ?? 0
        let rows = rows(subviews.count).count
        let needed = CGFloat(min(Self.row, subviews.count)) * (widest + spacing) - spacing
        return CGSize(width: min(proposal.width ?? needed, needed), height: CGFloat(rows) * (tallest + line) - line + bend)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }, tallest = sizes.map(\.height).max() ?? 0, widest = sizes.map(\.width).max() ?? 0
        // A narrow phone brings the seats together rather than cutting one off.
        let step = min(widest + spacing, (bounds.width - widest) / CGFloat(Self.row - 1))
        for (index, row) in rows(subviews.count).enumerated() {
            let middle = CGFloat(row.count - 1) / 2
            for seat in row {
                let away = CGFloat(seat - row.lowerBound) - middle, arc = 1 - (away / 2) * (away / 2)
                subviews[seat].place(at: CGPoint(x: bounds.midX + away * step, y: bounds.minY + CGFloat(index) * (tallest + line) + bend * arc),
                                     anchor: .top, proposal: .unspecified)
            }
        }
    }
}

/// Everyone in the room, and the seats still free.
struct WatchSeats: View {
    /// A free seat was tapped: invite someone.
    let invite: () -> Void
    var size = WatchLook.face
    @State private var together = WatchTogether.shared

    private var free: Int {
        let count = together.people.count
        return max(0, (count < 5 ? 5 : min(WatchRoom.seats, count + 1)) - count)
    }

    var body: some View {
        SeatRows(spacing: size * 0.26, line: size * 0.26, bend: size * 0.16) {
            ForEach(together.people) { person in
                WatchSeat(person: person, size: size).transition(WatchLook.arrive)
            }
            ForEach(0..<free, id: \.self) { index in
                FreeSeat(size: size, first: index == 0, invite: invite).transition(.opacity)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("watch.seats")
    }
}

private struct WatchSeat: View {
    let person: WatchPerson
    let size: CGFloat
    @State private var together = WatchTogether.shared

    private var isHost: Bool { person.id == together.room?.host }
    /// Only the newest words in the room: the conversation has the rest, and two bubbles would cover each other.
    private var said: WatchMessage? { together.fresh.last.flatMap { $0.by == person.id ? $0 : nil } }

    var body: some View {
        Group {
            if person.id == together.you { face } else {
                Menu { WatchPersonMenu(person: person) } label: { face }
                    #if os(macOS)
                    .menuStyle(.button).menuIndicator(.hidden)
                    #endif
                    #if os(tvOS)
                    .buttonStyle(AudienceTVFocusStyle(corner: 28, inset: 10))
                    #else
                    .buttonStyle(.plain)
                    #endif
            }
        }
        // Over the seats beside it.
        .zIndex(said == nil && !together.waves.contains { $0.by == person.id } ? 0 : 1)
    }

    private var face: some View {
        VStack(spacing: size * 0.15) {
            WatchFace(person: person, isHost: isHost, size: size)
                .background { if together.arrivals.contains(person.id) { ArrivalRing(size: size) } }
                .overlay(alignment: .top) {
                    ZStack {
                        if let said {
                            Text(said.text.count > 14 ? said.text.prefix(13) + "\u{2026}" : said.text[...]).font(.system(size: WatchLook.small, weight: .semibold)).lineLimit(1).fixedSize()
                                .foregroundStyle(.black)
                                .padding(.horizontal, WatchLook.small * 0.75).padding(.vertical, WatchLook.small * 0.3)
                                .background { SpeechShape().fill(.white) }
                                .padding(.bottom, WatchLook.small * 0.3)
                                .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
                                .id(said.id)
                                .transition(ContinuousMotion.reduced ? .opacity : .scale(scale: 0.4, anchor: .bottom).combined(with: .opacity))
                        }
                    }
                    .frame(width: 0, height: 0, alignment: .bottom)
                    .offset(y: -size * 0.12)
                }
                .overlay { WavesOver(id: person.id, size: size) }
            Text(person.id == together.you ? L10n.text("You") : WatchTogether.name(person))
                .font(.system(size: WatchLook.name, weight: .medium)).lineLimit(1)
                .foregroundStyle(.white.opacity(person.isAway ? 0.45 : 0.86))
                .frame(width: size * 1.22)
        }
        .contentShape(Rectangle())
    }
}

/// A capsule with a small tail at its foot, pointing at who speaks.
private struct SpeechShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: rect.height / 2, style: .continuous)
        let tail = rect.height * 0.24
        path.move(to: CGPoint(x: rect.midX - tail, y: rect.maxY - 0.5))
        path.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.maxY + tail), control: CGPoint(x: rect.midX - tail * 0.2, y: rect.maxY + tail * 0.2))
        path.addQuadCurve(to: CGPoint(x: rect.midX + tail, y: rect.maxY - 0.5), control: CGPoint(x: rect.midX + tail * 0.2, y: rect.maxY + tail * 0.2))
        path.closeSubpath()
        return path
    }
}

/// Anyone may stop reading someone. Only the host can mute them for the room.
struct WatchPersonMenu: View {
    let person: WatchPerson
    var inPlayer = false
    @State private var together = WatchTogether.shared
    var body: some View {
        Text("\(WatchTogether.name(person)) · \(WatchFace.words(person.status))")
        let hidden = together.muted.contains(person.id)
        Button(hidden ? L10n.text("Show Messages") : L10n.text("Hide Messages"), menuIcon: hidden ? "eye" : "eye.slash") { together.mute(person, !hidden) }
        if together.isHost {
            if together.room?.canMute == true {
                let muted = person.muted == true
                Button(muted ? L10n.text("Allow Messages in Room") : L10n.text("Mute in Room"), menuIcon: muted ? "text.bubble" : "mic.slash") {
                    together.muteInRoom(person, !muted)
                }
            }
            if together.lends(to: person) {
                Button(L10n.text("Stop Lending My Source"), menuIcon: "minus.circle") { together.takeBack(from: person) }
            } else if together.canLend {
                Button(L10n.text("Lend My Source\u{2026}"), menuIcon: "square.and.arrow.up") { together.asksToLend = .init(person: person, inPlayer: inPlayer) }
            }
            Button(L10n.text("Make Host"), menuIcon: "crown") { together.makeHost(person) }
            Button(L10n.text("Remove from Room"), menuIcon: "person.badge.minus", role: .destructive) { together.remove(person) }
        }
    }
}

extension View {
    /// Asks the host before their source goes to someone, with what it can cost. The player lies over the lobby, so each asks
    /// only what was chosen in it.
    @MainActor func asksToLend(inPlayer: Bool) -> some View {
        let together = WatchTogether.shared, asked = together.asksToLend.flatMap { $0.inPlayer == inPlayer ? $0.person : nil }
        return alert(L10n.text("Lend your source to %@?", asked.map(WatchTogether.name) ?? ""),
                     isPresented: Binding(get: { asked != nil }, set: { if !$0, asked != nil { together.asksToLend = nil } }), presenting: asked) { person in
            Button(L10n.text("Lend")) { together.lend(to: person) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L10n.text("If this source uses an account, that account can be banned: it will be used from several IP addresses at once. They also get the subscription's address, with any key in it. Lend it only to people you trust. It ends when you stop it or leave the room."))
        }
    }
}

private struct FreeSeat: View {
    let size: CGFloat
    /// The one with the plus.
    let first: Bool
    let invite: () -> Void
    var body: some View {
        let seat = VStack(spacing: size * 0.15) {
            Circle().strokeBorder(.white.opacity(first ? 0.42 : 0.2), style: StrokeStyle(lineWidth: max(1.2, size * 0.025), dash: [size * 0.09, size * 0.075]))
                .background { Circle().fill(.white.opacity(first ? 0.07 : 0.03)) }
                .overlay { if first { Image(systemName: "plus").font(.system(size: size * 0.32, weight: .medium)).foregroundStyle(.white.opacity(0.8)) } }
                .frame(width: size, height: size)
            Text(first ? L10n.text("Invite") : " ").font(.system(size: WatchLook.name, weight: .medium)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                .frame(width: size * 1.22)
        }
        #if os(tvOS)
        seat.accessibilityHidden(true)
        #else
        if first {
            Button(action: invite) { seat.contentShape(Rectangle()) }.buttonStyle(PressedPop()).accessibilityLabel(L10n.text("Copy Link"))
        } else {
            seat.accessibilityHidden(true)
        }
        #endif
    }
}

/// One ring spreading from a seat as someone sits down.
private struct ArrivalRing: View {
    let size: CGFloat
    @State private var spread = false
    var body: some View {
        Circle().stroke(.white.opacity(spread ? 0 : 0.9), lineWidth: spread ? 1 : size * 0.09)
            .scaleEffect(spread ? 2.1 : 0.9)
            .onAppear { if !ContinuousMotion.reduced { withAnimation(.easeOut(duration: 1.1)) { spread = true } } else { spread = true } }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// MARK: Waves

/// The reactions someone sent, rising from their face.
private struct WavesOver: View {
    let id: String
    let size: CGFloat
    @State private var together = WatchTogether.shared
    var body: some View {
        ZStack {
            ForEach(together.waves.filter { $0.by == id }) { WaveRising(wave: $0, size: size * 0.62, height: size * 1.9) }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct WaveRising: View {
    let wave: WatchTogether.Wave
    let size: CGFloat
    let height: CGFloat
    /// Who sent it, where the wave doesn't rise from their own seat.
    var from: WatchPerson? = nil
    @State private var popped = false
    @State private var risen = false
    @State private var gone = false
    var body: some View {
        Text(wave.reaction.emoji).font(.system(size: size))
            .overlay(alignment: .bottomTrailing) { if let from { WatchFace(person: from, size: size * 0.52, badge: false).offset(x: size * 0.14, y: size * 0.1) } }
            .scaleEffect(popped ? 1 : 0.2)
            .rotationEffect(.degrees(risen ? wave.lean * 16 : -wave.lean * 10))
            .offset(x: risen ? wave.lean * size * 0.7 : 0, y: risen ? -height : 0)
            .opacity(gone ? 0 : 1)
            .onAppear {
                guard !ContinuousMotion.reduced else {
                    popped = true
                    withAnimation(.easeIn(duration: 0.4).delay(1.4)) { gone = true }
                    return
                }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { popped = true }
                withAnimation(.timingCurve(0.2, 0.7, 0.4, 1, duration: 2.1)) { risen = true }
                withAnimation(.easeIn(duration: 0.7).delay(1.3)) { gone = true }
            }
    }
}

/// A control that gives a little under the finger.
struct PressedPop: ButtonStyle {
    var scale: CGFloat = 0.9
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

/// The six reactions, one tap each.
struct WatchReactions: View {
    @State private var together = WatchTogether.shared
    #if os(iOS)
    @State private var taps = 0
    #endif
    var body: some View {
        HStack(spacing: 0) {
            ForEach(WatchReaction.allCases, id: \.self) { reaction in
                Button {
                    together.react(reaction)
                    #if os(iOS)
                    taps += 1
                    #endif
                } label: {
                    #if os(tvOS)
                    Text(reaction.emoji).font(.system(size: 34)).frame(width: 60, height: 60)
                    #else
                    Text(reaction.emoji).font(.system(size: 23)).frame(maxWidth: .infinity).frame(height: 42).contentShape(Rectangle())
                    #endif
                }
                #if os(tvOS)
                .buttonStyle(AudienceTVFocusStyle(corner: 30, inset: 0, scale: 1.15))
                #else
                .buttonStyle(PressedPop(scale: 0.72))
                #endif
                .accessibilityLabel(Self.name(reaction))
                .accessibilityIdentifier("watch.react.\(reaction.rawValue)")
            }
        }
        .disabled(together.isMuted)
        .opacity(together.isMuted ? 0.35 : 1)
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
        #endif
    }
    static func name(_ reaction: WatchReaction) -> String {
        switch reaction {
        case .heart: L10n.text("Love")
        case .laugh: L10n.text("Laugh")
        case .wow: L10n.text("Wow")
        case .cry: L10n.text("Cry")
        case .clap: L10n.text("Clap")
        case .fire: L10n.text("Fire")
        }
    }
}

// MARK: The conversation

/// What was said, the newest at the bottom.
struct WatchLines: View {
    @State private var together = WatchTogether.shared

    /// The same person again within two minutes: their face and name are above already.
    private func continues(_ index: Int) -> Bool {
        guard index > 0, case .message(let now) = together.lines[index], case .message(let before) = together.lines[index - 1] else { return false }
        return now.by == before.by && now.at - before.at < 120_000
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if together.lines.isEmpty, !together.isMuted {
                    Text(L10n.text("Say hi while everyone gets ready."))
                        .font(.system(size: WatchLook.small)).foregroundStyle(.white.opacity(0.55))
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                }
                ForEach(Array(together.lines.enumerated()), id: \.element.id) { index, line in
                    switch line {
                    case .note(_, let text):
                        Text(text).font(.system(size: WatchLook.small, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                            .frame(maxWidth: .infinity).padding(.vertical, 7).transition(.opacity)
                    case .message(let message):
                        WatchBubble(message: message, mine: message.by == together.you, continues: continues(index))
                            .transition(ContinuousMotion.reduced ? .opacity : .scale(scale: 0.85, anchor: message.by == together.you ? .bottomTrailing : .bottomLeading).combined(with: .opacity))
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .defaultScrollAnchor(.bottom)
        .scrollIndicators(.hidden)
        .contentShape(Rectangle())
        .putsKeyboardAway()
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 18)
                Color.black
            }
        }
        .modifier(StaysAtNewest(newest: together.lines.last?.id))
    }
}

/// A new line brings the conversation down to it.
private struct StaysAtNewest: ViewModifier {
    let newest: String?
    func body(content: Content) -> some View {
        ScrollViewReader { reader in
            content.onChange(of: newest) { _, id in if let id { withAnimation(ContinuousMotion.rows) { reader.scrollTo(id, anchor: .bottom) } } }
        }
    }
}

private struct WatchBubble: View {
    let message: WatchMessage
    let mine: Bool
    let continues: Bool
    private var face: CGFloat { WatchLook.words * 1.75 }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if mine { Spacer(minLength: 44) } else {
                Group {
                    if continues { Color.clear } else {
                        AccountAvatar(name: WatchTogether.name(message.name), url: message.avatar, size: face, initialFont: .system(size: face * 0.42, weight: .semibold, design: .rounded),
                                      foreground: .white, background: AudienceAvatar.gradient(WatchTogether.name(message.name)))
                    }
                }
                .frame(width: face, height: continues ? 1 : face)
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if !mine, !continues { Text(WatchTogether.name(message.name)).font(.system(size: WatchLook.name, weight: .semibold)).foregroundStyle(.white.opacity(0.6)) }
                Text(message.text)
                    .font(.system(size: WatchLook.words)).foregroundStyle(mine ? .black : .white)
                    .padding(.horizontal, WatchLook.words * 0.8).padding(.vertical, WatchLook.words * 0.48)
                    .background(mine ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.14)), in: RoundedRectangle(cornerRadius: WatchLook.words * 1.1, style: .continuous))
                    #if !os(tvOS)
                    .textSelection(.enabled)
                    #endif
            }
            if !mine { Spacer(minLength: 44) }
        }
        .padding(.top, continues ? 3 : 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(WatchTogether.name(message.name)): \(message.text)")
        .accessibilityIdentifier("watch.message")
    }
}

extension View {
    /// A tap beside the message field puts the keyboard away, and what it covered (Play) comes back.
    @ViewBuilder func putsKeyboardAway() -> some View {
        #if os(iOS)
        onTapGesture { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        #else
        self
        #endif
    }
}

/// The line to write on.
struct WatchComposer: View {
    var focuses = false
    @State private var together = WatchTogether.shared
    @State private var text = ""
    @FocusState private var writing: Bool
    private var ready: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        guard ready else { return }
        together.send(text)
        text = ""
        #if !os(tvOS)
        // The next line follows at once.
        writing = true
        #endif
    }

    var body: some View {
        if together.isMuted {
            Text(L10n.text("The host muted you."))
                .font(.system(size: WatchLook.small)).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
        } else {
            field
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            TextField(L10n.text("Say something\u{2026}"), text: $text, prompt: Text(L10n.text("Say something\u{2026}")).foregroundStyle(.white.opacity(0.55)))
                .font(.system(size: WatchLook.words))
                .focused($writing)
                .onSubmit(send)
                .submitLabel(.send)
                .onChange(of: text) { _, value in if value.count > WatchRoom.textLimit { text = String(value.prefix(WatchRoom.textLimit)) } }
                #if !os(tvOS)
                .textFieldStyle(.plain)
                .foregroundStyle(.white)
                .padding(.leading, 16).padding(.vertical, 11)
                #endif
                .accessibilityIdentifier("watch.compose")
            #if !os(tvOS)
            if ready {
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 32, height: 32).background(.white, in: Circle()).contentShape(Circle())
                }
                .buttonStyle(PressedPop()).padding(.trailing, 6)
                .accessibilityLabel(L10n.text("Send")).accessibilityIdentifier("watch.send")
                .transition(WatchLook.arrive)
            }
            #endif
        }
        #if !os(tvOS)
        .frame(minHeight: 44)
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        #endif
        .animation(WatchLook.pop, value: ready)
        .onAppear { if focuses { writing = true } }
    }
}
