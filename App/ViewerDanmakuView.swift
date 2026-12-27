import SwiftUI
import TVCore

/// The comments Yingxia's viewers sent to the video playing, and sending one (`ViewerDanmaku`). They join whatever other
/// danmaku the video has. Nothing of it shows until the server says it is open.
@MainActor @Observable final class ViewerDanmakuModel {
    /// The server takes comments for this video.
    private(set) var available = false
    private(set) var rendered: [Danmaku] = []
    private(set) var revision = 0
    private(set) var sending = false
    @ObservationIgnored private var comments: [ViewerDanmaku.Comment] = []
    @ObservationIgnored private var mine: Set<String> = []
    @ObservationIgnored private var context: PlaybackHistoryContext?
    @ObservationIgnored private var matchKey: String?
    @ObservationIgnored private var video: ViewerDanmaku.Video?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var asked = false
    @ObservationIgnored private var generation = 0

    init() {
        // Danmaku or the switch in Settings turned on or off while a video plays.
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: UserDefaults.didChangeNotification, object: nil)
    }
    @objc nonisolated private func settingsChanged() { Task { @MainActor [weak self] in self?.follow() } }

    private var wanted: Bool { ViewerDanmaku.enabled && UserDefaults.standard.object(forKey: DanmakuPreference.key) as? Bool ?? true }

    /// A video starts; nil for a live room, whose comments are the room's.
    func start(_ context: PlaybackHistoryContext?, matchKey: String?) {
        stop()
        self.context = context; self.matchKey = matchKey
        follow()
    }

    func stop() {
        generation += 1
        task?.cancel(); task = nil; context = nil; matchKey = nil; video = nil; asked = false; available = false; comments = []; mine = []
        redraw()
    }

    private func follow() {
        guard wanted else { if !rendered.isEmpty { redraw() }; return }
        if asked { if rendered.isEmpty, !comments.isEmpty { redraw() }; return }
        guard let context else { return }
        asked = true
        let matchKey = matchKey, active = generation
        task = Task { [weak self] in
            // The picture first: the comments of a video opened and left at once aren't asked for.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let video = await ViewerDanmaku.Video.lookUp(context, matchKey: matchKey), !Task.isCancelled else { return }
            guard ViewerDanmaku.mayAsk() else { return }
            let answer: [ViewerDanmaku.Comment]?
            do { answer = try await ViewerDanmaku.comments(for: video) } catch { return }
            ViewerDanmaku.answered(open: answer != nil)
            guard let found = answer, let self, self.generation == active, !Task.isCancelled else { return }
            self.video = video; self.comments = found; self.available = true
            self.redraw()
        }
    }

    private func redraw() {
        let next = wanted ? ViewerDanmaku.rendered(comments, mine: mine, hidden: ViewerDanmaku.hiddenPeople) : []
        guard next != rendered else { return }
        rendered = next; revision += 1
    }

    /// Sends `text` at the moment the video is at; it crosses the picture once the server has it.
    func send(_ text: String, color: UInt32, position: () -> Double) async throws {
        guard let video, !sending else { return }
        sending = true
        defer { sending = false }
        let active = generation
        let time = position()
        let sent = try await AccountStore.shared.sendDanmaku(text, at: time.isFinite ? time : 0, color: color, to: video)
        guard generation == active else { return }
        // The video played on meanwhile, and a comment whose moment has passed isn't drawn: here it shows from now.
        let now = position(), behind = now + 0.4 - sent.at
        mine.insert(sent.id)
        comments.append(.init(id: sent.id, at: behind > 0 && behind < 30 ? now + 0.4 : sent.at, text: sent.text, color: sent.color, by: sent.by))
        redraw()
    }

    func delete(_ viewer: Danmaku.Viewer) async throws {
        try await AccountStore.shared.deleteDanmaku(viewer.id)
        comments.removeAll { $0.id == viewer.id }
        redraw()
    }

    /// Reported ones go from this device at once.
    func report(_ viewer: Danmaku.Viewer) async throws {
        try await AccountStore.shared.reportDanmaku(viewer.id)
        comments.removeAll { $0.id == viewer.id }
        redraw()
    }

    func hidePerson(_ viewer: Danmaku.Viewer) {
        ViewerDanmaku.hiddenPeople.insert(viewer.by)
        redraw()
    }
}

/// What can be done with a comment in the Danmaku List. One another viewer sent can be reported, or its sender hidden.
struct ViewerDanmakuActions: View {
    let comment: Danmaku
    let model: ViewerDanmakuModel
    /// What came of it, for the list to say.
    let tell: (String) -> Void

