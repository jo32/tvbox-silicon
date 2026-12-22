import SwiftUI
import TVCore

/// Settings › Subtitle Priority (#8289): the kinds of subtitle in the order automatic picking tries them. Once the
/// viewer changes the order it is saved and used: a video with no subtitle pick remembered for it takes the first
/// track in this order — an embedded track, a source's subtitle file or an mpv track. Reset to Standard turns
/// automatic picking off again and the app keeps its own choice.
struct SubtitlePriorityView: View {
    @StoredSetting(SubtitlePriorityList.key) private var data: Data?
    private var list: SubtitlePriorityList { .decode(data) }
    private var saved: Bool { data != nil }

    private var enabled: [SubtitlePriorityList.Item] { list.items.filter(\.enabled) }
    private var others: [SubtitlePriorityList.Item] { list.items.filter { !$0.enabled } }

    private static let footerKey = "When a video starts and you haven't picked a subtitle for it, the first track in this order is chosen automatically. Drag a kind to move it (press and hold on Apple TV); untick one to leave it out. Reset to Standard turns automatic picking off."

    var body: some View {
        #if os(tvOS)
        SettingsPage(title: L10n.text("Subtitle Priority"), symbol: "list.bullet") {
            TVSettingsSection(title: L10n.text("Priority Order"), footer: L10n.text(Self.footerKey)) {
                ForEach(enabled) { item in row(item).contextMenu { moves(item) } }
            }
            TVSettingsSection(title: L10n.text("Left Out")) {
                ForEach(others) { item in row(item) }
            }
            TVSettingsSection {
                TVSettingsAction(title: L10n.text("Reset to Standard")) { reset() }.disabled(!saved)
            }
        }
        #else
        List {
            Section {
                ForEach(enabled) { item in row(item).contextMenu { moves(item) } }
                    .onMove(perform: move)
            } header: {
                Text(L10n.text("Priority Order"))
            } footer: {
                Text(L10n.text(Self.footerKey))
            }
            Section(L10n.text("Left Out")) {
                ForEach(others) { item in row(item) }
            }
            Section {
                Button(L10n.text("Reset to Standard")) { reset() }
                    .disabled(!saved)
                    .accessibilityIdentifier("subtitlePriority.reset")
            }
        }
        #if os(iOS)
        // The drag handles from the start: the page is for arranging, as Discover's layout and Subtitle Languages are.
        .environment(\.editMode, .constant(.active))
        #endif
        .settingsForm(L10n.text("Subtitle Priority"))
        #endif
    }

    @ViewBuilder private func moves(_ item: SubtitlePriorityList.Item) -> some View {
        let index = enabled.firstIndex(of: item) ?? 0
        Button { step(item, by: -1) } label: { Label(L10n.text("Move Up"), menuIcon: "arrow.up") }
            .disabled(index == 0)
        Button { step(item, by: 1) } label: { Label(L10n.text("Move Down"), menuIcon: "arrow.down") }
            .disabled(index == enabled.count - 1)
    }

    private func row(_ item: SubtitlePriorityList.Item) -> some View {
        Button { toggle(item) } label: {
            #if os(tvOS)
            TVSettingsRowLabel(title: item.kind.title) {
                Image(systemName: "checkmark").font(.system(size: 26, weight: .semibold)).opacity(item.enabled ? 1 : 0)
            }
            #else
            HStack {
                Text(item.kind.title).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Image(systemName: "checkmark").foregroundStyle(.tint).opacity(item.enabled ? 1 : 0)
            }
            .contentShape(Rectangle())
            #endif
        }
        .glassRow()
        .accessibilityAddTraits(item.enabled ? .isSelected : [])
        .accessibilityIdentifier("subtitlePriority." + item.kind.rawValue)
    }

    private func toggle(_ item: SubtitlePriorityList.Item) {
        guard let index = list.items.firstIndex(of: item) else { return }
        var items = list.items
        var changed = items.remove(at: index)
        changed.enabled.toggle()
        // Ticked, it joins the end of the ticked ones; unticked, it leads the others.
        let end = items.firstIndex { !$0.enabled } ?? items.count
        items.insert(changed, at: end)
        save(items)
    }

    private func move(_ offsets: IndexSet, _ destination: Int) {
        var ticked = enabled
        ticked.move(fromOffsets: offsets, toOffset: destination)
        save(ticked + others)
    }

    private func step(_ item: SubtitlePriorityList.Item, by offset: Int) {
        var ticked = enabled
        guard let index = ticked.firstIndex(of: item), ticked.indices.contains(index + offset) else { return }
        ticked.swapAt(index, index + offset)
        save(ticked + others)
    }

    private func save(_ items: [SubtitlePriorityList.Item]) {
        data = try? JSONEncoder().encode(SubtitlePriorityList(items: items))
        NotificationCenter.default.post(name: SubtitlePriorityList.changed, object: nil)
    }

    private func reset() {
        data = nil
        NotificationCenter.default.post(name: SubtitlePriorityList.changed, object: nil)
    }
}
