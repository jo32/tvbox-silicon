import SwiftUI
import TVCore
#if os(macOS)
import AppKit
#endif

/// Subtitle & Sound Sync (#6030, #6819, #6620): one panel over the playing video, which keeps playing so every change
/// is seen and heard at once. It replaces the old Subtitle Delay menus and their ±0.1 s steps.
///
/// Subtitles: "pick the line you just heard" lists the lines around now; the one tapped as it is heard moves the
/// subtitles so it lands then, in one go. The ruler under it fine-tunes, a tenth at a time, either way. Sound: the same
/// ruler, where the engine can move the sound (`PlaybackSession.canSyncSound`). Changes stay with the show (`PlaybackSync`).
struct SyncPanel: View {
    let session: PlaybackSession
    let close: () -> Void
    @State private var kind: SyncKind
    #if os(tvOS)
    @FocusState private var focus: Focus?
    enum Focus: Hashable { case line, ruler(SyncKind) }
    #endif

    init(session: PlaybackSession, start: SyncKind? = nil, close: @escaping () -> Void) {
        self.session = session
        self.close = close
        let kinds = Self.kinds(session)
        _kind = State(initialValue: start.flatMap { kinds.contains($0) ? $0 : nil } ?? kinds.first ?? .subtitles)
    }

    /// Whether the panel has anything to move: subtitles showing, or a sound the engine can move.
    static func offered(_ session: PlaybackSession) -> Bool { !kinds(session).isEmpty }

    private static func kinds(_ session: PlaybackSession) -> [SyncKind] {
        guard !session.isLive else { return [] }
        return (session.syncSubtitles != .none ? [.subtitles] : []) + (session.canSyncSound ? [.sound] : [])
    }

