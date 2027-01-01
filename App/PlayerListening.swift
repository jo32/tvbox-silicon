#if os(iOS)
import SwiftUI
import TVCore

/// Audio Only (#11279): the cover and the title on black instead of an empty screen. It dims by itself after a while,
/// for people who listen as they fall asleep; a tap, which brings the controls, lights it again.
struct ListeningScreen: View {
    let title: String
    let artwork: PlaybackArtwork
    let compact: Bool
    /// The controls are up: they have the middle of the screen, so this makes way.
    let behindControls: Bool
    @State private var dimmed = false
    @State private var aspect: CGFloat?

    var body: some View {
        VStack(spacing: 18) {
            if !compact, artwork.poster != nil {
                PosterImage(url: artwork.poster, headers: artwork.headers, symbol: nil, aspect: $aspect)
                    .aspectRatio(aspect ?? 2.0 / 3, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .frame(maxWidth: 220, maxHeight: 170)
            } else {
                PlayerIcon.image("headphones").font(.system(size: compact ? 30 : 48, weight: .light))
            }
            Text(title).font(.callout.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
        }
        .foregroundStyle(.white.opacity(0.8))
        .padding(.horizontal, 32)
        // Above the middle, clear of the row at the bottom (`ListeningControls`).
        .padding(.bottom, compact ? 48 : 64)
        .opacity(behindControls ? 0.15 : dimmed ? 0.35 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .animation(.easeInOut(duration: behindControls ? 0.25 : dimmed ? 2 : 0.35), value: [behindControls, dimmed])
        .modifier(ListeningDim(dimmed: $dimmed, awake: behindControls))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

/// What someone listening in bed wants within reach: when it stops, and the way back to the picture. Gone while the
/// controls show, whose own rows are there then.
struct ListeningControls: View {
    let compact: Bool
    let offersEnd: Bool
    let showVideo: () -> Void
    @State private var dimmed = false
    private var timer: SleepTimer { .shared }

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                SleepTimerMenu(item: .episode, offersEnd: offersEnd, inline: true)
            } label: {
                chip {
                    MenuIcon.image(timer.isOn ? "moon.zzz.fill" : "moon.zzz")
                    if case .at = timer.mode {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(timer.countdown(item: .episode, at: context.date)).monospacedDigit()
                        }
                    } else {
                        Text(timer.isOn ? timer.status(item: .episode) : L10n.text("Sleep Timer"))
                    }
                }
            }
            .accessibilityLabel(L10n.text("Sleep Timer"))
            .accessibilityValue(timer.status(item: .episode))
            .accessibilityIdentifier("player.listening.sleep")
            Button(action: showVideo) {
                chip {
                    MenuIcon.image("eye")
                    Text(L10n.text("Show Video"))
                }
            }
            .accessibilityIdentifier("player.listening.video")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .opacity(dimmed ? 0.35 : 1)
        .animation(.easeInOut(duration: dimmed ? 2 : 0.35), value: dimmed)
        .modifier(ListeningDim(dimmed: $dimmed, awake: false))
        .padding(.bottom, compact ? 12 : 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func chip(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 7, content: content)
            .font((compact ? Font.footnote : .subheadline).weight(.medium)).lineLimit(1)
            .padding(.horizontal, compact ? 12 : 16)
            .frame(minHeight: compact ? 34 : 44)
            // A plain tint: over black, glass has nothing to bend.
            .background(.white.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
    }
}

/// Dims fifteen seconds after it appears or the controls go.
private struct ListeningDim: ViewModifier {
    @Binding var dimmed: Bool
    let awake: Bool

    func body(content: Content) -> some View {
        content.task(id: awake) {
            dimmed = false
            guard !awake else { return }
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { dimmed = true }
        }
    }
}

/// Start in Full Screen, offered to someone who turns every video by hand (`FullScreenHabit`). One tap, and it says where
/// to change it back; left alone it goes away and isn't offered again.
struct FullScreenOffer: View {
    @Binding var shown: Bool
    @Binding var starts: Bool
    let top: CGFloat
    @State private var accepted = false

    var body: some View {
        ZStack {
            if shown {
                HStack(spacing: 14) {
                    if accepted {
                        Text(L10n.text("On. Change it in Settings › Playback.")).transition(.opacity)
                    } else {
                        Text(L10n.text("Always start in full screen?")).transition(.opacity)
                        Button(L10n.text("Turn On")) {
                            starts = true
                            withAnimation(ContinuousMotion.settle) { accepted = true }
                        }
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("player.fullScreenOffer.accept")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.plain)
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .playerSurface(.regular.interactive(), in: Capsule(), backed: true)
                .foregroundStyle(.white)
                .environment(\.colorScheme, .dark)
                .padding(.horizontal, 20).padding(.top, top)
                .transition(.opacity)
                .accessibilityIdentifier("player.fullScreenOffer")
                .task(id: accepted) {
                    try? await Task.sleep(for: .seconds(accepted ? 3 : 8))
                    if !Task.isCancelled { shown = false }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(ContinuousMotion.settle, value: shown)
    }
}
#endif
