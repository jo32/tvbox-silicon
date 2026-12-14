import SwiftUI
import TVCore

// MARK: The viewer's own source groups (#3670)

extension Store {
    /// The viewer's group a source is in.
    func sourceFolder(of site: Site) -> SourceFolder? {
        subscription.flatMap { sourceFolders.folder(containing: site, origin: $0.origin) }
    }

    /// Into the group `id`, or back to its subscription's group for nil.
    func moveSource(_ site: Site, toFolder id: String?) {
        guard let config = subscription else { return }
        withAnimation(.smooth) { sourceFolders.move(site, origin: config.origin, to: id) }
    }

    @discardableResult
    func newSourceFolder(named name: String, with site: Site?) -> String? {
        guard let config = subscription else { return nil }
        return withAnimation(.smooth) { sourceFolders.create(named: name, with: site.map { [$0] } ?? [], origin: config.origin) }
    }

    /// A subscription whose every source the viewer moved into their own groups: its card gives way to theirs, which
    /// is the point of the groups. Its sources' menus still open it.
    func isFiledAway(_ entry: SubscriptionEntry, groups: [SourceGroup]) -> Bool {
        guard let config = subscription else { return false }
        return SubscriptionFiling.away(entry: entry, groups: groups, document: documents[entry.address],
                                       folders: sourceFolders.folders, folderKey: { SourceFolders.key($0, origin: config.origin) })
    }
}

/// Naming a group: a new one (with the source it was made for) or one being renamed.
enum SourceFolderNaming: Identifiable {
    case new(Site?)
    case rename(SourceFolder)
    var id: String {
        switch self {
        case .new(let site): "new." + (site?.id ?? "")
        case .rename(let folder): "rename." + folder.id
        }
    }
}

/// In a source's menu: the viewer's groups to move it to, a new one, or back to its subscription.
struct SourceFolderMenu: View {
    @Environment(Store.self) private var store
    let site: Site
    /// Asks for a new group's name.
    let newFolder: (Site) -> Void
    var body: some View {
        let current = store.sourceFolder(of: site)
        #if os(tvOS)
        // Apple TV's menus don't nest: one row per group.
        items(current)
        #else
        Menu { items(current) } label: { Label(L10n.text("Move to Group"), menuIcon: "folder") }
            .accessibilityIdentifier("source.group." + site.key)
        #endif
    }

    @ViewBuilder private func items(_ current: SourceFolder?) -> some View {
        ForEach(store.sourceFolders.folders.filter { $0.id != current?.id }) { folder in
            Button { store.moveSource(site, toFolder: folder.id) } label: {
                Label(L10n.text("Move to “%@”", folder.name), menuIcon: "folder")
            }
        }
        Button { newFolder(site) } label: { Label(L10n.text("New Group…"), menuIcon: "folder.badge.plus") }
            .accessibilityIdentifier("source.newGroup." + site.key)
        if current != nil {
            Button { store.moveSource(site, toFolder: nil) } label: {
                Label(L10n.text("Remove from Group"), menuIcon: "folder.badge.minus")
            }
        }
    }
}

/// Rename and Delete for a group, in its card's or chip's menu.
struct SourceFolderActions: View {
    @Environment(Store.self) private var store
    let folder: SourceFolder
    let rename: (SourceFolder) -> Void
    var body: some View {
        Button { rename(folder) } label: { Label(L10n.text("Rename Group…"), menuIcon: "pencil") }
        // Deleting a group loses nothing: its sources go back to their subscriptions, so it asks no question.
        Button(role: .destructive) { withAnimation(.smooth) { store.sourceFolders.delete(folder.id) } } label: {
            Label(L10n.text("Delete Group"), menuIcon: "trash")
        }
    }
}