    private var kinds: [SyncKind] { Self.kinds(session) }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            header
            #if os(tvOS)
            // Stacked on a TV: a segmented control there takes the left and right presses the ruler needs.
            ForEach(kinds) { section($0) }
            #else
            if kinds.count > 1 {
                Picker(L10n.text("Subtitle & Sound Sync"), selection: $kind) {
                    ForEach(kinds) { Text(Self.title($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("player.sync.kind")
            }
            if let shown = kinds.contains(kind) ? kind : kinds.first { section(shown) }
            #endif
            memory
        }
        .padding(Self.padding)
        .frame(maxWidth: Self.width)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        .environment(\.colorScheme, .dark)
        .onAppear { session.sync.panelOpen = true }
        .onDisappear { session.sync.panelOpen = false }
        // Subtitles turned off on an engine that can't move the sound: nothing is left to sync. A moment later, as
        // the track is briefly off while AVPlayer is set to hand lines over sooner (`SubtitleCues.revive`).
        .task(id: kinds.isEmpty) {
            guard kinds.isEmpty else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled, kinds.isEmpty { close() }
        }
        #if DEBUG
        .task { await qaPick() }
        #endif
        #if os(tvOS)
        .onExitCommand { close() }
        .defaultFocus($focus, session.syncSubtitles != .none ? .line : .ruler(.sound))
        #endif
        .accessibilityIdentifier("player.sync")
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(L10n.text("Subtitle & Sound Sync")).font(.headline)
            Spacer(minLength: 0)
            #if !os(tvOS)
            Button(action: close) {
                Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 30, height: 30)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(L10n.text("Done"))
            .accessibilityIdentifier("player.sync.close")
            #endif
        }
    }

    @ViewBuilder private func section(_ kind: SyncKind) -> some View {
        VStack(alignment: .leading, spacing: Self.spacing * 0.6) {
            if kind == .subtitles {
                SyncLinesList(session: session, rows: Self.rows) { line, anchor in
                    #if os(tvOS)
                    // The remote starts on the line up now.
                    if anchor { line.focused($focus, equals: .line) } else { line }
                    #else
                    line
                    #endif
                }
            }
            readout(kind)
            ruler(kind)
        }
    }

    private func readout(_ kind: SyncKind) -> some View {
        let value = offset(kind)
        let atStart = kind == .subtitles ? session.syncSubtitlesAtStart : session.sync.sound == 0
        return HStack(spacing: 10) {
            MenuIcon.image(kind == .subtitles ? "captions.bubble" : "speaker.wave.2").foregroundStyle(.secondary)
            Text(PlaybackSyncMath.readout(kind, value))
                .font(.callout.monospacedDigit().weight(.medium))
                .contentTransition(.numericText(value: value))
                .accessibilityIdentifier(kind == .subtitles ? "player.sync.subtitlesValue" : "player.sync.soundValue")
            Spacer(minLength: 0)
            if !atStart {
                Button {
                    if kind == .subtitles { session.resetSyncSubtitles() } else { session.sync.setSound(0, range: session.soundSyncRange, commit: true) }
                } label: {
                    Label(L10n.text("Reset"), menuIcon: "arrow.counterclockwise").font(.callout)
                }
                #if os(tvOS)
                .buttonStyle(.bordered)
                #else
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                #endif
                .accessibilityIdentifier(kind == .subtitles ? "player.sync.subtitlesReset" : "player.sync.soundReset")
            }
        }
    }

    private func ruler(_ kind: SyncKind) -> some View {
        let range = kind == .subtitles ? SubtitleDelay.range : session.soundSyncRange
        let view = SyncRulerView(value: offset(kind), range: range, label: Self.title(kind),
                                 readout: PlaybackSyncMath.readout(kind, offset(kind))) { value, commit in
            if kind == .subtitles { session.setSyncSubtitleOffset(value, commit: commit) }
            else { session.sync.setSound(value, range: range, commit: commit) }
        }
        .accessibilityIdentifier(kind == .subtitles ? "player.sync.subtitlesRuler" : "player.sync.soundRuler")
        #if os(tvOS)
        return view.focused($focus, equals: .ruler(kind))
        #else
        return view
        #endif
    }

    private func offset(_ kind: SyncKind) -> Double {
        kind == .subtitles ? session.syncSubtitleOffset : session.sync.sound
    }

    /// Where the changes go: the show's next episodes, or this one only.
    @ViewBuilder private var memory: some View {
        let sync = session.sync
        HStack(spacing: 10) {
            Text(memoryNote).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                .accessibilityIdentifier("player.sync.memory")
            Spacer(minLength: 0)
            if sync.scope != nil {
                Button(sync.remembersShow ? L10n.text("This Episode Only") : L10n.text("All Episodes")) {
                    sync.setRemembersShow(!sync.remembersShow)
                }
                .font(.footnote.weight(.semibold))
                #if os(tvOS)
                .buttonStyle(.bordered)
                #else
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                #endif
                .accessibilityIdentifier("player.sync.remember")
            }
        }
    }

    private var memoryNote: String {
        let sync = session.sync
        guard sync.scope != nil else { return L10n.text("Applies to this video only.") }
        guard sync.remembersShow else { return L10n.text("Applies to this episode only.") }
        return sync.showName.map { L10n.text("Applies to all episodes of %@.", $0) } ?? L10n.text("Applies to all episodes of this show.")
    }

    #if DEBUG
    /// QA without taps: `-qaSyncSound <seconds>` moves the sound; `-qaSyncPick <text> -qaSyncPickAt <seconds>` picks the
    /// line containing the text once the video reaches that time, as tapping it in the list then does.
    private func qaPick() async {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "qaSyncSound") != nil, kinds.contains(.sound) {
            kind = .sound
            session.sync.setSound(defaults.double(forKey: "qaSyncSound"), range: session.soundSyncRange, commit: true)
        }
        guard let text = defaults.string(forKey: "qaSyncPick") else { return }
        let at = defaults.double(forKey: "qaSyncPickAt")
        while session.syncNow() < at {
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { return }
        }
        let lines = session.syncLines(before: 60, after: 60)
        guard let line = lines.lines.first(where: { $0.text.contains(text) }) else {
            Diagnostics.shared.record(.warning, "sync", "qa pick: no line with \(text) among \(lines.lines.count)")
            return
        }
        session.syncSubtitles(to: line, scale: lines.scale)
    }

