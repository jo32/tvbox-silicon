import SwiftUI
import TVCore

/// Like for the song playing, in Now Playing (#5519): one tap, without opening the menu. Each player style places it
/// where its own buttons are and draws it in their ink, on their plate (`plate`): a white knob in Studio, glass on the
/// deck. Rose once liked, or the style's own red.
struct MusicLikeCurrentButton<Plate: View>: View {
    @Environment(Store.self) private var store
    @State private var celebrating = false
    var size: CGFloat = 15
    var frame: CGFloat = 30
    var on: Color = Brand.rose
    var off: Color = .secondary
    @ViewBuilder var plate: () -> Plate

    var body: some View {
        if let track = store.music.track {
            let liked = store.favorites.contains(.music(track))
            Button {
                guard !celebrating else { return }
                store.favorites.toggle(.music(track))
                if !liked { celebrating = true }
            } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(liked ? on : off)
                    .contentTransition(.symbolEffect(.replace))
                    .modifier(HeartCelebration(running: $celebrating, subject: track.id, on: liked, heartSize: size))
                    .frame(width: frame, height: frame)
                    .background { plate() }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            #if !os(tvOS)
            .help(L10n.text(liked ? "Unlike" : "Like"))
            #endif
            .accessibilityLabel(liked ? L10n.text("Remove %@ from favorites", track.title) : L10n.text("Add %@ to favorites", track.title))
            .accessibilityIdentifier("music.nowPlaying.like")
        }
    }
}

extension MusicLikeCurrentButton where Plate == EmptyView {
    init(size: CGFloat = 15, frame: CGFloat = 30, on: Color = Brand.rose, off: Color = .secondary) {
        self.init(size: size, frame: frame, on: on, off: off) { EmptyView() }
    }
}
