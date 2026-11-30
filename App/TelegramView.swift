import SwiftUI
import TVCore

/// The Telegram section: public channels read through the web preview (`t.me/s/<name>`), no account
/// needed, and a post's videos handed straight to the player. Web-preview MP4 links carry an expiring
/// token, so opening a post re-fetches it for a fresh one. Core reading logic in `TVCore/TelegramWeb.swift`.
@MainActor @Observable final class TelegramStore {
    static let shared = TelegramStore()
    static let channelsKey = "telegram.channels"

    struct Entry: Identifiable, Hashable {
        let post: TGPost
        let video: TGMedia?
        let blocked: Bool
        let reason: String
        var id: String { post.id }
        /// First line of the post, or the channel's name when the post is only media.
        var title: String {
            let line = post.text.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            if !line.isEmpty { return String(line.prefix(80)) }
            if post.media.count > 1 { return L10n.text("%lld videos", post.media.count) }
            return video != nil ? L10n.text("Video") : (post.preview?.title ?? L10n.text("Post"))
        }
    }

    private(set) var channels: [TGChannel] = []
    /// nil = every channel merged; otherwise one channel's username.
    var selected: String?
    private(set) var entries: [Entry] = []
    private(set) var busy = false
    private(set) var loadingMore = false
    private(set) var error: String?
    private(set) var blockedCount = 0
    /// Why a channel can't be read (preview disabled), shown as a one-line note in the feed.
    private(set) var notices: [String: String] = [:]
    var noticeLines: [String] { notices.sorted { $0.key < $1.key }.map { "@" + $0.key + " · " + $0.value } }
    /// channel → `before` cursor of the last page loaded; removed at the channel's start.
    private var cursors: [String: Int?] = [:]
    /// channel → posts loaded so far, newest first.
    private var merged: [String: [TGPost]] = [:]
    let client = TGClient.shared

    init() {
        channels = UserDefaults.standard.data(forKey: Self.channelsKey)
            .flatMap { try? JSONDecoder().decode([TGChannel].self, from: $0) } ?? []
    }

    private func saveChannels() {
        if let data = try? JSONEncoder().encode(channels) { UserDefaults.standard.set(data, forKey: Self.channelsKey) }
    }

    func channel(_ username: String) -> TGChannel? { channels.first { $0.id == username.lowercased() } }

    @discardableResult func add(_ raw: String) async -> String? {
        guard let name = TGChannel.normalize(raw) else { return L10n.text("Enter a channel name like @durov or a t.me link.") }
        if channel(name) != nil { return L10n.text("The channel is already in the list.") }
        let landing = try? await client.landing(name)
        var c = landing ?? TGChannel(username: name)
        c.username = name
        channels.append(c)
        saveChannels()
        await load(name, older: false)
        selected = name
        return nil
    }

    func remove(_ c: TGChannel) {
        channels.removeAll { $0.id == c.id }
        merged[c.id] = nil
        cursors[c.id] = nil
        notices[c.id] = nil
        if selected == c.id { selected = nil }
        saveChannels()
        rebuild()
    }

    /// Re-reads the newest page of every channel (a fresh session: links expire anyway).
    func refresh() async {
        guard !busy else { return }
        busy = true
        error = nil
        merged = [:]
        cursors = [:]
        let names = channels.map(\.username)
        for n in names { await load(n, older: false) }
        busy = false
    }

    private var readingTargets: [String] {
        selected != nil ? [selected!] : channels.map(\.username)
    }

    /// Reads older pages of every channel that still has them.
    func loadMore() async {
        guard !loadingMore, !busy, hasMore else { return }
        loadingMore = true
        let names = readingTargets.filter { (cursors[$0.lowercased()] ?? nil) != nil }
        for n in names { await load(n, older: true) }
        loadingMore = false
    }

    var hasMore: Bool { readingTargets.contains { (cursors[$0.lowercased()] ?? nil) != nil } }

