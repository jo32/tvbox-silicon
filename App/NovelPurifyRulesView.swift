import SwiftUI
import TVCore
import UniformTypeIdentifiers

/// The central place to view, create, reorder, import/export and batch-edit the reader's replacement rules.
/// Reached from the novel reader's Text settings and top bar. All changes go through `NovelPurifyStore` and tell
/// the reader to repurify its already-fetched chapters, so the next page reflects them immediately.
struct NovelPurifyRulesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var rules: [NovelPurifyRule] = NovelPurifyStore.shared.snapshot()
    @State private var draft = NovelPurifyRule()
    @State private var editorIsNew = true
    @State private var showsEditor = false
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var confirmingDelete = false
    @State private var deleteIDs: Set<String> = []
    @State private var notice: String?
    @State private var showsImport = false
    @State private var showsExport = false
    let onChange: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let notice {
                    HStack(alignment: .top, spacing: 10) {
                        Text(notice).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                        Button { self.notice = nil } label: { Image(systemName: "xmark.circle.fill").font(.footnote) }
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.thinMaterial)
                }
                List {
                    if rules.isEmpty {
                        Text(L10n.text("No replacement rules yet. Add one to clean up chapter text."))
                            .font(.footnote).foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                    }
                    ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                        ruleRow(index: index, rule: rule)
                    }
                    #if !os(tvOS)
                    .onMove { offsets, destination in
                        var moved = rules
                        moved.move(fromOffsets: offsets, toOffset: destination)
                        commit(moved)
                    }
                    #endif
                }
                #if os(iOS)
                .listStyle(.insetGrouped)
                #endif
                if selecting {
                    batchBar
                }
            }
            .navigationTitle(L10n.text("Replace & Purify"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if selecting {
                        Button(L10n.text("Done")) { selecting = false; selected = [] }
                    } else {
                        Button(L10n.text("Close")) { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    HStack(spacing: 14) {
                        if !selecting {
                            Button { addRule() } label: { Image(systemName: "plus") }
                                .accessibilityLabel(L10n.text("New Rule"))
                                .accessibilityIdentifier("novel.purify.add")
                            Button { selecting = true } label: { Image(systemName: "checklist") }
                                .accessibilityLabel(L10n.text("Select Rules"))
                                .disabled(rules.isEmpty)
                            #if !os(tvOS)
                            Button { showsImport = true } label: { Image(systemName: "square.and.arrow.down") }
                                .accessibilityLabel(L10n.text("Import Rules"))
                            Button { exportRules() } label: { Image(systemName: "square.and.arrow.up") }
                                .accessibilityLabel(L10n.text("Export Rules"))
                                .disabled(rules.isEmpty)
                            #endif
                        }
                    }
                }
            }
            .tvFullScreen(isPresented: $showsEditor) {
                NovelPurifyRuleEditor(rule: $draft, isNew: editorIsNew, onSave: saveDraft, onCancel: { showsEditor = false })
            }
            .alert(L10n.text("Delete %lld rules?", deleteIDs.count), isPresented: $confirmingDelete) {
                Button(L10n.text("Delete"), role: .destructive) { performDelete(deleteIDs) }
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.text("Deleted rules cannot be restored unless you exported them first."))
            }
            #if !os(tvOS)
            .copyingFileImporter(isPresented: $showsImport, allowedContentTypes: [.json, .plainText]) { result in
                importPicked(result)
            }
            .fileExporter(isPresented: $showsExport, document: NovelPurifyRulesDocument(),
                          contentType: .json, defaultFilename: "novel-purify-rules.json") { result in
                switch result {
                case .success: notice = L10n.text("Rules exported.")
                case .failure(let error): notice = L10n.text("Couldn't export rules: %@", error.localizedDescription)
                }
            }
            #endif
        }
    }

    private func ruleRow(index: Int, rule: NovelPurifyRule) -> some View {
        HStack(spacing: 12) {
            if selecting {
                Button {
                    if selected.contains(rule.id) { selected.remove(rule.id) } else { selected.insert(rule.id) }
                } label: {
                    Image(systemName: selected.contains(rule.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected.contains(rule.id) ? Brand.accent : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Select Rule"))
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(rule.displayName).font(.headline).lineLimit(1)
                    if !rule.group.isEmpty {
                        Text(rule.group).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.tint.opacity(0.15), in: Capsule())
                    }
                    if !rule.enabled { Text(L10n.text("Off")).font(.caption2).foregroundStyle(.secondary) }
                }
                Text(rule.pattern).font(.footnote.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                HStack(spacing: 8) {
                    if rule.usesRegex { Text(L10n.text("Regex")).font(.caption2).foregroundStyle(.secondary) }
                    if rule.appliesToBody { Text(L10n.text("Body")).font(.caption2).foregroundStyle(.secondary) }
                    if rule.appliesToTitle { Text(L10n.text("Title")).font(.caption2).foregroundStyle(.secondary) }
                    if !rule.scope.isEmpty || !rule.excludeScope.isEmpty {
                        Text(L10n.text("Scoped")).font(.caption2).foregroundStyle(.secondary)
                    }
                    Text("#\(index + 1)").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                if selecting {
                    if selected.contains(rule.id) { selected.remove(rule.id) } else { selected.insert(rule.id) }
                } else {
                    edit(rule)
                }
            }
            if !selecting {
                Toggle("", isOn: Binding(
                    get: { rule.enabled },
                    set: { enabled in
                        var updated = rules
                        if let at = updated.firstIndex(where: { $0.id == rule.id }) {
                            updated[at].enabled = enabled
                            commit(updated)
                        }
                    }
                )).labelsHidden()
                #if os(tvOS)
                HStack(spacing: 8) {
                    Button { move(id: rule.id, by: -1) } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0)
                    Button { move(id: rule.id, by: 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(index == rules.count - 1)
                }
                .buttonStyle(.borderless)
                #endif
            }
        }
        .padding(.vertical, 4)
        #if !os(tvOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(L10n.text("Delete"), role: .destructive) {
                deleteIDs = [rule.id]; confirmingDelete = true
            }
        }
        #endif
    }

    private var batchBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button(selected.count == rules.count ? L10n.text("Deselect All") : L10n.text("Select All")) {
                    selected = selected.count == rules.count ? [] : Set(rules.map(\.id))
                }
                Spacer(minLength: 0)
                Text(L10n.text("%lld selected", selected.count)).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button(L10n.text("Turn On")) { setEnabled(true) }.disabled(selected.isEmpty)
                Button(L10n.text("Turn Off")) { setEnabled(false) }.disabled(selected.isEmpty)
                Button(L10n.text("Move Up")) { moveSelected(by: -1) }.disabled(selected.isEmpty)
                Button(L10n.text("Move Down")) { moveSelected(by: 1) }.disabled(selected.isEmpty)
                Button(L10n.text("Delete"), role: .destructive) {
                    deleteIDs = selected; confirmingDelete = true
                }.disabled(selected.isEmpty)
            }
            .buttonStyle(.bordered)
            .font(.caption)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.thinMaterial)
    }

    private func addRule() {
        draft = NovelPurifyRule()
        editorIsNew = true
        showsEditor = true
    }

    private func edit(_ rule: NovelPurifyRule) {
        draft = rule
        editorIsNew = false
        showsEditor = true
    }

    private func saveDraft() {
        guard draft.validationError == nil else { return }
        if editorIsNew {
            rules.append(draft)
        } else if let at = rules.firstIndex(where: { $0.id == draft.id }) {
            rules[at] = draft
        }
        commit(rules)
        showsEditor = false
        notice = nil
    }

    private func commit(_ updated: [NovelPurifyRule]) {
        rules = updated
        NovelPurifyStore.shared.save(updated)
        onChange()
    }

    private func setEnabled(_ enabled: Bool) {
        var updated = rules
        for at in updated.indices where selected.contains(updated[at].id) { updated[at].enabled = enabled }
        commit(updated)
    }

    private func move(id: String, by delta: Int) {
        var updated = rules
        guard let from = updated.firstIndex(where: { $0.id == id }) else { return }
        let target = from + delta
        guard updated.indices.contains(target) else { return }
        updated.swapAt(from, target)
        commit(updated)
    }

    private func moveSelected(by delta: Int) {
        var updated = rules
        let indices = updated.indices.filter { selected.contains(updated[$0].id) }.sorted(by: delta < 0 ? (<) : (>))
        for from in indices {
            let target = from + delta
            guard updated.indices.contains(target), !selected.contains(updated[target].id) else { continue }
            updated.swapAt(from, target)
        }
        commit(updated)
    }

    private func performDelete(_ ids: Set<String>) {
        commit(rules.filter { !ids.contains($0.id) })
        selected.subtract(ids)
        selecting = !selected.isEmpty
        deleteIDs = []
        notice = L10n.text("Deleted %lld rules.", ids.count)
    }

    #if !os(tvOS)
    private func importPicked(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                let outcome = NovelPurifyStore.shared.importData(try Data(contentsOf: url))
                rules = NovelPurifyStore.shared.snapshot()
                onChange()
                if outcome.skipped.isEmpty {
                    notice = L10n.text("Imported %lld rules.", outcome.added)
                } else {
                    let reasons = outcome.skipped.prefix(2).joined(separator: " ")
                    notice = L10n.text("Imported %lld rules. Skipped %lld: %@", outcome.added, outcome.skipped.count, reasons)
                }
            } catch {
                notice = L10n.text("Couldn't read that file: %@", error.localizedDescription)
            }
        case .failure(let error):
            notice = L10n.text("Couldn't import rules: %@", error.localizedDescription)
        }
    }

    private func exportRules() {
        do {
            _ = try NovelPurifyStore.shared.exportData()
            showsExport = true
        } catch {
            notice = L10n.text("Couldn't export rules: %@", error.localizedDescription)
        }
    }
    #endif
}

