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
    let add: (SourceFolder) -> Void
    let rename: (SourceFolder) -> Void
    var body: some View {
        Button { add(folder) } label: { Label(L10n.text("Add Sources…"), menuIcon: "plus") }
            .accessibilityIdentifier("sources.group.add")
        Button { rename(folder) } label: { Label(L10n.text("Rename Group…"), menuIcon: "pencil") }
        // Deleting a group loses nothing: its sources go back to their subscriptions, so it asks no question.
        Button(role: .destructive) { withAnimation(.smooth) { store.sourceFolders.delete(folder.id) } } label: {
            Label(L10n.text("Delete Group"), menuIcon: "trash")
        }
    }
}

/// 批次選擇來源；只有按下加入才會移動，取消不會變更資料夾。
struct SourceFolderPicker: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  let folder: SourceFolder
  @State private var selected = Set<String>()
  @State private var query = ""

  private var groups: [SourceGroup] {
    guard let config = store.subscription, let target = store.sourceFolders.folder(id: folder.id) else { return [] }
    let alreadyAdded = Set(target.keys)
    var seen = Set<String>()
    return store.sourceGroups(includeHidden: false).compactMap { group in
      var group = group
      group.sites = group.sites.filter { site in
        let key = SourceFolders.key(site, origin: config.origin)
        return !alreadyAdded.contains(key) && seen.insert(key).inserted
      }
      return group.sites.isEmpty ? nil : group
    }
  }

  private func key(_ site: Site) -> String {
    guard let origin = store.subscription?.origin else { return "" }
    return SourceFolders.key(site, origin: origin)
  }

  private var shown: [SourceGroup] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return groups }
    return groups.compactMap { group in
      var group = group
      group.sites = group.sites.filter { $0.name.localizedCaseInsensitiveContains(needle) }
      return group.sites.isEmpty ? nil : group
    }
  }

  var body: some View {
    let visible = shown.flatMap(\.sites).map(key)
    let allSelected = !visible.isEmpty && visible.allSatisfy { selected.contains($0) }
    let singleSources = SubscriptionFiling.singleSourceKeys(entries: store.subscriptions, documents: store.documents)
    let visibleSingles = visible.filter { singleSources.contains($0) }
    NavigationStack {
      List {
        Section {
          Text(L10n.text("Sources in another group will be moved. Hidden sources stay hidden."))
            .foregroundStyle(.secondary)
          TextField(L10n.text("Find a source"), text: $query)
            .accessibilityIdentifier("sources.group.picker.search")
          HStack {
            Button(L10n.text(allSelected ? "Deselect All" : "Select All")) {
              if allSelected { selected.subtract(visible) } else { selected.formUnion(visible) }
            }
            .disabled(visible.isEmpty)
            .accessibilityIdentifier("sources.group.picker.selectAll")
            Button(L10n.text("Select Single-Source Subscriptions")) {
              selected.formUnion(visibleSingles)
            }
            .disabled(visibleSingles.isEmpty)
            .accessibilityIdentifier("sources.group.picker.selectSingles")
          }
          .buttonStyle(.bordered)
        }
        if shown.isEmpty {
          Text(L10n.text("No sources available"))
            .foregroundStyle(.secondary)
        }
        ForEach(shown) { group in
          Section(L10n.text(group.title)) {
            ForEach(group.sites, id: \.id) { site in
              let id = key(site)
              let checked = selected.contains(id)
              Button {
                if checked { selected.remove(id) } else { selected.insert(id) }
              } label: {
                HStack {
                  Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                  Text(site.name)
                  Spacer()
                }
                .contentShape(Rectangle())
              }
              .accessibilityAddTraits(checked ? [.isSelected] : [])
              .accessibilityIdentifier("sources.group.picker." + site.key)
            }
          }
        }
      }
      .navigationTitle(L10n.text("Add Sources to %@", folder.name))
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(L10n.text("Cancel")) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.text("Add")) { addSelected() }
            .disabled(selected.isEmpty || store.sourceFolders.folder(id: folder.id) == nil)
            .accessibilityIdentifier("sources.group.picker.add")
        }
      }
    }
    #if os(macOS)
    .frame(minWidth: 480, minHeight: 450)
    #endif
  }

  private func addSelected() {
    guard let config = store.subscription else { return }
    let sites = groups.flatMap(\.sites).filter { selected.contains(key($0)) }
    withAnimation(.smooth) { store.sourceFolders.move(sites, origin: config.origin, to: folder.id) }
    dismiss()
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
        naming = nil
    }
}

extension View {
    func sourceFolderNaming(_ naming: Binding<SourceFolderNaming?>) -> some View {
        modifier(SourceFolderNamer(naming: naming))
    }
}