    private func load(_ username: String, older: Bool) async {
        let key = username.lowercased()
        let before = older ? (cursors[key] ?? nil) : nil
        if older, before == nil { return }   // already at the channel's start
        do {
            let page = try await client.page(username, before: before)
            let existing = merged[key] ?? []
            let seen = Set(existing.map(\.id))
            merged[key] = existing + page.posts.filter { !seen.contains($0.id) }
            cursors[key] = page.before
            notices[key] = nil
            if let info = page.info, let i = channels.firstIndex(where: { $0.id == key }) {
                channels[i].title = info.title
                channels[i].avatar = info.avatar
                channels[i].subscribers = info.subscribers
                channels[i].about = info.about
                channels[i].previewUnavailable = nil
                saveChannels()
            }
            rebuild()
        } catch let TGError.previewDisabled(name, why) {
            notices[name.lowercased()] = why
            if let i = channels.firstIndex(where: { $0.id == name.lowercased() }) {
                channels[i].previewUnavailable = why
                saveChannels()
            }
            merged[name.lowercased()] = nil
            rebuild()
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func rebuild() {
        let list = readingTargets
        var posts: [TGPost] = []
        for name in list { posts += merged[name.lowercased()] ?? [] }
        // Across channels there is no global order: newest first, undated service posts last.
        posts.sort { ($0.date ?? .distantPast, $0.msgId) > ($1.date ?? .distantPast, $1.msgId) }
        var out: [Entry] = []
        var blocked = 0
        for p in posts {
            let ad = channel(p.channel)?.adBlock ?? true
            let verdict = TGFilter.verdict(p, adBlock: ad)
            if verdict.blocked { blocked += 1 }
            let video = p.media.first { $0.video != nil && ($0.kind == .video || $0.kind == .gif) }
            if video != nil || !verdict.blocked {
                out.append(Entry(post: p, video: video, blocked: verdict.blocked, reason: verdict.reason))
            }
        }
        entries = out
        blockedCount = blocked
    }

    /// Opens a post's video: the preview's links expire, so fetch the post again for a fresh token
    /// first (falls back to the cached link when Telegram is unreachable).
    func playable(_ entry: Entry) async -> Channel? {
        guard entry.video != nil else { return nil }
        var link = entry.video?.video
        if let fresh = try? await client.post(entry.post.channel, entry.post.msgId) {
            link = fresh?.media.first(where: { $0.video != nil && ($0.kind == .video || $0.kind == .gif) })?.video ?? link
        }
        guard let link, let url = URL(string: link) else { return nil }
        let name = channel(entry.post.channel)?.displayName ?? "@" + entry.post.channel
        return Channel(name: entry.title, group: name, url: url, headers: TGWeb.mediaHeaders)
    }
}

struct TelegramView: View {
    @State private var store = TelegramStore.shared
    @Environment(Store.self) private var app
    @State private var showingAdd = false

    var body: some View {
        Group {
            if store.channels.isEmpty {
                TelegramWelcome()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                        TelegramChannelBar(showingAdd: $showingAdd)
                        if !store.notices.isEmpty {
                            ForEach(store.noticeLines, id: \.self) { line in
                                Label(line, systemImage: "eye.slash")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        if let error = store.error {
                            EmptyResults(symbol: "wifi.exclamationmark", title: L10n.text("Telegram could not be reached"), message: error)
                        } else if store.entries.isEmpty {
                            if store.busy {
                                ProgressView().frame(maxWidth: .infinity).padding(Layout.sectionSpacing)
                            } else {
                                EmptyResults(symbol: "paperplane", title: L10n.text("No videos yet"),
                                             message: L10n.text("The channel has no posts with videos, or its preview is off."))
                            }
                        } else {
                            TelegramFeed()
                        }
                    }
                    .padding(.vertical, Layout.gutter)
                    .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
                }
            }
        }
        .background { Backdrop() }
        .tabTitle(L10n.text("Telegram"))
        .task { if store.entries.isEmpty, !store.channels.isEmpty { await store.refresh() } }
        .refreshable { await store.refresh() }
        #if !os(tvOS)
        .toolbar {
            ToolbarItemGroup {
                Button { showingAdd = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel(L10n.text("Add Channel"))
            }
        }
        #endif
        .sheet(isPresented: $showingAdd) { TelegramAddChannel() }
    }
}

/// Nothing subscribed yet.
private struct TelegramWelcome: View {
    @State private var showingAdd = false
    #if os(tvOS)
    private let icon: CGFloat = 132, titleSize: CGFloat = 46, text: CGFloat = 28, width: CGFloat = 960
    #else
    private let icon: CGFloat = 84, titleSize: CGFloat = 24, text: CGFloat = 15, width: CGFloat = 440
    #endif
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: icon * 0.42, weight: .bold)).foregroundStyle(Brand.accent)
                .frame(width: icon, height: icon).background(Brand.accent.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
            Text(L10n.text("Read Telegram Channels")).font(.system(size: titleSize, weight: .bold))
            Text(L10n.text("Follow public channels and play the videos they post — no Telegram account needed. Public channels with the web preview on only."))
                .font(.system(size: text)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: width)
            Button { showingAdd = true } label: { Label(L10n.text("Add Channel"), systemImage: "plus") }
                .controlButton(prominent: true).padding(.top, 10)
        }
        .padding(Layout.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tvFocusSection()
        .sheet(isPresented: $showingAdd) { TelegramAddChannel() }
    }
}

/// The channel switcher: All + one chip per channel.
private struct TelegramChannelBar: View {
    private let store = TelegramStore.shared
    @Binding var showingAdd: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                chip(nil, label: L10n.text("All"))
                ForEach(store.channels) { c in
                    chip(c.id, label: c.displayName)
                        .contextMenu {
                            Button(role: .destructive) { store.remove(c) } label: {
                                Label(L10n.text("Remove"), systemImage: "trash")
                            }
                        }
                }
                Button { showingAdd = true } label: { Label(L10n.text("Add Channel"), systemImage: "plus") }
                    .controlButton()
            }
            .padding(.horizontal, Layout.gutter)
        }
    }

    private func chip(_ id: String?, label: String) -> some View {
        Button { store.selected = id } label: {
            Text(label).font(.footnote.weight(store.selected == id ? .bold : .regular)).lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(store.selected == id ? Brand.accent.opacity(0.22) : Color.primary.opacity(0.06),
                            in: Capsule())
        }
        .controlButton()
    }
}