    var body: some View {
        if let viewer = comment.viewer {
            if viewer.mine {
                Button(role: .destructive) { run(nil) { try await model.delete(viewer) } } label: { Label(L10n.text("Delete Comment"), menuIcon: "trash") }
            } else {
                Button {
                    guard AccountStore.shared.signedIn else { return tell(L10n.text("Sign in to your Yingxia account in Settings to report comments.")) }
                    run(L10n.text("Reported. Thanks, we'll take a look.")) { try await model.report(viewer) }
                } label: { Label(L10n.text("Report Comment"), menuIcon: "flag") }
                Button { withAnimation(ContinuousMotion.rows) { model.hidePerson(viewer) } } label: { Label(L10n.text("Hide This Person's Comments"), menuIcon: "eye.slash") }
            }
        }
    }

    private func run(_ done: String?, _ work: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await work(); if let done { tell(done) } }
            catch { tell(error.localizedDescription) }
        }
    }
}

/// The player's way to sending a comment, shown while the server takes them. A view of its own, so an answer coming in
/// redraws only the row.
struct SendDanmakuButton: View {
    let model: ViewerDanmakuModel
    let action: () -> Void
    var body: some View {
        if model.available {
            Button(action: action) { Label(L10n.text("Send Danmaku…"), menuIcon: "paperplane") }
                .accessibilityIdentifier("player.sendDanmaku")
        }
    }
}

/// Writing a comment over the playing video: a slim bar above the keyboard on iPhone and iPad, a small sheet on the Mac, a
/// strip in the player's panel on Apple TV.
struct DanmakuComposer: View {
    let model: ViewerDanmakuModel
    /// Where the video is now, asked as the comment goes.
    let position: () -> Double
    var close: () -> Void = {}
    @State private var accounts = AccountStore.shared
    @State private var text = ""
    @State private var failure: String?
    @State private var sent = false
    @AppStorage(ViewerDanmaku.colorKey) private var storedColor = 0xFFFFFF
    @FocusState private var writing: Bool

    private var color: UInt32 { UInt32(exactly: storedColor) ?? 0xFFFFFF }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool { !trimmed.isEmpty && trimmed.count <= ViewerDanmaku.textLimit && !model.sending }
    private var note: String { failure ?? (sent ? L10n.text("Sent") : L10n.text("Everyone watching this sees it. No links or ads, please.")) }

