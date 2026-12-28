import SwiftUI

// A page grows out of the cover that opened it, and shrinks back into it. iPhone and iPad, from iOS 26 as the mini player's
// zoom; the Mac has its own way there (`MacMotion.swift`). Earlier systems, Apple TV and Reduce Motion open a page as ever.

#if !os(macOS)
/// One cover that can open a page. A link hands it to its label, the cover in there marks itself (`zoomCover`), and the
/// page asks it whether there is a cover to grow from: a link without one opens as ever.
@MainActor final class CoverZoom {
    fileprivate var hasCover = false
    /// For a cover on a page that scrolls (`readerCover`): out of sight, there is nothing to grow from.
    fileprivate var inSight = true
    fileprivate var opens: Bool { hasCover && inSight && !ContinuousMotion.reduced }
}
#endif

/// The bookshelf's last tapped cover, for the reader it opens.
@MainActor final class OpenedCover { var zoom: CoverZoom? }

extension EnvironmentValues {
    @Entry var coverZoom: CoverZoom? = nil
    /// Where the covers and pages of a navigation stack find each other.
    @Entry var coverZoomSpace: Namespace.ID? = nil
    @Entry var openedCover: OpenedCover? = nil
}

extension View {
    /// The cover in a link's label: the page the link opens grows out of it. Nothing outside a link.
    func zoomCover(cornerRadius: CGFloat) -> some View { modifier(ZoomCover(cornerRadius: cornerRadius)) }
    /// A card with no cover, in a link's label: on the Mac the card itself becomes the page. `panel` is false for one filled
    /// with a picture of its own, which is enlarged whole. Elsewhere the page opens as ever.
    @ViewBuilder func growsIntoPage(cornerRadius: CGFloat, panel: Bool = true) -> some View {
        #if os(macOS)
        MacGrowingCard(card: self, cornerRadius: cornerRadius, hasPanel: panel)
        #else
        self
        #endif
    }
    /// The large cover of a book's or comic's page, which its reader grows out of while it is in sight.
    func readerCover(_ zoom: CoverZoom, cornerRadius: CGFloat) -> some View {
        zoomCover(cornerRadius: cornerRadius).environment(\.coverZoom, zoom).modifier(CoverInSight(zoom: zoom))
    }
    /// On the page itself, outermost. A reader also turns off the swipe that would take it back into its cover
    /// (`interactiveDismissDisabled`): from the edge or at the top, that swipe turns a page.
    func grows(from zoom: CoverZoom?) -> some View { modifier(GrowsFromCover(zoom: zoom)) }
}

private struct ZoomCover: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.coverZoom) private var zoom
    @Environment(\.coverZoomSpace) private var space
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26, *), let zoom, let space {
            content
                .matchedTransitionSource(id: ObjectIdentifier(zoom), in: space) {
                    $0.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                }
                .onAppear { zoom.hasCover = true }
        } else {
            content
        }
        #elseif os(macOS)
        if let zoom { content.modifier(MacCoverMark(zoom: zoom, cornerRadius: cornerRadius)) } else { content }
        #else
        content
        #endif
    }
}

private struct CoverInSight: ViewModifier {
    let zoom: CoverZoom
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26, *) { content.onScrollVisibilityChange(threshold: 0.4) { zoom.inSight = $0 } } else { content }
        #else
        content
        #endif
    }
}

private struct GrowsFromCover: ViewModifier {
    let zoom: CoverZoom?
    @Environment(\.coverZoomSpace) private var space
    /// Settled as the page opens: another answer later would build the page anew.
    @State private var grows: Bool
    init(zoom: CoverZoom?) {
        self.zoom = zoom
        #if os(macOS)
        _grows = State(initialValue: false)
        #else
        _grows = State(initialValue: zoom?.opens ?? false)
        #endif
    }
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26, *), grows, let zoom, let space {
            content.navigationTransition(.zoom(sourceID: ObjectIdentifier(zoom), in: space))
        } else {
            content
        }
        #else
        content
        #endif
    }
}
