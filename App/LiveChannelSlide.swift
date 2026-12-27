#if os(iOS)
import SwiftUI
import TVCore
import UIKit

/// A slide sideways to another live channel while it happens (`LiveChannelSwipe`). It is a model of its own so that only the
/// card is drawn again as the finger moves, not the player around it.
@MainActor @Observable final class LiveChannelSlide {
    struct Target: Equatable {
        var channel: Channel
        var back: Bool
        /// "12 / 240": where it is in its list.
        var place: String
        static func == (a: Target, b: Target) -> Bool { a.channel.id == b.channel.id && a.back == b.back }
    }
    private(set) var target: Target?
    /// How far the card has come in, 0 to 1.
    private(set) var travel = 0.0
    /// Letting go now changes the channel.
    private(set) var ready = false
    /// The channel was changed: the card stays a moment, as a TV names the channel it goes to.
    private(set) var landed = false
    private(set) var width = 0.0
    @ObservationIgnored private var leaving: Task<Void, Never>?

    func begin() {
        leaving?.cancel()
        target = nil; travel = 0; ready = false; landed = false
        UIImpactFeedbackGenerator(style: .soft).prepare()
    }

    func move(_ x: Double, velocity: Double, width: Double, from channel: Channel, in lineup: LiveLineup?) {
        guard let lineup, x != 0 else { return }
        let back = x > 0
        if target?.back != back {
            target = lineup.neighbor(of: channel, back: back).map { other in
                Target(channel: other, back: back, place: "\((lineup.position(of: other) ?? 0) + 1) / \(lineup.channels.count)")
            }
        }
        self.width = width
        travel = LiveChannelSwipe.travel(moved: x, width: width)
        let now = target != nil && LiveChannelSwipe.goesBack(moved: x, velocity: velocity, width: width) == back
        guard now != ready else { return }
        if now { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
        withAnimation(.snappy(duration: 0.2)) { ready = now }
    }

    /// The finger lifted: the channel to go to, if the slide was long enough.
    func end() -> Channel? {
        guard ready, let target else { cancel(); return nil }
        withAnimation(.snappy(duration: 0.3)) { travel = 1; landed = true }
        leaving = Task {
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.3)) { self.target = nil } }
        }
        return target.channel
    }

    func cancel() {
        leaving?.cancel()
        withAnimation(.snappy(duration: 0.25)) { travel = 0; ready = false; target = nil }
    }
}

/// The channel a slide goes to: its card follows the finger in from the edge it comes from, and is in place at the bottom of
/// the picture once letting go changes the channel.
struct LiveChannelSlideCard: View {
    let slide: LiveChannelSlide
    let inline: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        if let target = slide.target {
            let side = target.back ? -1.0 : 1.0
            HStack(spacing: 12) {
                chevron("chevron.left", shown: target.back)
                ChannelLogo(channel: target.channel, size: inline ? 32 : 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.channel.displayName).font(inline ? .subheadline.weight(.semibold) : .headline).lineLimit(1)
                    NowOnText(channel: target.channel, otherwise: target.channel.displayGroup).font(.caption).opacity(0.7).lineLimit(1)
                }
                Text(target.place).font(.caption.weight(.medium)).monospacedDigit().opacity(0.6).lineLimit(1).fixedSize()
                chevron("chevron.right", shown: !target.back)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, inline ? 8 : 12)
            .frame(maxWidth: 380)
            .fixedSize(horizontal: true, vertical: true)
            .playerSurface(.regular, in: RoundedRectangle(cornerRadius: inline ? 18 : 24, style: .continuous), backed: true)
            .environment(\.colorScheme, .dark)
            .opacity(slide.ready || slide.landed ? 1 : 0.35 + 0.4 * slide.travel)
            .scaleEffect(slide.ready || slide.landed || still ? 1 : 0.94)
            .offset(x: still ? 0 : side * (1 - slide.travel) * (slide.width / 2 + 60))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.horizontal, 24).padding(.bottom, inline ? 12 : 56)
            .allowsHitTesting(false)
            .id(target.channel.id)
            .transition(.opacity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("player.channelSlide")
        }
    }

    /// Which way it goes, until it has gone there.
    @ViewBuilder private func chevron(_ name: String, shown: Bool) -> some View {
        if shown, !slide.landed { Image(systemName: name).font(.footnote.weight(.bold)).opacity(0.7).transition(.opacity) }
    }
}
#endif
