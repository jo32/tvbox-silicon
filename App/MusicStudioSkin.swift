#if os(macOS)
import SwiftUI
import TVCore

/// The Studio skin: light and soft, in black, greys and one red. A dial around the cover (drag it to move through the song) over
/// round Previous, Play and Next; beside it the time, large, the song as a waveform with a red NOW line, Shuffle and Repeat as two
/// cards with red switches, and the volume on a ruler. Laid out at one size and scaled to the window.
struct MusicStudioNowPlaying<Menu: View>: View {
    @Environment(Store.self) private var store
    let menu: Menu

    private static var design: CGSize { CGSize(width: 1020, height: 620) }

    var body: some View {
        let music = store.music
        GeometryReader { proxy in
            let scale = min(1.25, (proxy.size.width - 80) / Self.design.width, (proxy.size.height - 120) / Self.design.height)
            HStack(alignment: .center, spacing: 64) {
                VStack(spacing: 34) {
                    StudioDial(diameter: 400)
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
                         enabled: (music.queue?.tracks.count ?? 0) > 1) { music.toggleShuffle() }
                modeCard(symbol: music.activeRepeat.symbol, title: L10n.text("Repeat"), on: music.activeRepeat != .off,
                         big: music.activeRepeat.label, foot: L10n.text("%lld songs", music.queue?.tracks.count ?? 0),
                         enabled: music.offersRepeat) { music.cycleRepeat() }
            }
            .padding(.top, 12)
            StudioVolume().padding(.top, 12)
        }
    }

    /// A card like an alarm's: a pill naming the mode and its red switch, then what it means now.
    private func modeCard(symbol: String, title: String, on: Bool, big: String, foot: String, enabled: Bool, toggle: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(title, systemImage: symbol)
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Color(white: 0.4))
                    .padding(.horizontal, 9).frame(height: 24)
                    .background { Capsule().fill(Color(white: 0.95)).overlay { Capsule().strokeBorder(Color(white: 0.82), lineWidth: 0.5) } }
                Spacer()
                StudioSwitch(on: on, action: toggle).disabled(!enabled).accessibilityLabel(title)
            }
            Text(big).font(.system(size: 24, weight: .semibold)).tracking(-0.6).lineLimit(1).minimumScaleFactor(0.7)
                .padding(.top, 14)
            Label(foot, systemImage: "music.note").font(.system(size: 12)).foregroundStyle(Studio.grey).lineLimit(1)
                .padding(.top, 4)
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

/// The song as a waveform, played bars dark and the rest light, with a red NOW line where it has got to. Drag or click to move
/// through it. The shape is drawn from the song's ID, the same every time; it is not the audio's own.
private struct StudioWaveform: View {
    @Environment(Store.self) private var store
    @State private var dragging: Double?
    private static let bars = 64

