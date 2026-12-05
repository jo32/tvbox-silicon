#if os(macOS)
import SwiftUI
import TVCore

/// The Studio skin: light and soft, in black, greys and one red. A dial around the cover (drag it to move through the song) over
/// round Previous, Play and Next; beside it the time, large, the song as a waveform with a red NOW line, Shuffle and Repeat as two
/// cards with red switches, and the volume on a ruler. Laid out at one size and scaled to the window.
struct MusicStudioNowPlaying<Menu: View>: View {
    @Environment(Store.self) private var store
    let menu: Menu
    @State private var showsQueue = false

    private static var design: CGSize { CGSize(width: 1020, height: 620) }

    var body: some View {
        let music = store.music
        GeometryReader { proxy in
            let scale = min(1.25, (proxy.size.width - 80) / Self.design.width, (proxy.size.height - 120) / Self.design.height)
            HStack(alignment: .center, spacing: 64) {
                VStack(spacing: 34) {
                    StudioTurntable(side: 420)
                    transport(music)
                }
                .frame(width: 420)
                info(music).frame(width: 520)
            }
            .frame(width: Self.design.width, height: Self.design.height)
            .scaleEffect(max(0.6, scale))
            .frame(width: proxy.size.width, height: proxy.size.height)
            .offset(y: 16)
        }
        .foregroundStyle(Studio.ink)
        .tint(Studio.red)
        .background { backdrop }
    }

    private var backdrop: some View {
        ZStack {
            Studio.ground
            RadialGradient(colors: [.white.opacity(0.85), .white.opacity(0)], center: .init(x: 0.3, y: 0.15), startRadius: 0, endRadius: 900)
            RadialGradient(colors: [Color(red: 0.86, green: 0.86, blue: 0.92).opacity(0.7), .clear], center: .init(x: 0.85, y: 0.95), startRadius: 0, endRadius: 700)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    // MARK: The right column

    private func info(_ music: MusicPlaybackSession) -> some View {
        let upcoming = MusicSkinParts.upcoming(music)
        let elapsed = music.seekingTo ?? music.position
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(music.track?.title ?? "").font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    Text(MusicMacNowPlaying.byline(music.track)).font(.system(size: 13)).foregroundStyle(Studio.grey).lineLimit(1)
                }
                Spacer(minLength: 16)
                Button { showsQueue.toggle() } label: {
                    Image(systemName: "list.bullet").font(.system(size: 14, weight: .semibold))
                        .frame(width: 36, height: 36).background { StudioKnob(diameter: 36) }.contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("Up Next"))
                .accessibilityLabel(L10n.text("Up Next"))
                .popover(isPresented: $showsQueue, arrowEdge: .bottom) { StudioQueue().environment(store) }
                menu.frame(width: 36, height: 36).background { StudioKnob(diameter: 36) }
            }
            StudioTime(seconds: elapsed)
                .padding(.top, 10)
            Group {
                if let failure = music.failure {
                    Text(failure).foregroundStyle(Studio.red)
                } else if music.phase == .resolving {
                    Text(L10n.text("Finding the best channel…"))
                } else if let total = music.duration, total > 0 {
                    Text(L10n.text(upcoming.isEmpty ? "Ends in %@" : "Next song in %@", MusicTime.text(max(0, total - elapsed))))
                } else {
                    Text(" ")
                }
            }
            .font(.system(size: 14, weight: .medium)).monospacedDigit().foregroundStyle(Studio.grey).lineLimit(1)
            StudioWaveform().padding(.top, 18)
            HStack(spacing: 12) {
                modeCard(symbol: "shuffle", title: L10n.text("Shuffle"), on: music.shuffled,
                         big: upcoming.first?.element.title ?? L10n.text("Nothing Up Next"),
                         foot: upcoming.first.map { [$0.element.artistLine, $0.element.duration.map(MusicTime.text)].compactMap { $0 }.joined(separator: " · ") } ?? "",
                         enabled: (music.queue?.tracks.count ?? 0) > 1, open: { showsQueue = true }) { music.toggleShuffle() }
                modeCard(symbol: music.activeRepeat.symbol, title: L10n.text("Repeat"), on: music.activeRepeat != .off,
                         big: music.activeRepeat.label, foot: L10n.text("%lld songs", music.queue?.tracks.count ?? 0),
                         enabled: music.offersRepeat) { music.cycleRepeat() }
            }
            .padding(.top, 12)
            StudioVolume().padding(.top, 12)
        }
    }

    /// A card like an alarm's: a pill naming the mode and its red switch, then what it means now.
    private func modeCard(symbol: String, title: String, on: Bool, big: String, foot: String, enabled: Bool,
                          open: (() -> Void)? = nil, toggle: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(title, systemImage: symbol)
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Color(white: 0.4))
                    .padding(.horizontal, 9).frame(height: 24)
                    .background { Capsule().fill(Color(white: 0.95)).overlay { Capsule().strokeBorder(Color(white: 0.82), lineWidth: 0.5) } }
                Spacer()
                StudioSwitch(on: on, action: toggle).disabled(!enabled).accessibilityLabel(title)
            }
            let words = VStack(alignment: .leading, spacing: 0) {
                Text(big).font(.system(size: 24, weight: .semibold)).tracking(-0.6).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.top, 14)
                Label(foot, systemImage: "music.note").font(.system(size: 12)).foregroundStyle(Studio.grey).lineLimit(1)
                    .padding(.top, 4)
            }
            // The next song's card opens Up Next.
            if let open {
                Button(action: open) { words.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .help(L10n.text("Up Next"))
            } else {
                words
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { StudioCard(radius: 22) }
    }

    // MARK: Under the dial

    private func transport(_ music: MusicPlaybackSession) -> some View {
        HStack(spacing: 10) {
            StudioRoundButton(symbol: "backward.fill", label: "Previous") { music.previous() }
            MusicSkinPlayButton(diameter: 64, fill: Studio.ink, ink: .white)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 5)
            StudioRoundButton(symbol: "forward.fill", label: "Next") { music.next() }.disabled(!music.canAdvance)
        }
        .padding(8)
        .background { Capsule().fill(Color(white: 0.97)).shadow(color: .black.opacity(0.08), radius: 14, y: 8).shadow(color: .white, radius: 6, x: -3, y: -3) }
    }
}