    /// `-qaSync <seconds>`: the panel opens that long after the player does (`-qaSyncKind sound` on the Sound tab).
    static var qaOpenAfter: Double { UserDefaults.standard.double(forKey: "qaSync") }
    static var qaKind: SyncKind? { UserDefaults.standard.string(forKey: "qaSyncKind") == "sound" ? .sound : nil }
    #endif

    static func title(_ kind: SyncKind) -> String {
        kind == .subtitles ? L10n.text("Subtitles") : L10n.text("Sound")
    }

    #if os(tvOS)
    static let spacing: CGFloat = 22, padding: CGFloat = 40, width: CGFloat = 1180, corner: CGFloat = 36, rows = 4
    #elseif os(macOS)
    static let spacing: CGFloat = 12, padding: CGFloat = 18, width: CGFloat = 460, corner: CGFloat = 20, rows = 5
    #else
    static let spacing: CGFloat = 10, padding: CGFloat = 14, width: CGFloat = 440, corner: CGFloat = 22, rows = 3
    #endif
}

/// The subtitle lines around now, the one up now marked: tap the one just heard (`PlaybackSession.syncSubtitles(to:)`).
/// Read four times a second while the video plays; nothing runs while it is paused.
struct SyncLinesList<Row: View>: View {
    let session: PlaybackSession
    let rows: Int
    /// Wraps each row, told whether it is the line up now (the TV's focus starts there).
    let wrap: (AnyView, Bool) -> Row
    @State private var picked: String?

    init(session: PlaybackSession, rows: Int, @ViewBuilder wrap: @escaping (AnyView, Bool) -> Row) {
        self.session = session; self.rows = rows; self.wrap = wrap
    }

    #if os(tvOS)
    private let rowHeight: CGFloat = 66
    #else
    private let rowHeight: CGFloat = 32
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("Pick the line you just heard.")).font(.footnote).foregroundStyle(.secondary)
            TimelineView(.animation(minimumInterval: 0.25, paused: session.paused)) { _ in
                list(session.syncLines())
            }
            .frame(height: rowHeight * CGFloat(rows))
        }
    }

    @ViewBuilder private func list(_ data: PlaybackSession.SyncLines) -> some View {
        if data.lines.isEmpty {
            Text(L10n.text("Lines show up here as the video plays. Use the ruler meanwhile."))
                .font(.callout).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        } else {
            let anchor = data.showing?.id ?? data.lines.last(where: { $0.start <= data.now })?.id ?? data.lines.first?.id
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(data.lines) { line in
                            wrap(AnyView(row(line, showing: line.id == data.showing?.id, scale: data.scale)), line.id == anchor).id(line.id)
                        }
                    }
                    #if os(tvOS)
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    #endif
                }
                .onChange(of: anchor, initial: true) { _, id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    private func row(_ line: SyncLine, showing: Bool, scale: Double) -> some View {
        Button {
            session.syncSubtitles(to: line, scale: scale)
            picked = line.id
        } label: {
            HStack(spacing: 8) {
                Text(line.text.replacingOccurrences(of: "\n", with: " "))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if picked == line.id { MenuIcon.image("checkmark").foregroundStyle(Color.accentColor) }
            }
            .font(showing ? .callout.weight(.semibold) : .callout)
            .foregroundStyle(showing ? .primary : .secondary)
            .padding(.horizontal, 10)
            .frame(minHeight: rowHeight - 4)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(showing ? 0.14 : 0)))
            .contentShape(Rectangle())
        }
        .glassRow()
        #if os(iOS)
        .sensoryFeedback(.success, trigger: picked) { _, new in new == line.id }
        #endif
        .accessibilityIdentifier("player.sync.line")
    }
}