    var body: some View {
        #if os(tvOS)
        tvStrip
        #elseif os(macOS)
        bar.padding(20).frame(width: 460).background(Color(white: 0.11)).preferredColorScheme(.dark)
            .onExitCommand(perform: close)
        #else
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.001).ignoresSafeArea().contentShape(Rectangle()).onTapGesture(perform: close)
                .accessibilityLabel(L10n.text("Close")).accessibilityAddTraits(.isButton)
            bar
                .padding(14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .frame(maxWidth: 640)
                .padding(.horizontal, 12).padding(.bottom, 10)
        }
        .presentationBackground(.clear)
        .preferredColorScheme(.dark)
        #endif
    }

    private func send() {
        guard ready else { return }
        let words = trimmed
        failure = nil; sent = false
        Task { @MainActor in
            do {
                try await model.send(words, color: color, position: position)
                text = ""
                #if os(tvOS)
                sent = true
                #else
                close()
                #endif
            } catch { failure = error.localizedDescription }
        }
    }

    private static func paint(_ color: UInt32) -> Color {
        Color(red: Double(color >> 16 & 0xFF) / 255, green: Double(color >> 8 & 0xFF) / 255, blue: Double(color & 0xFF) / 255)
    }
    private static func name(_ color: UInt32) -> String {
        switch color {
        case 0xFE0302: L10n.text("Red")
        case 0xFF7204: L10n.text("Orange")
        case 0xFFD302: L10n.text("Yellow")
        case 0x00CD00: L10n.text("Green")
        case 0x89D5FF: L10n.text("Blue")
        case 0xCC0273: L10n.text("Pink")
        default: L10n.text("White")
        }
    }

    #if os(tvOS)
    private var tvStrip: some View {
        VStack(alignment: .leading, spacing: 14) {
            if accounts.signedIn {
                HStack(spacing: 20) {
                    TextField(L10n.text("Write a comment"), text: $text).onSubmit(send).font(.system(size: 28)).frame(width: 760)
                        .foregroundStyle(Self.paint(color)).accessibilityIdentifier("danmaku.compose")
                    Button { let all = ViewerDanmaku.colors; storedColor = Int(all[((all.firstIndex(of: color) ?? 0) + 1) % all.count]) } label: {
                        HStack(spacing: 14) {
                            Circle().fill(Self.paint(color)).overlay(Circle().strokeBorder(.black.opacity(0.25))).frame(width: 26, height: 26)
                            Text(Self.name(color))
                        }
                    }
                    .buttonStyle(TVEpisodePlateStyle(selected: false, capsule: true)).fixedSize()
                    .accessibilityLabel(L10n.text("Color")).accessibilityValue(Self.name(color))
                    Button(action: send) { Text(L10n.text("Send")) }
                        .buttonStyle(TVEpisodePlateStyle(selected: false, capsule: true)).fixedSize().disabled(!ready)
                        .accessibilityIdentifier("danmaku.compose.send")
                    Spacer(minLength: 0)
                }
                .frame(height: 80)
                Text(note).font(.system(size: 23)).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
            } else {
                // Something the remote can rest on, or the tab couldn't be reached.
                Button(action: {}) { Text(L10n.text("Sign in to your Yingxia account in Settings to send danmaku.")) }
                    .buttonStyle(TVEpisodePlateStyle(selected: false, capsule: true)).fixedSize()
            }
        }
        .padding(.horizontal, 40).padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        .tvPlayerStrip()
        .task { await accounts.refresh() }
    }
    #else
    private var bar: some View {
        VStack(alignment: .leading, spacing: 12) {
            if accounts.signedIn {
                HStack(spacing: 10) {
                    TextField(L10n.text("Write a comment"), text: $text)
                        .textFieldStyle(.plain).focused($writing).onSubmit(send)
                        .foregroundStyle(Self.paint(color))
                        #if os(iOS)
                        .submitLabel(.send)
                        #endif
                        .accessibilityIdentifier("danmaku.compose")
                    // Only near the end, where it matters.
                    if trimmed.count > ViewerDanmaku.textLimit - 15 {
                        Text((ViewerDanmaku.textLimit - trimmed.count).formatted()).font(.footnote.monospacedDigit())
                            .foregroundStyle(trimmed.count > ViewerDanmaku.textLimit ? AnyShapeStyle(.red) : AnyShapeStyle(.white.opacity(0.6)))
                    }
                    Button(action: send) {
                        ZStack {
                            MenuIcon.image("paperplane").opacity(model.sending ? 0 : 1)
                            if model.sending { ProgressView().appControlSize(.small).tint(.black) }
                        }
                        .foregroundStyle(.black).frame(width: 34, height: 34)
                        .background(ready || model.sending ? Color.white : .white.opacity(0.35), in: Circle())
                    }
                    .buttonStyle(.plain).disabled(!ready)
                    .accessibilityLabel(L10n.text("Send")).accessibilityIdentifier("danmaku.compose.send")
                }
                .padding(.leading, 16).padding(.trailing, 5).frame(height: 44)
                .background(.white.opacity(0.12), in: Capsule())
                HStack(spacing: 4) {
                    ForEach(ViewerDanmaku.colors, id: \.self) { choice in
                        Button { storedColor = Int(choice) } label: {
                            Circle().fill(Self.paint(choice)).frame(width: 20, height: 20)
                                .padding(4)
                                .overlay(Circle().strokeBorder(.white, lineWidth: 2).opacity(choice == color ? 1 : 0))
                                .frame(width: 36, height: 32).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Self.name(choice)).accessibilityAddTraits(choice == color ? .isSelected : [])
                    }
                }
                Text(note).font(.caption).foregroundStyle(failure == nil ? AnyShapeStyle(.white.opacity(0.6)) : AnyShapeStyle(Color.orange))
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 6)
            } else {
                HStack {
                    Text(L10n.text("Sign in to your Yingxia account in Settings to send danmaku.")).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Button(action: close) {
                        Text(L10n.text("OK")).fontWeight(.semibold).foregroundStyle(.black).padding(.horizontal, 16).frame(height: 34)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .foregroundStyle(.white)
        .animation(ContinuousMotion.settle, value: note)
        .onChange(of: text) { _, _ in if failure != nil { failure = nil } }
        .onAppear { writing = true }
        .onChange(of: accounts.signedIn) { _, signedIn in if signedIn { writing = true } }
        .task { await accounts.refresh() }
        #if DEBUG
        // `-qaDanmakuSend <text>`: written and sent by itself, for runs nobody taps.
        .task {
            guard let words = UserDefaults.standard.string(forKey: "qaDanmakuSend") else { return }
            text = words
            try? await Task.sleep(for: .seconds(4))
            send()
        }
        #endif
    }
    #endif
}
