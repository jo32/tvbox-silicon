#if !os(tvOS)
import SwiftUI
import TVCore

/// What a page of comics or books is narrowed to, and what is ticked on it: the comic history and the bookshelf (#10675).
@MainActor @Observable final class ReadingPicks {
    var source: String?
    var time = ReadingHistoryTime.all
    var editing = false
    var selected: Set<String> = []
    #if os(iOS)
    /// When a swipe last selected, so the tap a short one ends in doesn't undo it.
    @ObservationIgnored var lastSwipe = Date.distantPast
    #endif

    var filters: Bool { source != nil || time != .all }
    func showAll() { source = nil; time = .all }
    func finish() { editing = false; selected = [] }
    func toggle(_ id: String) {
        #if os(iOS)
        if Date().timeIntervalSince(lastSwipe) < 0.3 { return }
        #endif
        if !selected.insert(id).inserted { selected.remove(id) }
    }

    func filter<Item>(_ items: [Item], key: (Item) -> String, updated: (Item) -> Date) -> [Item] {
        ReadingHistoryFilter.filter(items, source: source, time: time, key: key, updated: updated)
    }
    /// A tick the filter now hides is taken off, so nothing out of sight is ever deleted.
    func keep(_ ids: [String]) { selected.formIntersection(ids) }
    /// The last title of the chosen source has gone, and its row in the menu with it.
    func keepSource(among keys: [String]) { if let source, !keys.contains(source) { self.source = nil } }
}

extension ReadingHistoryTime {
    var title: String {
        switch self {
        case .all: L10n.text("Any Time")
        case .today: L10n.text("Today")
        case .week: L10n.text("Last 7 Days")
        case .month: L10n.text("Last 30 Days")
        case .earlier: L10n.text("Earlier")
        }
    }
}

/// The rows of a filter menu: when a title was last read, then where it came from.
struct ReadingFilterItems: View {
    @Bindable var picks: ReadingPicks
    let sources: [String]
    let name: (String) -> String
    var body: some View {
        Section(L10n.text("Last Read")) {
            Picker(L10n.text("Last Read"), selection: $picks.time.animation(ContinuousMotion.rows)) {
                ForEach(ReadingHistoryTime.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        }
        // One source is no choice.
        if sources.count > 1 {
            Section(L10n.text("From Source")) {
                Picker(L10n.text("From Source"), selection: $picks.source.animation(ContinuousMotion.rows)) {
                    Text(L10n.text("All Sources")).tag(String?.none)
                    ForEach(sources, id: \.self) { Text(name($0)).tag(Optional($0)) }
                }
                .pickerStyle(.inline).labelsHidden()
            }
        }
    }
}

/// The filter as a button of its own in the bar.
struct ReadingFilterButton: View {
    let picks: ReadingPicks
    let sources: [String]
    let name: (String) -> String
    var body: some View {
        Menu { ReadingFilterItems(picks: picks, sources: sources, name: name) } label: {
            Label(L10n.text("Filter"), toolbarIcon: "line.3.horizontal.decrease")
        }
        .menuIndicator(.hidden)
        .accessibilityIdentifier("reading.filter")
    }
}

/// What the page is narrowed to, over its covers; a tap takes that filter off. Nothing shows without one.
struct ReadingFilterTags: View {
    let picks: ReadingPicks
    let name: (String) -> String
    var body: some View {
        if picks.filters {
            ChipRow {
                HStack(spacing: 8) {
                    if picks.time != .all { tag(picks.time.title, id: "time") { picks.time = .all } }
                    if let source = picks.source { tag(name(source), id: "source") { picks.source = nil } }
                }
            }
            .padding(.horizontal, Layout.gutter)
            .transition(.opacity)
        }
    }
    private func tag(_ title: String, id: String, remove: @escaping () -> Void) -> some View {
        Button { withAnimation(ContinuousMotion.rows) { remove() } } label: {
            HStack(spacing: 6) {
                Text(title).lineLimit(1)
                Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background { Capsule().fill(.primary.opacity(0.08)) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityHint(L10n.text("Removes this filter"))
        .accessibilityIdentifier("reading.filter.tag." + id)
    }
}

/// Select all and delete, floating over the covers, as Playback History has it.
struct ReadingSelectionBar: View {
    let picks: ReadingPicks
    /// What the page shows now: all that Select All reaches.
    let shown: [String]
    let action: String
    let question: String
    let confirm: String
    /// Caching what is ticked, where a page offers it, and whether that is being queued now.
    var caching = false
    var cache: (() -> Void)? = nil
    let delete: () -> Void
    @State private var confirming = false
    var body: some View {
        // A narrow phone has no room for every word: the count beside the trash says the rest.
        ViewThatFits(in: .horizontal) {
            bar(removes: action)
            bar(removes: picks.selected.count.formatted())
        }
        // Outside the two widths, so turning the phone keeps the question on screen.
        .confirmationDialog(question, isPresented: $confirming, titleVisibility: .visible) {
            Button(confirm, role: .destructive, action: delete).accessibilityIdentifier("reading.confirmDelete")
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        .appControlSize(.large)
        .padding(.horizontal, Layout.gutter).padding(.top, 10).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func bar(removes title: String) -> some View {
        let all = !shown.isEmpty && picks.selected.isSuperset(of: shown)
        return GlassGroup(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    if all { picks.selected.subtract(shown) } else { picks.selected.formUnion(shown) }
                } label: {
                    Text(L10n.text(all ? "Deselect All" : "Select All")).lineLimit(1).fixedSize()
                }
                .controlButton().disabled(shown.isEmpty).accessibilityIdentifier("reading.selectAll")
                if let cache {
                    Button(action: cache) {
                        Image(systemName: "arrow.down.circle").opacity(caching ? 0 : 1).overlay { if caching { ProgressView().appControlSize(.small) } }
                    }
                    .controlButton().disabled(picks.selected.isEmpty || caching)
                    .help(L10n.text("Cache")).accessibilityLabel(L10n.text("Cache")).accessibilityIdentifier("reading.cacheSelected")
                }
                Button { confirming = true } label: {
                    Label(title, systemImage: "trash").lineLimit(1).fixedSize().monospacedDigit()
                }
                .controlButton(prominent: true).disabled(picks.selected.isEmpty).accessibilityIdentifier("reading.deleteSelected")
                .accessibilityLabel(action)
            }
        }
    }
}

/// A cover that ticks instead of opening while the page selects. The card under it stays the same view, so pressing
/// Select doesn't make every card anew (#10135).
struct ReadingTick: ViewModifier {
    let picks: ReadingPicks
    let id: String
    let title: String
    func body(content: Content) -> some View {
        let ticked = picks.selected.contains(id)
        content
            .allowsHitTesting(!picks.editing).accessibilityHidden(picks.editing)
            .overlay {
                if picks.editing {
                    Button { picks.toggle(id) } label: {
                        Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                            .font(.title3).foregroundStyle(ticked ? Brand.accent : .secondary)
                            .background(Circle().fill(.thinMaterial).padding(2))
                            .padding(6)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title).accessibilityAddTraits(ticked ? .isSelected : [])
                    .accessibilityIdentifier("reading.select." + id)
                    .transition(.opacity)
                }
            }
    }
}
#endif