/// The Studio skin's colours.
private enum Studio {
    static var red: Color { Color(red: 0.93, green: 0.2, blue: 0.2) }
    static var ink: Color { Color(white: 0.07) }
    static var grey: Color { Color(white: 0.55) }
    static var ground: Color { Color(red: 0.925, green: 0.925, blue: 0.94) }
}

/// The time large, minutes in black and the seconds in grey, as a clock face shows the hour and minutes.
private struct StudioTime: View {
    let seconds: Double
    var body: some View {
        let total = Int(max(0, seconds.isFinite ? seconds : 0).rounded(.down))
        (Text("\(total / 60)").foregroundStyle(Studio.ink)
            + Text(String(format: ":%02d", total % 60)).foregroundStyle(Color(white: 0.6)))
            .font(.system(size: 112, weight: .semibold)).monospacedDigit().tracking(-5)
            .lineLimit(1)
            .contentTransition(.numericText())
            .accessibilityLabel(MusicTime.text(seconds))
    }
}

/// A raised white card.
private struct StudioCard: View {
    let radius: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(LinearGradient(colors: [Color(white: 0.995), Color(white: 0.965)], startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(0.07), radius: 16, y: 8)
            .shadow(color: .white.opacity(0.9), radius: 4, x: -2, y: -2)
    }
}

/// A raised round knob.
private struct StudioKnob: View {
    let diameter: CGFloat
    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(white: 1), Color(white: 0.93)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: diameter, height: diameter)
            .shadow(color: .black.opacity(0.12), radius: 6, x: 2, y: 4)
            .shadow(color: .white, radius: 4, x: -2, y: -2)
    }
}