/// The alert that names a new group or renames one.
struct SourceFolderNamer: ViewModifier {
    @Environment(Store.self) private var store
    @Binding var naming: SourceFolderNaming?
    @State private var name = ""
    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
                TextField(L10n.text("Name"), text: $name)
                    .onChange(of: name) { _, value in
                        if value.count > SourceFolders.maxNameLength { name = String(value.prefix(SourceFolders.maxNameLength)) }
                    }
                Button(L10n.text("Cancel"), role: .cancel) {}
                Button(L10n.text(isNew ? "Create" : "Rename"), action: commit)
            } message: {
                if isNew { Text(L10n.text("Sources you add one at a time can share a group instead of each having their own.")) }
            }
            .onChange(of: naming?.id) {
                if case .rename(let folder) = naming { name = folder.name } else { name = "" }
            }
    }

    private var isNew: Bool { if case .new = naming { true } else { false } }
    private var title: String { L10n.text(isNew ? "New Group" : "Rename Group") }

    private func commit() {
        switch naming {
        case .new(let site): store.newSourceFolder(named: name, with: site)
        case .rename(let folder): store.sourceFolders.rename(folder.id, to: name)
        case nil: break
        }
    }
}

extension View {
    func sourceFolderNaming(_ naming: Binding<SourceFolderNaming?>) -> some View {
        modifier(SourceFolderNamer(naming: naming))
    }
}

// MARK: Filing scripts imported one at a time (#4408)

/// The lone scripts just imported, waiting for the viewer to choose a group at the window root.
struct PendingSourceFiling: Identifiable {
    let sites: [Site]
    /// Fresh each import, so importing the same script again still opens a sheet.
    let id = UUID().uuidString
}

/// Offered after importing lone `.py`/`.js`/`.yxjs` spiders: one group for all of them, a new one, or leave them
/// as the separate cards they would otherwise be. Every source stays individually manageable from the group's page.
struct SourceFilingSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let filing: PendingSourceFiling
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(L10n.text("Imported %lld sources. Each would otherwise be its own card on Sources; a group keeps them together and you can still manage them one by one.", filing.sites.count))
                        .font(LibraryFont.footnote).foregroundStyle(.secondary)
                }
                if !store.sourceFolders.folders.isEmpty {
                    Section(L10n.text("Move to Group")) {
                        ForEach(store.sourceFolders.folders) { folder in
                            Button { file(in: folder.id); finish() } label: {
                                Label(folder.name, systemImage: "folder")
                            }
                        }
                    }
                }
                Section {
                    Button { naming = true } label: { Label(L10n.text("New Group…"), systemImage: "folder.badge.plus") }
                }
                Section {
                    Button(L10n.text("Keep Them Separate"), role: .cancel) { finish() }
                }
            }
            .navigationTitle(L10n.text("File Imported Sources"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .alert(L10n.text("New Group"), isPresented: $naming) {
                TextField(L10n.text("Name"), text: $name)
                    .onChange(of: name) { _, value in
                        if value.count > SourceFolders.maxNameLength { name = String(value.prefix(SourceFolders.maxNameLength)) }
                    }
                Button(L10n.text("Cancel"), role: .cancel) { name = "" }
                Button(L10n.text("Create")) { create(); finish() }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: {
                Text(L10n.text("Sources you add one at a time can share a group instead of each having their own."))
            }
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 320)
        #endif
    }

    /// Clearing the item as well as dismissing keeps a second import from finding the old sheet still up.
    private func finish() {
        store.pendingFiling = nil
        dismiss()
    }

    /// A source the viewer files away has to be shown: `SourceGroups.make` puts hidden sources in Hidden, not in
    /// their group, so a freshly imported script that was hidden (e.g. by the not-working check) would fill no card.
    private func unhide() {
        guard let origin = store.subscription?.origin else { return }
        store.hiddenSources.setHidden(filing.sites, origin: origin, hidden: false)
    }

    private func file(in id: String) {
        guard let origin = store.subscription?.origin else { return }
        unhide()
        withAnimation(.smooth) { store.sourceFolders.move(filing.sites, origin: origin, to: id) }
    }

    @discardableResult
    private func create() -> String? {
        guard let origin = store.subscription?.origin else { return nil }
        unhide()
        let id = withAnimation(.smooth) { store.sourceFolders.create(named: name, with: filing.sites, origin: origin) }
        name = ""
        return id
    }
}
