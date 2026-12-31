#if !os(tvOS)
import SwiftUI
import TVCore

/// The measures a comic's and a novel's page share on a wide window (Mac, iPad): one leading edge for everything on it.
enum BookPage {
    /// The widest the page's content gets; past it the margins grow.
    static let widest: CGFloat = 1400
    static func isWide(_ width: CGFloat) -> Bool { width >= 700 }
    static func margin(_ width: CGFloat) -> CGFloat { isWide(width) ? max(40, (width - widest) / 2) : DiscoverLayout.gutter }
    /// The book beside the text, never taller than the window shows.
    static func bookWidth(_ page: CGSize) -> CGFloat { max(150, min(230, page.width * 0.24, (page.height - 130) / 1.5)) }
    /// The facts are a table beside the words when there is room for one and enough to put in it; else a line under the title.
    static func hasFacts(_ page: CGSize, _ facts: [BookFact]) -> Bool { page.width >= 1000 && facts.count > 2 }
    /// How long a line of prose may get.
    static let prose: CGFloat = 780
    #if os(macOS)
    static let title = Font.system(size: 32, weight: .bold), serifTitle = Font.system(size: 32, weight: .bold, design: .serif)
    static let facts = Font.system(size: 14)
    #else
    static let title = Font.system(size: 36, weight: .bold), serifTitle = Font.system(size: 36, weight: .bold, design: .serif)
    static let facts = Font.callout
    #endif
}

/// A wide book page's top: the book, its words beside it, centred on each other so neither leaves a hole, and in a big window
/// the facts as a short table at the far end. The chapters follow under all of it, as wide as the page.
struct BookPageHero<Book: View, Words: View>: View {
    let page: CGSize
    let facts: [BookFact]
    @ViewBuilder let book: (CGFloat) -> Book
    @ViewBuilder let words: Words

    var body: some View {
        HStack(alignment: .center, spacing: page.width < 1000 ? 36 : 52) {
            book(BookPage.bookWidth(page))
            VStack(alignment: .leading, spacing: 0) { words }.frame(maxWidth: .infinity, alignment: .leading)
            if BookPage.hasFacts(page, facts) { BookFactTable(facts: facts).frame(width: 250) }
        }
        .padding(.horizontal, BookPage.margin(page.width)).padding(.top, 26).padding(.bottom, 6)
    }
}

struct BookFact: Identifiable {
    let name: String
    let value: String
    var dot: Color? = nil
    var id: String { name }
}

/// "Status  Ongoing", a line each with hairlines between them.
private struct BookFactTable: View {
    let facts: [BookFact]
    var body: some View {
        VStack(spacing: 0) {
            ForEach(facts.prefix(6).indices, id: \.self) { at in
                HStack(spacing: 8) {
                    Text(facts[at].name).foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    if let dot = facts[at].dot { Circle().fill(dot).frame(width: 7, height: 7) }
                    Text(facts[at].value).fontWeight(.semibold).monospacedDigit()
                }
                .font(BookPage.facts).lineLimit(1).minimumScaleFactor(0.8)
                .frame(height: 42)
                .overlay(alignment: .top) { if at > 0 { Rectangle().fill(.primary.opacity(0.12)).frame(height: 0.5) } }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.primary.opacity(0.06)))
        .accessibilityIdentifier("book.facts")
    }
}

/// Prose cut to a few lines, with More only when there is more; a tap opens and closes it.
struct FoldingText: View {
    let text: String
    var lines = 4
    var font = Font.subheadline
    @State private var expanded = false
    @State private var shown: CGFloat = 0
    @State private var whole: CGFloat = 0
    private var folds: Bool { whole > shown + 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            styled.lineLimit(expanded ? nil : lines).fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                .background(alignment: .top) {
                    if !expanded {
                        styled.fixedSize(horizontal: false, vertical: true).hidden().accessibilityHidden(true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
                    }
                }
            if !expanded, folds { Text(L10n.text("More")).font(font.weight(.semibold)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { toggle() }
        // The tap is the only way to open the prose, so VoiceOver gets the same toggle as an
        // action on the text itself, named for what it does next.
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if expanded || folds {
                Button(L10n.text(expanded ? "Show Less" : "More")) { toggle() }
            }
        }
    }

    private func toggle() {
        if expanded || folds { withAnimation(.smooth) { expanded.toggle() } }
    }

    private var styled: some View {
        Text(text).font(font).lineSpacing(5).foregroundStyle(.primary.opacity(0.8)).frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif

#if os(tvOS)
import SwiftUI
import TVCore

/// Apple TV's top of a comic's or a novel's page: the book, and beside it its title, facts and buttons, over a blur of
/// the cover. No taller than that needs, so the chapters begin on the first screen.
struct TVBookHero<Content: View>: View {
    let cover: CGImage?
    let title: String
    let chapters: Int
    @ViewBuilder let content: Content
    var body: some View {
        HStack(alignment: .center, spacing: 76) {
            MangaBook3D(cover: cover, title: title, width: 350, chapters: chapters, turns: false).opacity(cover == nil ? 0 : 1)
            VStack(alignment: .leading, spacing: 18) { content }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 80).padding(.top, 30).padding(.bottom, 44)
        // Up past the screen's top edge; its foot ends black, as the page under it.
        .background { NovelHeroBackdrop(image: cover, above: 240, showsCover: false).padding(.top, -300).padding(.horizontal, -100) }
        .foregroundStyle(.white)
    }
}
#endif