private struct StudioRoundButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Studio.ink)
                .opacity(enabled ? (hovering ? 1 : 0.8) : 0.3)
                .frame(width: 54, height: 54)
                .background { StudioKnob(diameter: 54) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(L10n.text(label))
        .accessibilityLabel(L10n.text(label))
    }
}

/// A red switch, as on an alarm.
private struct StudioSwitch: View {
    let on: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Capsule()
                .fill(on ? Studio.red : Color(white: 0.84))
                .frame(width: 44, height: 26)
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle().fill(.white).padding(3).shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                }
                .opacity(enabled ? 1 : 0.4)
                .animation(.spring(response: 0.3, dampingFraction: 0.75), value: on)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The song's sound as it plays, as a recorder shows it: the bars run right to left through the red NOW line, each one how
/// loud 0.15 s of the song was, read from the player's audio (MusicAudioLevels). Right of NOW is still to come, as dots; so
/// is anything not heard, as after a jump. Drag the bars to move through the song.
private struct StudioWaveform: View {
    @Environment(Store.self) private var store
    /// While dragging: where in the song the drag began, and where it is now.
    @State private var dragStart: Double?
    @State private var dragging: Double?
    private static let span = 0.15
    private static let pitch: CGFloat = 7
    private static let nowAt: CGFloat = 0.7

    var body: some View {
        let music = store.music
        let total = music.duration ?? 0
        let shown = dragging ?? (music.seekingTo ?? music.position)
        VStack(alignment: .leading, spacing: 0) {
            // The lyrics over the waveform: the line being sung large, the ones before and after in grey.
            MusicSkinLyrics(lines: 3, before: 1, size: 13, currentSize: 19, lit: Studio.ink, dim: Color(white: 0.6),
                            empty: music.track?.album ?? L10n.text("No Lyrics"))
                .frame(height: 92, alignment: .top)
                .clipped()
            GeometryReader { proxy in
                let height = proxy.size.height
                let x = (proxy.size.width * Self.nowAt).rounded()
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !music.isPlaying || dragging != nil || !music.presentsPlayer)) { _ in
                    let now = dragging ?? Self.time(music)
                    ZStack(alignment: .topLeading) {
                        Canvas { context, size in Self.draw(in: &context, size: size, now: now, x: x) }
                        // NOW: a red line with a pill at the top and a ring at the foot.
                        Rectangle().fill(Studio.red).frame(width: 2, height: height - 22)
                            .offset(x: x - 1, y: 18)
                        Text(L10n.text("Now")).textCase(.uppercase)
                            .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 7).frame(height: 16)
                            .background(Capsule().fill(Studio.red))
                            .fixedSize()
                            .alignmentGuide(.leading) { $0.width / 2 }
                            .offset(x: x, y: 4)
                        Circle().strokeBorder(Studio.red, lineWidth: 2).background(Circle().fill(.white))
                            .frame(width: 10, height: 10)
                            .offset(x: x - 5, y: height - 8)
                    }
                }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let start = dragStart ?? Self.time(music)
                        dragStart = start
                        // The bars follow the pointer: dragging them left moves on through the song.
                        let target = start - Double(value.translation.width / Self.pitch) * Self.span
                        dragging = min(max(0, total), max(0, target))
                    }
                    .onEnded { _ in
                        if let dragging, total > 0 { music.seek(to: dragging) }
                        dragging = nil
                        dragStart = nil
                    })
            }
            .frame(height: 112)
            .padding(.top, 4)
            HStack {
                Text(MusicTime.text(shown))
                Spacer()
                Text("-" + MusicTime.text(max(0, total - shown)) + " / " + (total > 0 ? MusicTime.text(total) : "--:--"))
            }
            .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Color(white: 0.5))
            .padding(.top, 6)
        }
        .padding(18)
        .background { StudioCard(radius: 26) }
        .onAppear { MusicAudioLevels.shared.begin(music.player) }
        .onDisappear { MusicAudioLevels.shared.end() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.text("Now Playing"))
    }

    /// The player's own clock, smoother than `position`.
    private static func time(_ music: MusicPlaybackSession) -> Double {
        let seconds = music.player.currentTime().seconds
        return seconds.isFinite ? seconds : music.position
    }

    private static func draw(in context: inout GraphicsContext, size: CGSize, now: Double, x: CGFloat) {
        let first = Int((now / span).rounded(.down)) - Int(x / pitch) - 2
        let count = Int(size.width / pitch) + 4
        let levels = MusicAudioLevels.shared.levels(from: Double(first) * span, span: span, count: count)
        let tall = size.height - 40, middle = size.height / 2 + 5
        for index in 0..<count {
            let start = Double(first + index) * span
            guard start >= 0 else { continue }
            let barX = x + CGFloat((start + span / 2 - now) / span) * pitch
            guard barX > -3, barX < size.width + 3 else { continue }
            // The bars fade in from the left edge.
            let edge = min(1, max(0, barX / 48))
            if start < now, let level = levels[index] {
                let barHeight = max(3, tall * CGFloat(level))
                let rect = CGRect(x: barX - 1.25, y: middle - barHeight / 2, width: 2.5, height: barHeight)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.25), with: .color(Color(white: 0.28).opacity(edge)))
            } else {
                let rect = CGRect(x: barX - 1.25, y: middle - 1.25, width: 2.5, height: 2.5)
                context.fill(Path(ellipseIn: rect), with: .color(Color(white: 0.76).opacity(edge)))
            }
        }
    }
}

