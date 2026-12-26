import SwiftUI
import TVCore

/// One article as plain-text paragraphs (#6035): the feed's own text, with no web view, so it
/// reads the same on Apple TV (which has none) as on iPhone and Mac. The original article is a
/// link out where the platform can open one, and its address on tvOS.
struct FeedReaderView: View {
    let article: FeedArticle
    let feedTitle: String
    /// The article's text, read from the feed's file when the page opens (lists hold no full text) and stripped
    /// of its HTML once, off the main thread; let go when the page closes.
    @State private var paragraphs: [String]?
    @State private var store = FeedStore.shared
    @Environment(\.openURL) private var openURL

    init(article: FeedArticle, feedTitle: String) {
        self.article = article
        self.feedTitle = feedTitle
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                Text(article.item.title.isEmpty ? L10n.text("Untitled Article") : article.item.title)
                    .font(.system(size: store.fontSize + 8, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                #if os(tvOS)
                if !meta.isEmpty {
                    Text(meta).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                controls
                #else
                // The byline, with the text size at its end in one small control.
                HStack(alignment: .center, spacing: 12) {
                    Text(meta).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    textSizeControl
                }
                #endif
                Divider()
                if let paragraphs, paragraphs.isEmpty {
                    Text(L10n.text("This article has no text in the feed."))
                        .font(.system(size: store.fontSize)).foregroundStyle(.secondary)
                } else if let paragraphs {
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph)
                            .font(.system(size: store.fontSize))
                            .lineSpacing(store.fontSize * 0.45)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
                }
                Divider()
                // Read to the end: keep it, or leave it for later, without going back to the list (#6881).
                actions
                if let link = article.item.link {
                    Divider()
                    #if os(tvOS)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("Original Article")).font(.subheadline.weight(.semibold))
                        Text(link.absoluteString).font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    #else
                    Button { openURL(link) } label: {
                        Label(L10n.text("Open Original Article"), systemImage: "arrow.up.right.square")
                    }
                    .controlButton()
                    #endif
                }
            }
            .padding(Layout.gutter)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        .screenTitle(feedTitle)
        .onAppear { if !store.isRead(article) { store.setRead(true, article: article) } }
        .task(id: article.id) {
            let feed = article.feed, id = article.item.id, summary = article.item.summary
            paragraphs = await Task.detached(priority: .userInitiated) {
                await FeedLibrary.shared.paragraphs(of: id, in: feed) ?? summary.map { [$0] } ?? []
            }.value
        }
        .onDisappear { paragraphs = nil }
    }

    #if !os(tvOS)
    /// Text size as one glass capsule, as a reader's text control: a small and a large serif "A" (letters rather than
    /// the textformat symbols, which read 大小 in Chinese, as in the novel reader), one point a press, remembered
    /// (`FeedStore`).
    private var textSizeControl: some View {
        HStack(spacing: 0) {
            sizeStep(-1, glyph: 13, label: L10n.text("Smaller"))
            Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 1, height: 16)
            sizeStep(1, glyph: 19, label: L10n.text("Larger"))
        }
        .glassSurface(.regular, in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .contain)
    }

    private func sizeStep(_ delta: Double, glyph: CGFloat, label: String) -> some View {
        let next = store.fontSize + delta
        let allowed = FeedStore.fontRange.contains(next)
        return Button { store.fontSize = next } label: {
            Text(verbatim: "A").font(.system(size: glyph, weight: .medium, design: .serif))
                .frame(width: 40, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(allowed ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        .disabled(!allowed)
        .accessibilityLabel(label)
        .help(label)
        .accessibilityIdentifier(delta < 0 ? "feed.reader.smaller" : "feed.reader.larger")
    }
    #endif

    /// Text size on Apple TV, in the page so the remote reaches it; the size is remembered (`FeedStore`).
    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                store.fontSize = max(FeedStore.fontRange.lowerBound, store.fontSize - 1)
            } label: {
                Image(systemName: "textformat.size.smaller")
            }
            .disabled(store.fontSize <= FeedStore.fontRange.lowerBound)
            .accessibilityLabel(L10n.text("Smaller"))
            Button {
                store.fontSize = min(FeedStore.fontRange.upperBound, store.fontSize + 1)
            } label: {
                Image(systemName: "textformat.size.larger")
            }
            .disabled(store.fontSize >= FeedStore.fontRange.upperBound)
            .accessibilityLabel(L10n.text("Larger"))
            Spacer(minLength: 0)
        }
        .controlButton()
        .tvFocusSection()
    }

    /// Star and Mark as Unread, as the list's menu has them. Opening the article marked it read already.
    private var actions: some View {
        let starred = store.isStarred(article), read = store.isRead(article)
        return HStack(spacing: 12) {
            Button { store.setStarred(!starred, article: article) } label: {
                Label(starred ? L10n.text("Unstar") : L10n.text("Star"), systemImage: starred ? "star.fill" : "star")
            }
            .accessibilityIdentifier("feed.reader.star")
            Button { store.setRead(!read, article: article) } label: {
                Label(read ? L10n.text("Mark as Unread") : L10n.text("Mark as Read"), systemImage: read ? "circle" : "checkmark.circle")
            }
            .accessibilityIdentifier("feed.reader.unread")
            Spacer(minLength: 0)
        }
        .controlButton()
        .tvFocusSection()
    }

    private var meta: String {
        var parts = [feedTitle]
        if let author = article.item.author, !author.isEmpty { parts.append(author) }
        if let date = article.item.published ?? article.item.updated {
            parts.append(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.locale)))
        }
        return parts.joined(separator: " · ")
    }
}
