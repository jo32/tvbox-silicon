import SwiftUI
import TVCore

/// One article as plain-text paragraphs (#6035): the feed's own text, with no web view, so it
/// reads the same on Apple TV (which has none) as on iPhone and Mac. The original article is a
/// link out where the platform can open one, and its address on tvOS.
struct FeedReaderView: View {
    let article: FeedArticle
    let feedTitle: String
    /// Worked out once: stripping the article's HTML on every redraw would stutter scrolling.
    private let paragraphs: [String]
    @State private var store = FeedStore.shared
    @Environment(\.openURL) private var openURL

    init(article: FeedArticle, feedTitle: String) {
        self.article = article
        self.feedTitle = feedTitle
        paragraphs = article.item.paragraphs
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                Text(article.item.title.isEmpty ? L10n.text("Untitled Article") : article.item.title)
                    .font(.system(size: store.fontSize + 8, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                if !meta.isEmpty {
                    Text(meta).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                controls
                Divider()
                if paragraphs.isEmpty {
                    Text(L10n.text("This article has no text in the feed."))
                        .font(.system(size: store.fontSize)).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph)
                            .font(.system(size: store.fontSize))
                            .lineSpacing(store.fontSize * 0.45)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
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
        .onAppear { if !article.read { store.setRead(true, article: article) } }
    }

    /// Text size, in the page so the remote reaches it too; the size is remembered (`FeedStore`).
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

    private var meta: String {
        var parts = [feedTitle]
        if let author = article.item.author, !author.isEmpty { parts.append(author) }
        if let date = article.item.published ?? article.item.updated {
            parts.append(date.formatted(date: .abbreviated, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }
}