/// The fine-tune ruler: ticks a tenth of a second apart under a fixed mark, dragged like the camera's zoom dial, with
/// a light tick each tenth and a firmer one at 0, where it holds on a little longer (`SyncRuler`). Arrow keys step it,
/// the Mac's scroll wheel and trackpad scroll it, the Siri Remote's swipes and presses step it on a TV, and VoiceOver
/// adjusts it. It draws only while it moves.
struct SyncRulerView: View {
    let value: Double
    let range: ClosedRange<Double>
    let label: String
    let readout: String
    /// A new value, and whether the viewer let go (`commit`).
    let set: (Double, Bool) -> Void
    @State private var dragStart: Double?
    /// The ruler's place while a finger or a flick moves it, between ticks; nil: at `value`'s tick.
    @State private var live: Double?
    @State private var fling: Task<Void, Never>?
    @FocusState private var focused: Bool
    #if os(macOS)
    @State private var monitor: Any?
    @State private var scroll: (start: Double, distance: Double)?
    @State private var scrollEnd: Task<Void, Never>?
    #endif

    #if os(tvOS)
    static let spacing: Double = 16, height: CGFloat = 86
    #elseif os(macOS)
    static let spacing: Double = 8, height: CGFloat = 42
    #else
    static let spacing: Double = 9, height: CGFloat = 46
    #endif
    private var ruler: SyncRuler { SyncRuler(spacing: Self.spacing, detent: Self.spacing * 1.6, range: range) }

