#if os(iOS) || os(macOS)
import SwiftUI
import TVCore

/// The playing song's comments from QQ Music and NetEase Cloud Music, read-only: hot first, then
/// newest, a page at a time. Writing comments other Yingxia listeners see needs the accounts
/// server to store them and is not in this client-only piece.
struct MusicCommentsView: View {
    @Environment(Store.self) private var store
    @State private var platform: MusicPlatform?
    @State private var comments: [MusicComment] = []
    @State private var page = 0
    @State private var loading = false
    @State private var failed = false
    @State private var ended = false

    var body: some View {
        let track = store.music.track
        let platforms = track.map(MusicComments.platforms(for:)) ?? []
        NavigationStack {
            Group {
                if platforms.isEmpty {
                    ContentUnavailableView(L10n.text("No comments yet."), systemImage: "text.bubble")
                } else if comments.isEmpty && loading {
                    ProgressView()
                } else if comments.isEmpty && failed {
                    ContentUnavailableView(L10n.text("Couldn't refresh"), systemImage: "wifi.exclamationmark")
                } else if comments.isEmpty {
                    ContentUnavailableView(L10n.text("No comments yet."), systemImage: "text.bubble")
                } else {
                    List {
                        ForEach(comments) { comment in
                            HStack(alignment: .top, spacing: 10) {
                                AsyncImage(url: comment.avatar) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    Image(systemName: "person.circle.fill").foregroundStyle(.secondary)
                                }
                                .frame(width: 36, height: 36)
                                .clipShape(Circle())
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(comment.author).font(.subheadline.weight(.semibold)).lineLimit(1)
                                        if comment.hot {
                                            Text(L10n.text("Hot")).font(.caption2.weight(.bold)).foregroundStyle(.orange)
                                        }
                                        Spacer()
                                        if let date = comment.date {
                                            Text(date, style: .date).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(comment.text).font(.body)
                                    if comment.likes > 0 {
                                        Label("\(comment.likes)", systemImage: "heart")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                            .onAppear { if comment.id == comments.last?.id { loadMore(track) } }
                        }
                        if loading {
                            HStack { Spacer(); ProgressView(); Spacer() }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(L10n.text("Comments"))
            .toolbar {
                if platforms.count > 1 {
                    ToolbarItem(placement: .principal) {
                        Picker(L10n.text("Comments"), selection: $platform) {
                            ForEach(platforms, id: \.self) { Text($0.name).tag(Optional($0)) }
                        }
                        .pickerStyle(.segmented)
                    }
                }
            }
            .task(id: track?.id) {
                platform = platforms.first
                await reload(track)
            }
            .onChange(of: platform) { _, _ in Task { await reload(track) } }
        }
    }

    private func reload(_ track: MusicTrack?) async {
        comments = []; page = 0; ended = false; failed = false
        await load(track)
    }

    private func loadMore(_ track: MusicTrack?) {
        guard !loading, !ended else { return }
        page += 1
        Task { await load(track) }
    }

    private func load(_ track: MusicTrack?) async {
        guard let track, let platform, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let rows = try await MusicComments.load(platform, track: track, page: page)
            if rows.isEmpty { ended = true }
            let seen = Set(comments.map(\.id))
            comments += rows.filter { !seen.contains($0.id) }
        } catch {
            if comments.isEmpty { failed = true } else { ended = true }
        }
    }
}
#endif
