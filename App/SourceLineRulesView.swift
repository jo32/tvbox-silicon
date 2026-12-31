import SwiftUI
import TVCore

extension SourceLineRules {
    /// The drive order and Hide Fast Lines a source's lines follow: its own rule, else the app's settings.
    func resolved(for client: CatalogClient, order: [PreferredCloudLine], hideFast: Bool) -> SourceLineRule {
        rule(for: client.site, origin: client.origin) ?? SourceLineRule(order: order, hideFast: hideFast)
    }
}

extension Site {
    /// Only a source that runs a script or a plugin lists a line per cloud drive.
    var mayListDriveLines: Bool { (type == 3 || type == 4) && !isBilibili && !isTelegram }
}

/// A source's Cloud Drive Lines (#7563): its own drive order and Hide Fast Lines, on every device.
struct SourceLineRulePage: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let site: Site
    let origin: URL

    private var rule: SourceLineRule? { store.sourceLines.rule(for: site, origin: origin) }
    private func set(_ rule: SourceLineRule?) {
        withAnimation(ContinuousMotion.rows) { store.sourceLines.set(rule, for: site, origin: origin) }
    }
    /// Starts from what the source follows now, so nothing changes until something is moved.
    private var followsApp: Binding<Bool> {
        Binding(get: { rule == nil }, set: {
            set($0 ? nil : SourceLineRule(order: PreferredCloudLine.currentOrder(), hideFast: PlaybackLineFilter.isHideFast()))
        })
    }
    private var hidesFast: Binding<Bool> {
        Binding(get: { rule?.hideFast ?? false }, set: { set(SourceLineRule(order: rule?.order ?? [], hideFast: $0)) })
    }
    private func save(_ order: [PreferredCloudLine]) { set(SourceLineRule(order: order, hideFast: rule?.hideFast ?? false)) }
    private var note: String {
        L10n.text("Turn this off to give this source its own drive order. iCloud sync brings it to your other devices.")
    }

    #if os(tvOS)
    var body: some View {
        TVSettingsListPage(symbol: "cloud", title: L10n.text("Cloud Drive Lines"), subtitle: site.name) {
            TVSettingsSection(footer: note) {
                TVSettingsToggle(title: L10n.text("Use App Settings"), isOn: followsApp)
                    .accessibilityIdentifier("sourceLines.followsApp")
            }
            if let rule {
                TVSettingsSection(title: L10n.text("Priority Order"), footer: L10n.text("Select a drive to put it first.")) {
                    ForEach(rule.order + PreferredCloudLine.drives.filter { !rule.order.contains($0) }, id: \.self) { drive in
                        let place = rule.order.firstIndex(of: drive)
                        TVSettingsAction(title: drive.title, value: place.map { String($0 + 1) }) {
                            save([drive] + rule.order.filter { $0 != drive })
                        }
                        .accessibilityIdentifier("sourceLines." + drive.rawValue)
                    }
                }
                TVSettingsSection {
                    TVSettingsToggle(title: L10n.text("Hide Fast Lines"), isOn: hidesFast)
                }
            }
        }
        .screenBackdrop()
    }
    #else
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(L10n.text("Use App Settings"), isOn: followsApp)
                        .accessibilityIdentifier("sourceLines.followsApp")
                } footer: { Text(note) }
                if let rule {
                    CloudLineOrderSections(order: rule.order, save: save)
                    Section { Toggle(L10n.text("Hide Fast Lines"), isOn: hidesFast) }
                }
            }
            .navigationTitle(L10n.text("Cloud Drive Lines"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
    #endif
}

#if os(tvOS)
/// Apple TV's source page has no More menu: this sits beside the source's name.
struct SourceLineRuleButton: View {
    @Environment(Store.self) private var store
    let site: Site
    let origin: URL
    @State private var open = false
    var body: some View {
        Button { open = true } label: { Label(L10n.text("Cloud Drive Lines"), systemImage: "arrow.up.arrow.down").font(.system(size: 24, weight: .medium)) }
            .appControlSize(.small)
            .accessibilityIdentifier("source.lines." + site.key)
            .fullScreenCover(isPresented: $open) { SourceLineRulePage(site: site, origin: origin).environment(store) }
    }
}
#else
/// Drives in priority order, and the ones left out: for the whole app (Settings › Playback) and for one source.
struct CloudLineOrderSections: View {
    let order: [PreferredCloudLine]
    let save: ([PreferredCloudLine]) -> Void

    private func change(_ edit: (inout [PreferredCloudLine]) -> Void) {
        var next = order
        edit(&next)
        withAnimation(ContinuousMotion.rows) { save(next) }
    }

    var body: some View {
        if !order.isEmpty {
            Section(L10n.text("Priority Order")) {
                ForEach(Array(order.enumerated()), id: \.element) { index, drive in
                    HStack(spacing: 12) {
                        Text("\(index + 1).").foregroundStyle(.secondary).monospacedDigit()
                        Text(drive.title)
                        Spacer(minLength: 8)
                        Button { change { $0.swapAt(index, index - 1) } } label: { MenuIcon.image("arrow.up") }
                            .buttonStyle(.borderless)
                            .disabled(index == 0)
                            .accessibilityLabel(L10n.text("Move Up"))
                        Button { change { $0.swapAt(index, index + 1) } } label: { MenuIcon.image("arrow.down") }
                            .buttonStyle(.borderless)
                            .disabled(index == order.count - 1)
                            .accessibilityLabel(L10n.text("Move Down"))
                        Button(role: .destructive) { change { $0.remove(at: index) } } label: { MenuIcon.image("minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L10n.text("Remove"))
                    }
                }
                .onMove { offsets, destination in change { $0.move(fromOffsets: offsets, toOffset: destination) } }
            }
        }
        let remaining = PreferredCloudLine.drives.filter { !order.contains($0) }
        if !remaining.isEmpty {
            Section(L10n.text("Other Drives")) {
                ForEach(remaining, id: \.self) { drive in
                    Button { change { $0.append(drive) } } label: {
                        HStack {
                            Text(drive.title).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "plus.circle").foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
#endif