    var body: some View {
        Canvas { context, size in draw(in: context, size: size) }
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                       .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .overlay {
                Capsule().fill(Color.accentColor).frame(width: 3, height: Self.height * 0.62)
                    .frame(maxHeight: .infinity, alignment: .top).padding(.top, Self.height * 0.04)
            }
            .contentShape(Rectangle())
            #if os(tvOS)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.white.opacity(focused ? 0.2 : 0.06)))
            .scaleEffect(focused ? 1.02 : 1)
            .animation(.easeOut(duration: 0.15), value: focused)
            .focusable()
            .focused($focused)
            .onMoveCommand { direction in
                switch direction {
                case .left: step(-1)
                case .right: step(1)
                default: break
                }
            }
            #else
            .gesture(drag)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.leftArrow) { step(-1); return .handled }
            .onKeyPress(.rightArrow) { step(1); return .handled }
            #endif
            #if os(iOS)
            .sensoryFeedback(trigger: value) { old, new in new == 0 && old != 0 ? .impact(weight: .medium) : .selection }
            #elseif os(macOS)
            .sensoryFeedback(trigger: value) { old, new in new == 0 && old != 0 ? .alignment : .levelChange }
            .onHover { $0 ? watchScrolling() : stopWatchingScrolling() }
            .onDisappear { stopWatchingScrolling() }
            #endif
            .onDisappear { fling?.cancel() }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(readout)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(1)
                case .decrement: step(-1)
                @unknown default: break
                }
            }
    }

    private func draw(in context: GraphicsContext, size: CGSize) {
        let middle = size.width / 2
        let origin = live ?? ruler.position(of: value)
        let low = max(ruler.value(at: origin - middle) - 0.3, range.lowerBound)
        let high = min(ruler.value(at: origin + middle) + 0.3, range.upperBound)
        let top = size.height * 0.06
        guard low <= high else { return }
        for tenth in Int((low * 10).rounded(.down))...Int((high * 10).rounded(.up)) {
            let seconds = Double(tenth) / 10
            let x = middle + ruler.position(of: seconds) - origin
            guard x > -2, x < size.width + 2 else { continue }
            let whole = tenth % 10 == 0, half = tenth % 5 == 0
            let length = size.height * (whole ? 0.46 : half ? 0.32 : 0.2)
            var tick = Path()
            tick.move(to: CGPoint(x: x, y: top))
            tick.addLine(to: CGPoint(x: x, y: top + length))
            let color: Color = tenth == 0 ? .white : .white.opacity(whole ? 0.8 : 0.45)
            context.stroke(tick, with: .color(color), style: StrokeStyle(lineWidth: tenth == 0 ? 2.5 : whole ? 1.6 : 1, lineCap: .round))
            if whole {
                context.draw(Text(PlaybackSyncMath.tickLabel(seconds)).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.75)),
                             at: CGPoint(x: x, y: size.height * 0.8))
            }
        }
    }

    private func step(_ steps: Int) {
        fling?.cancel(); live = nil
        let next = ruler.value(stepping: steps, from: value)
        guard next != value else { return }
        set(next, true)
    }

    #if !os(tvOS)
    private var drag: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { gesture in
                if dragStart == nil { fling?.cancel(); dragStart = value }
                let start = dragStart ?? value
                let position = clampedPosition(ruler.position(of: start) - gesture.translation.width)
                live = position
                let next = ruler.value(at: position)
                if next != value { set(next, false) }
            }
            .onEnded { gesture in
                let start = dragStart ?? value
                dragStart = nil
                let from = clampedPosition(ruler.position(of: start) - gesture.translation.width)
                let extra = max(-Self.spacing * 40, min(Self.spacing * 40, gesture.predictedEndTranslation.width - gesture.translation.width))
                guard abs(extra) > Self.spacing * 2 else {
                    live = nil
                    set(ruler.value(at: from), true)
                    return
                }
                flick(from: from, by: extra)
            }
    }

    /// The ruler coasting on after a flick, easing out over a third of a second at the display's rate.
    private func flick(from position: Double, by extra: Double) {
        let target = clampedPosition(position - extra)
        fling = Task { @MainActor in
            let frames = 20
            for frame in 1...frames {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }
                let t = Double(frame) / Double(frames)
                let now = position + (target - position) * (1 - pow(1 - t, 3))
                live = now
                let next = ruler.value(at: now)
                if next != value { set(next, false) }
            }
            live = nil
            set(ruler.value(at: target), true)
        }
    }
    #endif

    private func clampedPosition(_ position: Double) -> Double {
        min(max(position, ruler.position(of: range.lowerBound)), ruler.position(of: range.upperBound))
    }

    #if os(macOS)
    /// The trackpad and the scroll wheel scroll the ruler while the pointer is over it; the change settles a moment
    /// after the last scroll.
    private func watchScrolling() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let sideways = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
            let raw = sideways ? event.scrollingDeltaX : event.scrollingDeltaY
            // A wheel's notch is a tick; a trackpad's points move the ruler as a drag would.
            let distance = event.hasPreciseScrollingDeltas ? Double(raw) : raw == 0 ? 0 : Double(raw < 0 ? -1 : 1) * Self.spacing
            MainActor.assumeIsolated { scrolled(by: distance) }
            return nil
        }
    }

    private func stopWatchingScrolling() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func scrolled(by distance: Double) {
        guard distance != 0 else { return }
        fling?.cancel()
        var current = scroll ?? (start: value, distance: 0)
        current.distance += distance
        scroll = current
        let position = clampedPosition(ruler.position(of: current.start) - current.distance)
        live = position
        let next = ruler.value(at: position)
        if next != value { set(next, false) }
        scrollEnd?.cancel()
        scrollEnd = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            scroll = nil
            live = nil
            set(next, true)
        }
    }
    #endif
}

extension View {
    /// The Sync panel's place over the picture: at the top, clear of the subtitles at the bottom, which the viewer
    /// watches while syncing.
    func syncPanelPlacement(top: CGFloat) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, top)
            .padding(.horizontal, 12)
    }
}
