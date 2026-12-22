import SwiftUI
import TVCore

/// A film watched through several sources (#8581): the poster card shows the furthest unfinished progress,
/// and an expandable list lets the viewer see each source's progress and resume from any one of them.
struct MergedHistoryCard: View {
    @Environment(Store.self) private var store
    @Environment(\.stripDrag) private var drag
    let group: MergedHistoryGroup
    /// Whether the film's records are selected while managing history; nil outside managing.
    var selection: Bool? = nil
    /// Replaces resuming, for managing.
    var action: (() -> Void)? = nil
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HistoryCard(entry: group.preferred, selection: selection, details: true, action: action)
            if action == nil {
                Button {
                    guard drag?.active != true else { return }
                    withAnimation(.smooth(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.stack.3d.up").imageScale(.small)
                        Text(L10n.text("%lld sources", group.sourceCount)).font(.caption.weight(.semibold)).lineLimit(1)
                        Text("·").foregroundStyle(.tertiary)
                        Text(L10n.text("Latest: %@", SourceLabel(group.mostRecent.context.sourceName).text))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").imageScale(.small)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.ultraThinMaterial)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.merge.expand." + group.id)
                .accessibilityAddTraits(expanded ? [.isSelected] : [])
                if expanded {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("Shows the furthest progress by default. Tap a source to resume from it."))
                            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Divider()
                        ForEach(group.sources) { source in
                            sourceRow(source)
                        }
                    }
                    .padding(10)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.ultraThinMaterial)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private func sourceRow(_ source: MergedHistorySource) -> some View {
        Button {
            guard drag?.active != true else { return }
            store.resume(source.entry)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(SourceLabel(source.sourceName).text).font(.caption.weight(.semibold)).lineLimit(1)
                        if source.isMostRecent { badge(L10n.text("Most recent")) }
                        if source.isPreferred { badge(L10n.text("Resume default")) }
                    }
                    Text("\(EpisodeLabels.historyLabel(source.entry.context.episodeName, showsDetails: false)) · \(HistoryFormat.status(source.entry))")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(source.entry.progress.formatted(.percent.precision(.fractionLength(0))))
                    .font(.caption2.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("history.merge.source." + source.id)
    }

    private func badge(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.medium)).lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(Brand.accent.opacity(0.16)))
            .foregroundStyle(Brand.accent)
    }
}