/// Up Next in the Studio player's light look: the whole queue, the song playing in red and the ones played greyed,
/// scrolled to the song playing. Click a song to play it.
private struct StudioQueue: View {
    @Environment(Store.self) private var store
    @State private var hovered: Int?

    var body: some View {
        let music = store.music
        let tracks = music.queue?.tracks ?? []
        let current = music.queue?.index ?? 0
        let left = max(0, tracks.count - current - 1)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(L10n.text("Up Next")).font(.system(size: 15, weight: .semibold))
                if left > 0 { Text("\(left)").font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(Studio.grey) }
                Spacer()
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 8)
            if tracks.isEmpty {
                Text(L10n.text("Nothing Up Next")).font(.system(size: 13)).foregroundStyle(Studio.grey)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                                row(track, index: index, current: current, music: music).id(index)
                            }
                        }
                        .padding(.horizontal, 8).padding(.bottom, 10)
                    }
                    .onAppear { proxy.scrollTo(current, anchor: .top) }
                }
            }
        }
        .frame(width: 360, height: 460)
        .foregroundStyle(Studio.ink)
        .environment(\.colorScheme, .light)
        .presentationBackground(Color(white: 0.975))
    }

    private func row(_ track: MusicTrack, index: Int, current: Int, music: MusicPlaybackSession) -> some View {
        let now = index == current
        return Button { music.jump(to: index) } label: {
            HStack(spacing: 12) {
                Group {
                    if now {
                        Image(systemName: music.isPlaying ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(Studio.red)
                    } else {
                        Text("\(index + 1)").monospacedDigit().foregroundStyle(Studio.grey)
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.system(size: 14, weight: now ? .semibold : .regular))
                        .foregroundStyle(now ? Studio.red : Studio.ink).lineLimit(1)
                    Text(track.artistLine).font(.system(size: 12)).foregroundStyle(Studio.grey).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let duration = track.duration {
                    Text(MusicTime.text(duration)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Studio.grey)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 48)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovered == index ? Color.black.opacity(0.05) : .clear)
            }
            .opacity(index < current ? 0.5 : 1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = index } else if hovered == index { hovered = nil }
        }
    }
}