    var body: some View {
        let music = store.music
        let total = music.duration ?? 0
        let fraction = dragging ?? MusicSkinParts.fraction(music)
        let heights = Self.heights(music.track?.id ?? "")
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(lyric(music) ?? music.track?.album ?? L10n.text("Now Playing"))
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(Color(white: 0.35)).lineLimit(1)
                Spacer(minLength: 12)
                Text(total > 0 ? MusicTime.text(total) : "--:--").font(.system(size: 17, weight: .semibold)).monospacedDigit()
            }
            GeometryReader { proxy in
                let width = proxy.size.width, height = proxy.size.height
                let x = width * fraction
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        let step = size.width / CGFloat(Self.bars)
                        for (index, level) in heights.enumerated() {
                            let barX = (CGFloat(index) + 0.5) * step
                            let barHeight = max(3, (size.height - 30) * level)
                            let rect = CGRect(x: barX - 1, y: (size.height - barHeight) / 2, width: 2, height: barHeight)
                            context.fill(Path(roundedRect: rect, cornerRadius: 1),
                                         with: .color(barX <= x ? Color(white: 0.32) : Color(white: 0.78)))
                        }
                    }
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
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in dragging = min(1, max(0, value.location.x / max(1, width))) }
                    .onEnded { value in
                        let target = min(1, max(0, value.location.x / max(1, width)))
                        if total > 0 { music.seek(to: target * total) }
                        dragging = nil
                    })
            }
            .frame(height: 150)
            .padding(.top, 8)
            HStack {
                Text(MusicTime.text(music.seekingTo ?? music.position))
                Spacer()
                Text("-" + MusicTime.text(max(0, total - (music.seekingTo ?? music.position))))
            }
            .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Color(white: 0.5))
            .padding(.top, 6)
        }
        .padding(18)
        .background { StudioCard(radius: 26) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.text("Now Playing"))
    }

    private func lyric(_ music: MusicPlaybackSession) -> String? {
        guard let lines = music.lyrics?.lines, let current = music.currentLyric, lines.indices.contains(current) else { return nil }
        let text = lines[current].text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    /// Bar heights 0–1 from the song's ID: a few swells, like a night's sleep cycles, with grain on top.
    static func heights(_ id: String) -> [CGFloat] {
        var seed: UInt64 = 1469598103934665603
        for byte in id.utf8 { seed = (seed ^ UInt64(byte)) &* 1099511628211 }
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / Double(1 << 31)
        }
        let phase = next() * .pi * 2, swells = 3 + next() * 2
        return (0..<bars).map { index in
            let t = Double(index) / Double(bars - 1)
            let envelope = 0.18 + 0.82 * pow(abs(sin(t * .pi * swells + phase)), 1.4) * (0.55 + 0.45 * sin(t * .pi))
            return CGFloat(min(1, envelope * (0.7 + 0.3 * next())))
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

/// A dial around the cover: ticks and times around the rim, a red hand where the song has got to, the cover turning in the
/// middle like a record while it plays. Drag around the dial to move through the song.
private struct StudioDial: View {
    @Environment(Store.self) private var store
    let diameter: CGFloat
    @State private var dragging: Double?

    var body: some View {
        let music = store.music
        let total = music.duration ?? 0
        let fraction = dragging ?? MusicSkinParts.fraction(music)
        let ring = diameter * 0.46
        ZStack {
            Circle()
                .fill(LinearGradient(colors: [Color(white: 0.99), Color(white: 0.9)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: .black.opacity(0.13), radius: 30, x: 12, y: 18)
                .shadow(color: .white, radius: 18, x: -10, y: -10)
            Canvas { context, size in
                let centre = CGPoint(x: size.width / 2, y: size.height / 2)
                for index in 0..<120 {
                    let angle = Double(index) / 120 * 2 * .pi - .pi / 2
                    let long = index % 10 == 0
                    let outer = ring, inner = ring - (long ? 12 : 6)
                    var path = Path()
                    path.move(to: CGPoint(x: centre.x + cos(angle) * inner, y: centre.y + sin(angle) * inner))
                    path.addLine(to: CGPoint(x: centre.x + cos(angle) * outer, y: centre.y + sin(angle) * outer))
                    let passed = Double(index) / 120 <= fraction
                    context.stroke(path, with: .color(passed ? Color(white: 0.3) : Color(white: long ? 0.6 : 0.78)), lineWidth: long ? 1.5 : 1)
                }
            }
            // The song's quarters, around the rim.
            if total > 0 {
                ForEach(0..<4, id: \.self) { quarter in
                    let angle = Double(quarter) / 4 * 2 * .pi - .pi / 2
                    Text(MusicTime.text(total * Double(quarter) / 4))
                        .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Color(white: 0.5))
                        .offset(x: cos(angle) * (ring - 30), y: sin(angle) * (ring - 30))
                }
            }
            Circle()
                .fill(LinearGradient(colors: [Color(white: 0.93), Color(white: 0.995)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: diameter * 0.64, height: diameter * 0.64)
                .shadow(color: .black.opacity(0.1), radius: 10, x: 4, y: 6)
            record(music)
                .frame(width: diameter * 0.5, height: diameter * 0.5)
            Text(L10n.text("Drag to Seek")).textCase(.uppercase)
                .font(.system(size: 8, weight: .semibold)).tracking(1.2).foregroundStyle(Color(white: 0.5))
                .offset(y: -diameter * 0.285)
            Text("-" + MusicTime.text(max(0, total - fraction * total)))
                .font(.system(size: 9, weight: .semibold)).monospacedDigit().tracking(0.8).foregroundStyle(Color(white: 0.5))
                .offset(y: diameter * 0.285)
            // The hand.
            Capsule().fill(Studio.red)
                .frame(width: 2.5, height: ring - diameter * 0.27)
                .offset(y: -(diameter * 0.27 + ring) / 2)
                .rotationEffect(.radians(fraction * 2 * .pi))
            Circle().fill(Studio.red).frame(width: 9, height: 9)
                .offset(y: -ring - 4)
                .rotationEffect(.radians(fraction * 2 * .pi))
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { value in dragging = Self.fraction(at: value.location, diameter: diameter) }
            .onEnded { value in
                if total > 0 { music.seek(to: Self.fraction(at: value.location, diameter: diameter) * total) }
                dragging = nil
            })
        .animation(dragging == nil ? .linear(duration: 0.25) : nil, value: fraction)
        .accessibilityElement()
        .accessibilityLabel(L10n.text("Drag to Seek"))
        .accessibilityValue(MusicTime.text(fraction * total))
    }

    /// Clockwise from the top, 0–1.
    static func fraction(at point: CGPoint, diameter: CGFloat) -> Double {
        let dx = point.x - diameter / 2, dy = point.y - diameter / 2
        var angle = atan2(dx, -dy)
        if angle < 0 { angle += 2 * .pi }
        return min(0.999, angle / (2 * .pi))
    }

    /// The cover in a black ring, turning while the song plays.
    private func record(_ music: MusicPlaybackSession) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !music.isPlaying)) { _ in
            let seconds = music.player.currentTime().seconds
            ZStack {
                Circle().fill(Color(white: 0.06))
                MusicArtwork(url: music.track?.artwork, size: diameter * 0.42, cornerRadius: diameter * 0.21)
                    .clipShape(Circle())
                    .rotationEffect(.degrees((seconds.isFinite ? seconds : 0) * 12))
                Circle().fill(Color(white: 0.96)).frame(width: 12, height: 12).shadow(color: .black.opacity(0.4), radius: 2, y: 1)
            }
        }
        .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
    }
}
#endif
