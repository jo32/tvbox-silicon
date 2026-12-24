import SwiftUI
import TVCore

// How one state becomes the next: what was touched carries into what follows instead of being replaced.

@MainActor enum ContinuousMotion {
    /// The system setting, for code outside a view's body.
    static var reduced: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }
    /// Something that opens or closes in its place. The Mac's is quicker, as pointer interfaces are.
    static var settle: Animation {
        if reduced { return .easeInOut(duration: 0.15) }
        #if os(macOS)
        return .timingCurve(0.32, 0.72, 0, 1, duration: 0.32)
        #else
        return .timingCurve(0.32, 0.72, 0, 1, duration: 0.45)
        #endif
    }
    /// The selected chip's glass going to the next one.
    static var highlight: Animation { reduced ? .easeInOut(duration: 0.15) : .snappy(duration: highlightTime) }
    /// A chip's words, changing colour as the highlight reaches or leaves them.
    static func highlightedText(arriving: Bool) -> Animation {
        reduced ? .easeInOut(duration: 0.15) : .easeOut(duration: highlightTime / 4).delay(arriving ? highlightTime / 2 : 0)
    }
    private static var highlightTime: Double {
        #if os(macOS)
        0.25
        #else
        0.35
        #endif
    }
    /// The music bar rising from the bottom edge and going back.
    static var barTransition: AnyTransition { reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity) }
    /// A panel whose space opens or closes: gone before what is under it slides over its place, and back once that has
    /// made room, so their words are never drawn on each other.
    static var panelTransition: AnyTransition {
        reduced ? .opacity : .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.12)),
                                         removal: .opacity.animation(.easeOut(duration: 0.08)))
    }
    /// Now Playing's cover and title moving between the large layout and a panel's.
    static var nowPlaying: Animation { reduced ? .easeInOut(duration: 0.15) : .spring(response: 0.45, dampingFraction: 0.86) }
    /// Rows closing up after one leaves, or making room for one that moves.
    static var rows: Animation { reduced ? .easeInOut(duration: 0.15) : .snappy(duration: 0.28) }
}

extension View {
    /// Keeps `shown` equal to `value`, animating its coming and going and nothing else that changes in the same moment.
    /// `shown` is nil until the view has appeared: read `shown ?? value`, so nothing animates in with the page. Attach it
    /// to a view that stays on screen without the value.
    func lingers<Value: Equatable>(_ value: Value?, in shown: Binding<Value??>) -> some View {
        onAppear { shown.wrappedValue = .some(value) }
            .onChange(of: value) { _, now in
                // One thing in place of another needs no movement; coming and going does.
                if case .some(.some) = shown.wrappedValue, now != nil { shown.wrappedValue = .some(now) }
                else { withAnimation(ContinuousMotion.settle) { shown.wrappedValue = .some(now) } }
            }
    }
}

#if !os(tvOS)
/// The cover travelling between Music's Continue Playing card and the player's bar. The two are never on screen as one
/// view tree (on iOS 26 the system hosts the bar in the tab bar), so a cover of its own flies over the window from the
/// one's place to the other's, and each hides its own cover meanwhile.
@MainActor @Observable final class MusicCoverFlight {
    static let shared = MusicCoverFlight()
    struct Flight: Equatable {
        let id = UUID()
        let artwork: URL?
        let start: CGRect
        let from: MusicCoverPlace, to: MusicCoverPlace
    }
    private(set) var flight: Flight?
    /// Where the covers are in the window.
    private(set) var frames: [MusicCoverPlace: CGRect] = [:]
    /// Music's first page is the one on screen, so a card can take the cover back.
    @ObservationIgnored var showsHome = false

    /// Call just before the state changes. `to`'s cover reports its place once it is laid out.
    func depart(_ from: MusicCoverPlace, to: MusicCoverPlace, artwork: URL?) {
        guard !ContinuousMotion.reduced, showsHome, let start = frames[from], start.width > 1 else { flight = nil; return }
        frames[to] = nil
        let flight = Flight(artwork: artwork, start: start, from: from, to: to)
        self.flight = flight
        // The other end never came, or lies off the screen.
        Task {
            try? await Task.sleep(for: .seconds(0.4))
            if self.flight == flight, frames[to] == nil { self.flight = nil }
        }
    }
    func landed(_ flight: Flight) { if self.flight == flight { self.flight = nil } }
    func report(_ place: MusicCoverPlace, _ frame: CGRect) { if frames[place] != frame { frames[place] = frame } }
    func isAway(_ place: MusicCoverPlace) -> Bool { flight.map { $0.to == place || $0.from == place } ?? false }
}

/// Drawn over the whole window, the tab bar included.
struct MusicCoverFlightLayer: View {
    @State private var flights = MusicCoverFlight.shared
    var body: some View {
        GeometryReader { proxy in
            if let flight = flights.flight, let end = flights.frames[flight.to] {
                Cover(flight: flight, end: end, origin: proxy.frame(in: .global).origin).id(flight.id)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Cover: View {
        let flight: MusicCoverFlight.Flight
        /// Followed while it moves: the bar settles into place as the cover comes.
        let end: CGRect
        let origin: CGPoint
        @State private var progress: CGFloat = 0
        var body: some View {
            MusicArtwork(url: flight.artwork, size: max(flight.start.width, end.width))
                .modifier(Path(progress: progress, start: flight.start, end: end, origin: origin))
                .onAppear {
                    withAnimation(ContinuousMotion.settle) { progress = 1 } completion: {
                        MusicCoverFlight.shared.landed(flight)
                    }
                }
        }
    }

    private struct Path: ViewModifier, Animatable {
        var progress: CGFloat
        let start: CGRect, end: CGRect, origin: CGPoint
        nonisolated var animatableData: CGFloat { get { progress } set { progress = newValue } }
        func body(content: Content) -> some View {
            let width = start.width + (end.width - start.width) * progress
            content
                .scaleEffect(width / max(start.width, end.width, 1))
                .position(x: start.midX + (end.midX - start.midX) * progress - origin.x,
                          y: start.midY + (end.midY - start.midY) * progress - origin.y)
        }
    }
}
#endif

extension View {
    /// Marks a cover as one end of `MusicCoverFlight`. Nothing on Apple TV, which has neither the bar nor the flight.
    func musicCoverPlace(_ place: MusicCoverPlace) -> some View { modifier(MusicCoverPlaceModifier(place: place)) }
}

enum MusicCoverPlace { case card, bar }

#if !os(tvOS)
extension MusicPlaybackSession {
    /// Stop pressed on the bar: its cover goes back to the Continue Playing card.
    func stopFromBar() {
        MusicCoverFlight.shared.depart(.bar, to: .card, artwork: track?.artwork)
        stop()
    }
}
#endif

private struct MusicCoverPlaceModifier: ViewModifier {
    let place: MusicCoverPlace
    func body(content: Content) -> some View {
        #if os(tvOS)
        content
        #else
        content
            .opacity(MusicCoverFlight.shared.isAway(place) ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { MusicCoverFlight.shared.report(place, $0) }
        #endif
    }
}