/// The volume on a ruler: ticks, a red marker where it is set, the percentage; drag along it. The speaker mutes and unmutes.
private struct StudioVolume: View {
    @Environment(Store.self) private var store
    @State private var before: Double?

    var body: some View {
        @Bindable var music = store.music
        HStack(spacing: 10) {
            Button {
                if music.volume > 0 { before = music.volume; music.volume = 0 } else { music.volume = before ?? 0.6 }
            } label: {
                Image(systemName: MusicMacVolume.symbol(music.volume)).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(white: 0.3))
                    .frame(width: 40, height: 40)
                    .background { StudioKnob(diameter: 40) }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.text(music.volume > 0 ? "Mute" : "Unmute"))
            .accessibilityLabel(L10n.text(music.volume > 0 ? "Mute" : "Unmute"))
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    Canvas { context, size in
                        let count = 48
                        for index in 0...count {
                            let x = 10 + (size.width - 20) * CGFloat(index) / CGFloat(count)
                            let long = index % 6 == 0
                            let length: CGFloat = long ? 9 : 5
                            for top in [true, false] {
                                let y = top ? 6 : size.height - 6 - length
                                context.fill(Path(CGRect(x: x - 0.5, y: y, width: 1, height: length)), with: .color(Color(white: long ? 0.55 : 0.72)))
                            }
                        }
                    }
                    let x = 10 + (width - 20) * music.volume
                    Rectangle().fill(Studio.red).frame(width: 2, height: 26).offset(x: x - 1)
                    Text("\(Int((music.volume * 100).rounded()))%")
                        .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                        .fixedSize()
                        .offset(x: music.volume > 0.8 ? x - 44 : x + 8)
                }
                .frame(height: 40)
                .background { Capsule().fill(Color(white: 0.9)).shadow(color: .white, radius: 1, y: 1) }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    music.volume = min(1, max(0, (value.location.x - 10) / max(1, width - 20)))
                })
            }
            .frame(height: 40)
            .accessibilityElement()
            .accessibilityLabel(L10n.text("Volume"))
            .accessibilityValue("\(Int((music.volume * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in
                music.volume = min(1, max(0, music.volume + (direction == .increment ? 0.1 : -0.1)))
            }
        }
        .padding(6)
        .background { Capsule().fill(Color(white: 0.975)).shadow(color: .black.opacity(0.07), radius: 12, y: 6) }
    }
}

/// A turntable: the song's record turning on the platter with its cover as the label, and a tonearm whose needle runs from
/// the record's edge toward the label as the song goes on, as a record plays. Paused, the arm swings back to its rest. Drag
/// over the turntable to put the needle down elsewhere in the song.
private struct StudioTurntable: View {
    @Environment(Store.self) private var store
    let side: CGFloat
    @State private var dragging: Double?

    // Where things sit, in proportion to the turntable's side.
    private var centre: CGPoint { CGPoint(x: side * 0.45, y: side * 0.52) }
    private var radius: CGFloat { side * 0.39 }
    private var pivot: CGPoint { CGPoint(x: side * 0.885, y: side * 0.15) }
    private var arm: CGFloat { side * 0.62 }
    /// The needle's way across the record: the outer groove when the song starts, the inner one when it ends.
    private var outer: CGFloat { radius * 0.94 }
    private var inner: CGFloat { radius * 0.46 }