private struct TelegramFeed: View {
    @State private var store = TelegramStore.shared
    @Environment(Store.self) private var app

    var body: some View {
        LazyVGrid(columns: Layout.cardColumns, spacing: Layout.gridRowSpacing) {
            ForEach(store.entries.filter { !$0.blocked }) { entry in
                if entry.video != nil {
                    Button {
                        Task {
                            if let channel = await store.playable(entry) { app.playing = channel }
                        }
                    } label: { TelegramCard(entry: entry) }.cardButton()
                }
            }
            if store.hasMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .task { await store.loadMore() }
            }
        }
        .padding(.horizontal, Layout.gutter)
        if store.blockedCount > 0 {
            Text(L10n.text("%lld blocked post(s)", store.blockedCount))
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.horizontal, Layout.gutter)
        }
    }
}

private struct TelegramCard: View {
    let entry: TelegramStore.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay {
                    PosterImage(url: URL(string: entry.video?.thumb ?? ""), headers: TGWeb.mediaHeaders, symbol: "paperplane")
                }
                .posterClip(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .coverOverlay(alignment: .bottomTrailing) {
                    if let d = entry.video?.duration, d > 0 {
                        Text(clock(d)).font(.caption2.weight(.semibold))
                            .foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 3)
                            .glassSurface(.regular.tint(.black.opacity(0.45)), in: Capsule()).padding(8)
                    }
                }
            Text(entry.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .lineLimit(2).truncationMode(.tail).cardCaption()
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var caption: String {
        var parts = [TelegramStore.shared.channel(entry.post.channel)?.displayName ?? "@" + entry.post.channel]
        if let date = entry.post.date {
            parts.append(date.formatted(date: .abbreviated, time: .omitted))
        }
        if !entry.post.views.isEmpty { parts.append(entry.post.views) }
        return parts.joined(separator: " · ")
    }
    private func clock(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
}

/// The add-channel form: a name, `@name`, `t.me/name` or a full `t.me/s/` link.
private struct TelegramAddChannel: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = TelegramStore.shared
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L10n.text("durov, @durov or https://t.me/durov"), text: $text)
                        .onSubmit { Task { await add() } }
                } header: {
                    Text(L10n.text("Public channel"))
                } footer: {
                    Text(L10n.text("Only public channels with the web preview on can be read here — no Telegram account needed."))
                }
                if let error {
                    Section { Text(error).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle(L10n.text("Add Channel"))
            #if os(tvOS)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Done")) { dismiss() } } }
            #else
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else { Button(L10n.text("Add")) { Task { await add() } } }
                }
            }
            #endif
        }
    }

    private func add() async {
        guard !busy, !text.isEmpty else { return }
        busy = true
        error = await store.add(text)
        busy = false
        if error == nil { dismiss() }
    }
}