/// The export document handed to `.fileExporter`.
#if !os(tvOS)
private struct NovelPurifyRulesDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data = (try? NovelPurifyStore.shared.exportData()) ?? Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
#endif

/// The "New / Edit Replacement Rule" form, laid out like the reader's other sheets: one field per row, grouped
/// toggles, and a wide Save button at the bottom.
private struct NovelPurifyRuleEditor: View {
    @Binding var rule: NovelPurifyRule
    let isNew: Bool
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        card {
                            field(L10n.text("Rule Name")) {
                                TextField(L10n.text("Rule Name"), text: $rule.name)
                                    .textFieldStyle(.roundedBorder)
                            }
                            field(L10n.text("Match Content / Regex")) {
                                TextEditor(text: $rule.pattern)
                                    .frame(minHeight: 96)
                                    .font(.footnote.monospaced())
                                    .scrollContentBackground(.hidden)
                                    .padding(8)
                                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                            }
                            Text(L10n.text("Leave Replace With empty to delete ads."))
                                .font(.caption).foregroundStyle(.secondary)
                            field(L10n.text("Replace With")) {
                                TextField(L10n.text("Replacement"), text: $rule.replacement)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                        card {
                            Toggle(L10n.text("Use Regular Expression"), isOn: $rule.usesRegex)
                            Divider()
                            Toggle(L10n.text("Apply to Body"), isOn: $rule.appliesToBody)
                            Divider()
                            Toggle(L10n.text("Apply to Chapter Titles"), isOn: $rule.appliesToTitle)
                        }
                        card {
                            field(L10n.text("Group (Optional)")) {
                                TextField(L10n.text("Group"), text: $rule.group)
                                    .textFieldStyle(.roundedBorder)
                            }
                            field(L10n.text("Scope (Optional)")) {
                                TextField(L10n.text("Book title or source URL"), text: $rule.scope)
                                    .textFieldStyle(.roundedBorder)
                                    #if os(iOS)
                                    .textInputAutocapitalization(.never)
                                    #endif
                                    .disableAutocorrection(true)
                            }
                            Text(L10n.text("Enter full book titles or source URLs; separate multiple values with semicolons."))
                                .font(.caption).foregroundStyle(.secondary)
                            field(L10n.text("Exclude Scope (Optional)")) {
                                TextField(L10n.text("Book title or source URL"), text: $rule.excludeScope)
                                    .textFieldStyle(.roundedBorder)
                                    #if os(iOS)
                                    .textInputAutocapitalization(.never)
                                    #endif
                                    .disableAutocorrection(true)
                            }
                            field(L10n.text("Timeout (ms)")) {
                                HStack(spacing: 10) {
                                    TextField("3000", value: $rule.timeoutMs, format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        #if os(iOS)
                                        .keyboardType(.numberPad)
                                        #endif
                                    Text("ms").foregroundStyle(.secondary)
                                }
                            }
                            Text(L10n.text("How long one rule may run at most."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let error = rule.validationError {
                            Text(error).font(.caption).foregroundStyle(.red)
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 16)
                }
                Button { onSave() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "wand.and.stars")
                        Text(L10n.text("Save"))
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 20).padding(.vertical, 12)
                .accessibilityIdentifier("novel.purify.save")
            }
            .navigationTitle(L10n.text(isNew ? "New Replacement Rule" : "Edit Replacement Rule"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Cancel")) { onCancel() }
                }
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            content()
        }
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func field<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.subheadline.weight(.medium))
            content()
        }
    }
}
