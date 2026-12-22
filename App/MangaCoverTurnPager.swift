#if os(iOS)
import SwiftUI
import TVCore

/// A turn asked for by a tap, the slider or auto-advance, played as an overlay.
struct MangaCoverRequest: Equatable {
    var id = 0
    var target = 0
}

/// The optional cover turn: the next screen is laid over the one being read, as a card put on top of it. The page
/// underneath stays put, so there is no slide, no curl and no flash of an unlaid-out page. Tap zones and auto-advance
/// reach it through `request`, the same way the curl pager is driven.
struct MangaCoverTurnPager: View {
    let place: Int
    let request: MangaCoverRequest
    let rightToLeft: Bool
    let page: (Int) -> AnyView
    let commit: (Int) -> Void

    @State private var incoming: Int?

    var body: some View {
        ZStack {
            page(place)
            if let incoming {
                page(incoming)
                    .transition(.move(edge: rightToLeft ? .leading : .trailing))
            }
        }
        .task(id: request.id) {
            guard request.id > 0 else { return }
            withAnimation(.smooth(duration: 0.28)) { incoming = request.target }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            commit(request.target)
            incoming = nil
        }
    }
}
#endif