    var body: some View {
        let music = store.music
        let total = music.duration ?? 0
        let fraction = dragging ?? MusicSkinParts.fraction(music)
        let down = dragging != nil || music.isPlaying || (music.busy && music.track != nil)
        let turn = down ? angle(for: fraction) : 0
        ZStack(alignment: .topLeading) {
            plinth
            record(music)
                .frame(width: radius * 2.12, height: radius * 2.12)
                .position(centre)
            // The arm's base, under the arm.
            Circle()
                .fill(LinearGradient(colors: [Color(white: 0.98), Color(white: 0.86)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: side * 0.15, height: side * 0.15)
                .shadow(color: .black.opacity(0.16), radius: 8, x: 3, y: 5)
                .position(pivot)
            tonearm
                .rotationEffect(.radians(turn), anchor: UnitPoint(x: pivot.x / side, y: pivot.y / side))
                .shadow(color: .black.opacity(0.28), radius: 5, x: 4, y: 7)
                .allowsHitTesting(false)
            Circle()
                .fill(RadialGradient(colors: [Color(white: 0.95), Color(white: 0.6)], center: .init(x: 0.35, y: 0.3), startRadius: 0, endRadius: 14))
                .frame(width: 22, height: 22)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                .position(pivot)
            // Where the needle is, in the song, while dragging; the speed otherwise.
            Text(dragging.map { MusicTime.text($0 * total) } ?? "33⅓ RPM")
                .font(.system(size: 10, weight: .semibold)).monospacedDigit().tracking(1).foregroundStyle(Color(white: 0.55))
                .position(x: side * 0.86, y: side * 0.92)
        }
        .frame(width: side, height: side)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { value in dragging = songFraction(at: value.location) }
            .onEnded { value in
                if total > 0 { music.seek(to: songFraction(at: value.location) * total) }
                dragging = nil
            })
        .animation(dragging == nil ? .spring(response: 0.8, dampingFraction: 0.86) : nil, value: turn)
        .help(L10n.text("Drag to Seek"))
        .accessibilityElement()
        .accessibilityLabel(L10n.text("Drag to Seek"))
        .accessibilityValue(MusicTime.text(fraction * total))
    }

    private var plinth: some View {
        RoundedRectangle(cornerRadius: 34, style: .continuous)
            .fill(LinearGradient(colors: [Color(white: 0.995), Color(white: 0.93)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .shadow(color: .black.opacity(0.13), radius: 30, x: 12, y: 18)
            .shadow(color: .white, radius: 18, x: -10, y: -10)
            .frame(width: side, height: side)
    }

    /// The platter's rim, and the record on it, its label turning at 33⅓ while the song plays; the light on the vinyl
    /// stays where it is, as it does on a real one.
    private func record(_ music: MusicPlaybackSession) -> some View {
        let diameter = radius * 2
        return ZStack {
            Circle()
                .fill(LinearGradient(colors: [Color(white: 0.88), Color(white: 0.66)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: .black.opacity(0.22), radius: 12, x: 4, y: 8)
            Circle().fill(Color(white: 0.06)).frame(width: diameter, height: diameter)
            Canvas { context, size in
                let middle = CGPoint(x: size.width / 2, y: size.height / 2)
                var groove = diameter * 0.2
                var index = 0
                while groove < diameter * 0.49 {
                    let ring = Path(ellipseIn: CGRect(x: middle.x - groove, y: middle.y - groove, width: groove * 2, height: groove * 2))
                    // Every so often a gap between songs, a little lighter.
                    let gap = index % 23 == 11
                    context.stroke(ring, with: .color(.white.opacity(gap ? 0.12 : index.isMultiple(of: 2) ? 0.05 : 0.025)),
                                   lineWidth: gap ? 1.4 : 0.7)
                    groove += 2.2
                    index += 1
                }
            }
            .frame(width: diameter, height: diameter)
            // Every clock in the player stops once it closes, or the closing slide never finishes (see MusicGlassNowPlaying).
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !music.isPlaying || !music.presentsPlayer)) { _ in
                let seconds = music.player.currentTime().seconds
                MusicLargeArtwork(url: music.track?.artwork, lookup: .song(music.track), size: diameter * 0.36,
                                  cornerRadius: diameter * 0.18)
                    .clipShape(Circle())
                    .rotationEffect(.degrees((seconds.isFinite ? seconds : 0) * 200))
            }
            .frame(width: diameter * 0.36, height: diameter * 0.36)
            Circle()
                .fill(AngularGradient(colors: [.clear, .white.opacity(0.17), .clear, .clear, .clear, .white.opacity(0.11), .clear, .clear],
                                      center: .center, angle: .degrees(-35)))
                .frame(width: diameter, height: diameter)
                .mask { Circle().strokeBorder(lineWidth: diameter * 0.32).frame(width: diameter, height: diameter) }
                .allowsHitTesting(false)
            Circle()
                .fill(RadialGradient(colors: [Color(white: 0.97), Color(white: 0.55)], center: .init(x: 0.35, y: 0.3), startRadius: 0, endRadius: 6))
                .frame(width: 9, height: 9)
                .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)
        }
    }

    /// The arm drawn hanging straight down from its pivot, its rest; turned about the pivot to play.
    private var tonearm: some View {
        Canvas { context, _ in
            let foot = CGPoint(x: pivot.x, y: pivot.y + arm)
            let silver = GraphicsContext.Shading.linearGradient(Gradient(colors: [Color(white: 0.62), Color(white: 0.95), Color(white: 0.6)]),
                                                               startPoint: CGPoint(x: pivot.x - 4, y: 0), endPoint: CGPoint(x: pivot.x + 4, y: 0))
            // The counterweight, behind the pivot.
            let weight = CGRect(x: pivot.x - 11, y: pivot.y - side * 0.12, width: 22, height: side * 0.07)
            context.fill(Path(roundedRect: weight, cornerRadius: 5), with: .linearGradient(
                Gradient(colors: [Color(white: 0.3), Color(white: 0.55), Color(white: 0.25)]),
                startPoint: CGPoint(x: weight.minX, y: 0), endPoint: CGPoint(x: weight.maxX, y: 0)))
            var tube = Path()
            tube.move(to: CGPoint(x: pivot.x, y: weight.maxY - 2))
            tube.addLine(to: CGPoint(x: foot.x, y: foot.y - 34))
            context.stroke(tube, with: silver, style: StrokeStyle(lineWidth: 5, lineCap: .round))
            // The headshell, its finger lift, and the red cartridge over the needle.
            let head = CGRect(x: foot.x - 9, y: foot.y - 36, width: 18, height: 34)
            context.fill(Path(roundedRect: head, cornerRadius: 4), with: .color(Color(white: 0.16)))
            var lift = Path()
            lift.move(to: CGPoint(x: head.maxX, y: head.minY + 8))
            lift.addLine(to: CGPoint(x: head.maxX + 10, y: head.minY + 4))
            context.stroke(lift, with: .color(Color(white: 0.55)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            context.fill(Path(roundedRect: CGRect(x: foot.x - 6, y: foot.y - 15, width: 12, height: 13), cornerRadius: 2.5),
                         with: .color(Studio.red))
        }
        .frame(width: side, height: side)
    }

    private func needle(_ angle: Double) -> CGPoint {
        CGPoint(x: pivot.x - arm * CGFloat(sin(angle)), y: pivot.y + arm * CGFloat(cos(angle)))
    }

    private func distance(_ angle: Double) -> CGFloat {
        let point = needle(angle)
        return hypot(point.x - centre.x, point.y - centre.y)
    }

    /// The arm's turn, from its rest, that puts the needle `reach` from the record's centre (nearer as it turns).
    private func angle(reaching reach: CGFloat) -> Double {
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if distance(middle) > reach { low = middle } else { high = middle }
        }
        return (low + high) / 2
    }

    private func angle(for fraction: Double) -> Double {
        angle(reaching: outer - (outer - inner) * CGFloat(min(1, max(0, fraction))))
    }

    /// Where in the song the needle would land with the arm turned toward `point`.
    private func songFraction(at point: CGPoint) -> Double {
        let turn = atan2(Double(pivot.x - point.x), Double(point.y - pivot.y))
        let reach = distance(min(1, max(0, turn)))
        return min(1, max(0, Double((outer - reach) / (outer - inner))))
    }
}
#endif
