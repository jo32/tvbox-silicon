import SwiftUI
import TVCore
import UniformTypeIdentifiers

#if os(iOS)
/// Sources › Layouts: how the player and the app's pages look on iPhone and iPad. The app's own, player layouts of one script
/// (ScriptAssets/player/guide.md) and projects of many (ScriptAssets/layouts/guide.md), one in use at a time.
struct PlayerLayoutsView: View {
    @State private var desk = LayoutDesk()
    @State private var address = ""
    @State private var linking = false
    @State private var choosing = false
    @State private var copied: String?
    @State private var width: CGFloat = 0
    @State private var top: CGFloat = 0
    @State private var past = LayoutTop.rest
    @StoredSetting(NewPlayerControls.key) private var newControls = NewPlayerControls.standard

    @Environment(\.openRoute) private var openRoute
    private var library: PlayerLayoutLibrary { .shared }
    private var shop: LayoutShop { .shared }
    private var current: LayoutPick { library.items.first { $0.id == library.chosen }.map(LayoutPick.mine) ?? .standard }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 38) {
                if width > 0 { LayoutHero(pick: current, desk: desk, width: width, top: top).modifier(LayoutPast(past: $past)) }
                notices
                mine
                if !shop.published.isEmpty { published }
                if !shop.bought.isEmpty { bought }
                if !shop.themes.isEmpty { themes }
                store
                make
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(.container, edges: .top)
        .background { Backdrop() }
        .onGeometryChange(for: CGSize.self) { CGSize(width: $0.size.width, height: $0.safeAreaInsets.top) } action: { width = $0.width; top = max(top, $0.height) }
        .navigationTitle(L10n.text("Layouts")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) { addMenu } }
        .modifier(LayoutBar(past: past))
        .refreshable { await shop.load(again: true) }
        .task { await AccountStore.shared.refresh(); await shop.loadMine() }
        .task { await shop.load() }
        .onChange(of: AccountStore.shared.signedIn) { Task { await shop.loadMine() } }
        .layoutDesk(desk)
        .alert(L10n.text("Layout Address"), isPresented: $linking) {
            TextField("https://…", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("playerLayouts.address")
            Button(L10n.text("Cancel"), role: .cancel) {}
            Button(L10n.text("Add")) { add() }.accessibilityIdentifier("playerLayouts.add")
        } message: { Text(L10n.text("A layout can't use the network, your files or your accounts. A player layout can see the name and cover of what is playing. A page's layout can see your history, favorites, downloads and shelves, but can't send them anywhere.")) }
        .copyingFileImporter(isPresented: $choosing, allowedContentTypes: [.zip] + PlayerLayoutDraft.types) { result in
            desk.run("file") {
                do {
                    guard let url = try result.get().first else { return }
                    let item = try await library.keep(PlayerLayoutLibrary.project(fileAt: url), named: url.deletingPathExtension().lastPathComponent)
                    library.choose(item.id)
                } catch { throw TVError.unsupported(L10n.text("The layout wasn't added. %@", error.localizedDescription)) }
            }
        }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = nil
        }
    }

    // MARK: What is wrong

    @ViewBuilder private var notices: some View {
        let words: (String, Color)? = if let failure = desk.failure { (failure, Brand.rose) }
            else if let failed = library.failure { (L10n.text("The player shows the standard layout. %@", failed), Brand.rose) }
            else if let failed = library.pageFailures.min(by: { $0.key.rawValue < $1.key.rawValue }) { (L10n.text("The page “%@” shows the standard layout. %@", Self.name(failed.key), failed.value), Brand.rose) }
            else if !newControls, library.project?.pages[.player] != nil { (L10n.text("Layouts need New Player Controls, in Settings › Playback."), Brand.amber) }
            else { nil }
        if let words {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(words.1)
                Text(words.0).font(.subheadline).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16).background(words.1.opacity(0.14), in: .rect(cornerRadius: 20, style: .continuous)).padding(.horizontal, 20)
            .accessibilityElement(children: .combine).accessibilityIdentifier("playerLayouts.failure")
        }
    }

    // MARK: Shelves

    private func title(_ words: String) -> some View { Text(words).font(.title2.weight(.bold)).padding(.horizontal, 20).accessibilityAddTraits(.isHeader) }

    private var mine: some View {
        VStack(alignment: .leading, spacing: 14) {
            title(L10n.text("My Layouts"))
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach([.standard] + library.items.map(LayoutPick.mine)) { pick in
                        RouteLink { LayoutDetailPage(pick) } label: { LayoutCard(pick: pick).frame(width: 172) }.buttonStyle(.plain)
                            .contextMenu {
                                if !pick.inUseWhole { Button { desk.use(pick) } label: { Label(L10n.text("Use"), menuIcon: "checkmark") } }
                                LayoutMenu(pick: pick, desk: desk)
                            }
                    }
                    Button { desk.picking = true } label: {
                        VStack(spacing: 12) { Image(systemName: "plus").font(.system(size: 30, weight: .medium)); Text(L10n.text("New Project")).font(.headline) }
                            .frame(width: 172, height: 268).background(.primary.opacity(0.05), in: .rect(cornerRadius: 24, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1.5, dash: [7, 6])) }
                            .contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityIdentifier("playerLayouts.project")
                }.scrollTargetLayout()
            }
            .contentMargins(.horizontal, 20, for: .scrollContent).scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
        }
    }
    /// What others see of the viewer's: how many use and like each.
    private var published: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                title(L10n.text("Published by Me"))
                Text(shop.published.count.formatted()).font(.title3.weight(.semibold)).foregroundStyle(.secondary).monospacedDigit().padding(.leading, -12)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(shop.published) { layout in
                        let pick = LayoutPick.store(layout)
                        RouteLink { LayoutDetailPage(pick) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                LayoutCard(pick: pick)
                                HStack(spacing: 12) {
                                    Label(layout.uses.formatted(.number.notation(.compactName)), systemImage: "arrow.down.circle").accessibilityLabel(L10n.text("People Use It") + " \(layout.uses)")
                                    Label(layout.likes.formatted(.number.notation(.compactName)), systemImage: "heart").accessibilityLabel(L10n.text("Likes") + " \(layout.likes)")
                                    if let income = layout.income, income > 0 { Label("+" + income.formatted(.number.notation(.compactName)), systemImage: "star.fill").foregroundStyle(MemberCard.gold).accessibilityLabel(L10n.text("Sold %lld times for %lld points", layout.sold ?? 0, income)) }
                                    if layout.hidden == true { Label(L10n.text("Hidden"), systemImage: "eye.slash").foregroundStyle(.orange) }
                                }.font(.footnote.weight(.medium)).foregroundStyle(.secondary).labelStyle(.titleAndIcon).padding(.horizontal, 4)
                            }.frame(width: 172)
                        }.buttonStyle(.plain)
                            .contextMenu { LayoutMenu(pick: pick, desk: desk) }
                    }
                }.scrollTargetLayout()
            }
            .contentMargins(.horizontal, 20, for: .scrollContent).scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
        }.accessibilityElement(children: .contain).accessibilityIdentifier("playerLayouts.published")
    }
    /// What the viewer paid for, to take in again on any of their devices.
    private var bought: some View {
        VStack(alignment: .leading, spacing: 14) {
            title(L10n.text("Bought"))
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(shop.bought) { layout in
                        let pick = LayoutPick.store(layout)
                        RouteLink { LayoutDetailPage(pick) } label: { LayoutCard(pick: pick).frame(width: 172) }.buttonStyle(.plain).contextMenu { LayoutMenu(pick: pick, desk: desk) }
                    }
                }.scrollTargetLayout()
            }
            .contentMargins(.horizontal, 20, for: .scrollContent).scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
        }.accessibilityElement(children: .contain).accessibilityIdentifier("playerLayouts.bought")
    }
    private var themes: some View {
        VStack(alignment: .leading, spacing: 14) {
            title(L10n.text("Themes by Yingxia"))
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    ForEach(shop.themes) { theme in RouteLink { LayoutDetailPage(.store(theme)) } label: { LayoutThemeCard(pick: .store(theme)).frame(width: min(max(width - 40, 100), 400)) }.buttonStyle(.plain) }
                }.scrollTargetLayout()
            }
            .contentMargins(.horizontal, 20, for: .scrollContent).scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
        }
    }
    private var shown: Int { width > 700 ? 8 : 4 }
    @ViewBuilder private var store: some View {
        if !shop.popular.isEmpty { shelf(L10n.text("Popular in the Store"), .popular, Array(shop.popular.prefix(shown))) }
        // With only a few in the store both lists are the same.
        if Set(shop.popular.prefix(shown).map(\.id)) != Set(shop.fresh.prefix(shown).map(\.id)) { shelf(L10n.text("New in the Store"), .new, Array(shop.fresh.prefix(shown))) }
        if shop.popular.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                title(L10n.text("Layout Store"))
                VStack(spacing: 10) {
                    if shop.loading { ProgressView() } else {
                        Text(L10n.text(shop.failure == nil ? "No layouts here yet" : "The store can't be reached")).font(.headline)
                        Text(shop.failure ?? L10n.text("Make one and publish it: it could be the first.")).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        if shop.failure != nil { Button(L10n.text("Try Again")) { Task { await shop.load(again: true) } }.controlButton() }
                    }
                }.padding(24).frame(maxWidth: .infinity, minHeight: 150).background(.primary.opacity(0.05), in: .rect(cornerRadius: 24, style: .continuous)).padding(.horizontal, 20)
            }
        }
    }
    private func shelf(_ words: String, _ sort: LayoutStore.Sort, _ layouts: [LayoutStore.Layout]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            RouteLink { LayoutStorePage(sort: sort) } label: { HStack(spacing: 6) { Text(words).font(.title2.weight(.bold)); Image(systemName: "chevron.right").font(.headline).foregroundStyle(.secondary) }.contentShape(.rect) }
                .buttonStyle(.plain).padding(.horizontal, 20)
            LayoutGrid(layouts: layouts).padding(.horizontal, 20)
        }
    }

    // MARK: Adding

    private var addMenu: some View {
        Menu {
            Button { desk.picking = true } label: { Label(L10n.text("New Project"), menuIcon: "plus") }
            Button { desk.script = PlayerLayoutDraft(id: nil, text: "") } label: { Label(L10n.text("Paste or Write"), menuIcon: "pencil") }.accessibilityIdentifier("playerLayouts.write")
            Button { choosing = true } label: { Label(L10n.text("Choose File…"), menuIcon: "folder") }.accessibilityIdentifier("playerLayouts.file")
            Button { address = ""; linking = true } label: { Label(L10n.text("Add by Address"), menuIcon: "link") }
        } label: { if desk.busy == "address" || desk.busy == "file" { ProgressView() } else { Label(L10n.text("Add a Layout"), systemImage: "plus") } }
        .accessibilityIdentifier("playerLayouts.more")
    }
    private var make: some View {
        VStack(alignment: .leading, spacing: 14) {
            title(L10n.text("Make Your Own"))
            VStack(spacing: 0) {
                copyRow("Copy Page Guide") { LayoutProject.guide }.accessibilityIdentifier("playerLayouts.projectGuide")
                Divider().padding(.leading, 52)
                copyRow("Copy Player Guide") { PlayerLayoutLibrary.guide }.accessibilityIdentifier("playerLayouts.guide")
            }.background(.primary.opacity(0.05), in: .rect(cornerRadius: 24, style: .continuous)).padding(.horizontal, 20)
            Text(L10n.text("Start a project from any template and change what you like, or tell the assistant what you want and it writes the layout. The guides explain how layouts are written.")).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 24)
        }
    }
    private func copyRow(_ title: String, _ text: @escaping () -> String) -> some View {
        Button { UIPasteboard.general.string = text(); copied = title } label: {
            HStack(spacing: 14) {
                MenuIcon.image(copied == title ? "checkmark" : "doc.on.doc").frame(width: 24)
                Text(L10n.text(copied == title ? "Copied" : title)); Spacer(minLength: 0)
            }.padding(.horizontal, 14).frame(minHeight: 52).contentShape(.rect)
        }.buttonStyle(.plain)
    }
    private func add() {
        let text = address
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        // The link of a layout in the store shows it first.
        if let id = AppLink.layout(in: text) { openRoute?(Route { AnyView(LayoutLinkPage(id: id)) }); return }
        desk.run("address") { do { try await library.add(text) } catch { throw TVError.unsupported(L10n.text("The layout wasn't added. %@", error.localizedDescription)) } }
    }

    static func name(_ page: LayoutProject.Page) -> String {
        switch page {
        case .player: L10n.text("Player")
        case .watchNow: L10n.text("Watch Now")
        case .explore: L10n.text("Discover")
        case .detail: L10n.text("Title Page")
        case .watch: L10n.text("Video Page")
        case .album: L10n.text("Album Page")
        case .artist: L10n.text("Artist Page")
        case .book: L10n.text("Book Page")
        case .comic: L10n.text("Comic Page")
        case .musicPlayer: L10n.text("Music Player")
        case .music: L10n.text("Music")
        case .comics: L10n.text("Manga")
        case .books: L10n.text("Novels")
        }
    }
}

/// A script on its way into the library: `id` is the layout it changes, nil a new one.
struct PlayerLayoutDraft: Identifiable {
    let id: String?
    let text: String
    static let types: [UTType] = [.javaScript, .plainText, .text, .data]
    static func text(of url: URL) throws -> String {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > PlayerLayoutScript.largest { throw PlayerLayoutError.large }
        let data = try Data(contentsOf: url)
        guard data.count <= PlayerLayoutScript.largest else { throw PlayerLayoutError.large }
        guard let text = String(data: data, encoding: .utf8) else { throw PlayerLayoutError.unreadable }
        return text
    }
}

/// Where a layout is written, pasted or replaced from a file. Save tries it first; one that doesn't work stays here with
/// what is wrong with it, and the player keeps the layout it has.
struct PlayerLayoutEditor: View {
    let draft: PlayerLayoutDraft
    @State private var text: String
    @State private var failure: String?
    @State private var saving = false
    @State private var choosing = false
    @Environment(\.dismiss) private var dismiss
    init(draft: PlayerLayoutDraft) { self.draft = draft; _text = State(initialValue: draft.text) }

    private var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }
    var body: some View {
        NavigationStack {
            CodeField(text: $text)
                .ignoresSafeArea(.container, edges: .bottom)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let failure {
                        Text(failure).font(.footnote).foregroundStyle(Brand.rose).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12).background(.bar)
                            .accessibilityIdentifier("playerLayouts.failure")
                    }
                }
                .navigationTitle(L10n.text(draft.id == nil ? "New Layout" : "Edit Layout")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.text("Save"), action: save).disabled(saving || isEmpty).accessibilityIdentifier("playerLayouts.save")
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Menu {
                            // Both take the place of all there is.
                            Button { if let pasted = UIPasteboard.general.string { text = pasted; failure = nil } } label: { Label(L10n.text("Paste"), menuIcon: "doc.text") }
                            Button { choosing = true } label: { Label(L10n.text("Choose File…"), menuIcon: "folder") }
                            Button { UIPasteboard.general.string = text } label: { Label(L10n.text("Copy"), menuIcon: "doc.on.doc") }.disabled(isEmpty)
                        } label: { Label(L10n.text("More"), systemImage: "ellipsis") }
                        .accessibilityIdentifier("playerLayouts.more")
                    }
                }
        }
        .interactiveDismissDisabled(text != draft.text)
        .copyingFileImporter(isPresented: $choosing, allowedContentTypes: PlayerLayoutDraft.types) { result in
            do { if let url = try result.get().first { text = try PlayerLayoutDraft.text(of: url); failure = nil } }
            catch { failure = error.localizedDescription }
        }
    }

    private func save() {
        saving = true; failure = nil
        Task {
            do {
                let item = try await PlayerLayoutLibrary.shared.keep(text, as: draft.id)
                PlayerLayoutLibrary.shared.choose(item.id)
                dismiss()
            } catch { failure = error.localizedDescription }
            saving = false
        }
    }
}

/// A project on its way into the library, as `PlayerLayoutDraft`.
struct LayoutProjectDraft: Identifiable {
    let id: String?
    let project: LayoutProject
}

/// A project's files. Save tries all of them together.
struct LayoutProjectEditor: View {
    let draft: LayoutProjectDraft
    @State private var files: [String: String]
    @State private var failure: String?
    @State private var saving = false
    @State private var naming = false
    @State private var fresh = ""
    /// What the last look at it was taken of, so pictures don't change while someone types.
    @State private var tried: LayoutProject?
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    init(draft: LayoutProjectDraft) { self.draft = draft; _files = State(initialValue: draft.project.files) }

    var body: some View {
        NavigationStack {
            List {
                if let failure { Section { Text(failure).foregroundStyle(Brand.rose).textSelection(.enabled).accessibilityIdentifier("playerLayouts.failure") } }
                Section {
                    ForEach(pages, id: \.page) { one in
                        NavigationLink { code(one.file, one.page) } label: {
                            HStack(spacing: 16) {
                                LayoutPhone(url: shots[one.page], page: one.page, width: one.page == .player ? 30 : 52, failure: problems[one.page]).frame(width: 68)
                                VStack(alignment: .leading, spacing: 3) { Text(PlayerLayoutsView.name(one.page)).font(.headline); Text(one.file).font(.caption.monospaced()).foregroundStyle(.secondary) }
                            }
                        }
                    }
                } header: { Text(L10n.text("Pages")) }
                Section {
                    ForEach(files.keys.sorted().filter { file in !pages.contains { $0.file == file } }, id: \.self) { file in
                        NavigationLink { code(file, nil) } label: { Text(file).font(.callout.monospaced()) }
                            .swipeActions { if file != LayoutProject.manifest { Button(L10n.text("Remove")) { files[file] = nil }.tint(.red) } }
                    }
                    ForEach(draft.project.assets.keys.sorted(), id: \.self) { Text($0).font(.callout.monospaced()).foregroundStyle(.secondary) }
                } header: { Text(L10n.text("Files")) }
                Section { SettingsActionRow(symbol: "plus", tint: .green, title: L10n.text("Add File")) { fresh = ""; naming = true } }
            }
            .navigationTitle(L10n.text(draft.id == nil ? "New Project" : "Edit Layout")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Save"), action: save).disabled(saving).accessibilityIdentifier("playerLayouts.save") }
            }
            .alert(L10n.text("Add File"), isPresented: $naming) {
                TextField("pages/player.js", text: $fresh).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(L10n.text("Add")) { let name = fresh.trimmingCharacters(in: .whitespaces); if !name.isEmpty, files[name] == nil { files[name] = "" } }
                Button(L10n.text("Cancel"), role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(files != draft.project.files)
        .task(id: tried?.files ?? [:]) {
            if tried == nil { tried = draft.project; return }
            if let tried { await LayoutShots.shared.take(tried, dark: scheme == .dark, store: store) }
        }
    }
    /// The pages there are, by what was last tried: a manifest half typed says nothing.
    private var pages: [(page: LayoutProject.Page, file: String)] {
        let known = tried ?? draft.project
        return LayoutShots.order.compactMap { page in known.pages[page].flatMap { files[$0.file] == nil ? nil : (page, $0.file) } }
    }
    private var key: String? { tried.map { LayoutShots.key($0, dark: scheme == .dark) } }
    private var shots: [LayoutProject.Page: URL] { key.flatMap { LayoutShots.shared.taken[$0] } ?? [:] }
    private var problems: [LayoutProject.Page: String] { key.flatMap { LayoutShots.shared.failures[$0] } ?? [:] }
    private func code(_ file: String, _ page: LayoutProject.Page?) -> some View {
        CodeField(text: Binding(get: { files[file] ?? "" }, set: { if files[file] != nil { files[file] = $0 } }))
            .ignoresSafeArea(.container, edges: .bottom)
            .navigationTitle(page.map(PlayerLayoutsView.name) ?? file).navigationBarTitleDisplayMode(.inline)
            .toolbar { if let page { ToolbarItem(placement: .primaryAction) { Button { look = page } label: { Label(L10n.text("Visual Preview"), systemImage: "eye") }.accessibilityIdentifier("playerLayouts.preview") } } }
            .sheet(item: Binding(get: { look.map { Look(page: $0) } }, set: { look = $0?.page })) { LayoutLook(files: files, assets: draft.project.assets, page: $0.page) { tried = $0 } }
    }
    @State private var look: LayoutProject.Page?
    private struct Look: Identifiable { let page: LayoutProject.Page; var id: String { page.rawValue } }

    private func save() {
        saving = true; failure = nil
        Task {
            do {
                let item = try await PlayerLayoutLibrary.shared.keep(PlayerLayoutLibrary.project(files, assets: draft.project.assets), as: draft.id)
                PlayerLayoutLibrary.shared.choose(item.id)
                dismiss()
            } catch { failure = error.localizedDescription }
            saving = false
        }
    }
}

/// A page as it is written now, before it is saved.
private struct LayoutLook: View {
    let files: [String: String], assets: [String: Data], page: LayoutProject.Page
    let tried: (LayoutProject) -> Void
    @State private var url: URL?
    @State private var failure: String?
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            GeometryReader { room in
                VStack(spacing: 18) {
                    let side = page == .player
                    LayoutPhone(url: url, page: page, width: side ? min(room.size.width * 0.42, 260) : min(room.size.width * 0.78, (room.size.height - 90) / 2.3))
                        .shadow(color: .black.opacity(0.35), radius: 22, y: 14)
                    if let failure { Text(failure).font(.footnote).foregroundStyle(Brand.rose).textSelection(.enabled).padding(.horizontal, 24) }
                }.frame(width: room.size.width, height: room.size.height)
            }
            .background { LayoutGlow(url: url).ignoresSafeArea() }
            .navigationTitle(PlayerLayoutsView.name(page)).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        .task {
            do {
                let project = try PlayerLayoutLibrary.project(files, assets: assets)
                url = await LayoutShots.shared.take(project, [page], dark: scheme == .dark, store: store)[page]
                failure = LayoutShots.shared.failures[LayoutShots.key(project, dark: scheme == .dark)]?[page]
                tried(project)
            } catch { failure = error.localizedDescription }
        }
    }
}

/// A field for code: `TextEditor` turns straight quotes into curly ones, which no script survives.
private struct CodeField: UIViewRepresentable {
    @Binding var text: String
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView.steady()
        view.delegate = context.coordinator
        view.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        view.adjustsFontForContentSizeCategory = true
        view.smartQuotesType = .no; view.smartDashesType = .no; view.smartInsertDeleteType = .no
        view.autocorrectionType = .no; view.autocapitalizationType = .none; view.spellCheckingType = .no
        view.isFindInteractionEnabled = true
        view.alwaysBounceVertical = true; view.keyboardDismissMode = .interactive
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view.accessibilityIdentifier = "playerLayouts.script"
        view.text = text
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.field = self
        if view.text != text { view.text = text }
    }
    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var field: CodeField
        init(_ field: CodeField) { self.field = field }
        func textViewDidChange(_ view: UITextView) { field.text = view.text }
    }
}

#if DEBUG
/// `-qaCompareLayouts 1 -qaPlayerLayout template`: lays the controls out twice in many states and sizes, by their own
/// arrangement and by the template's script, and writes every part that isn't in the same place to Documents/layouts.txt.
@MainActor enum PlayerLayoutComparison {
    static var wanted: Bool { UserDefaults.standard.bool(forKey: "qaCompareLayouts") }

    private static func states() -> [(String, PlayerControlsState)] {
        let film = PlayerLayoutTrial.film
        var out: [(String, PlayerControlsState)] = [("film", film)]
        func add(_ name: String, from base: PlayerControlsState? = nil, _ change: (inout PlayerControlsState) -> Void) { var next = base ?? film; change(&next); out.append((name, next)) }
        add("series") { $0.previous = .init(title: "Previous", busy: false); $0.next = .init(title: "Next", busy: false); $0.episodes = true; $0.fullScreen = false }
        add("short title") { $0.title = PlayerTitleText(name: "Up") }
        add("status") { $0.showsStatus = true }
        add("every button") {
            $0.previous = .init(title: "Previous", busy: false); $0.next = .init(title: "Next", busy: false); $0.episodes = true; $0.fullScreen = true; $0.muted = true; $0.showsStatus = true
            $0.fill = VideoFill.allCases.first; $0.aspect = PictureAspect.allCases.first; $0.source = true; $0.skipSettings = true; $0.audio = true
            $0.favorite = .init(on: true, channel: "One"); $0.saveFrame = .init(enabled: true, dodges: false)
        }
        add("devices") { $0.devices = true }
        add("bare") { $0.airPlay = false; $0.pip = nil; $0.danmaku = nil; $0.subtitles = nil; $0.speed = nil; $0.rotated = nil; $0.skipStep = nil; $0.showsTags = false }
        add("loading") { $0.transport = false; $0.bottom = .none }
        add("connecting") { $0.transport = false; $0.bottom = .connecting; $0.next = .init(title: "Next", busy: true) }
        add("time beside") { $0.timeBeside = true; $0.seek.timeBeside = true }
        add("lock on the right") { $0.lockOnRight = true; $0.saveFrame = .init(enabled: true, dodges: false) }
        add("locked") { $0.locked = true; $0.lockFlash = true }
        add("paused") { $0.paused = true }
        add("live") {
            $0.live = true; $0.bottom = .live; $0.channelSteps = true; $0.channels = true; $0.guide = true; $0.speed = nil; $0.skipStep = nil
            $0.favorite = .init(on: false, channel: "One")
        }
        add("live, loading") { $0.live = true; $0.bottom = .live; $0.channelSteps = true; $0.transport = false; $0.speed = nil; $0.skipStep = nil }
        add("replay") { $0.live = true; $0.bottom = .replay(3600); $0.channels = true; $0.guide = true; $0.backToLive = true; $0.speed = nil; $0.skipStep = nil }
        return out
    }

    static func run(in window: UIWindow) async {
        let sizes: [(String, CGSize, Bool, Bool)] = [
            ("phone upright", CGSize(width: 402, height: 778), true, false), ("small phone upright", CGSize(width: 320, height: 548), true, false),
            ("phone sideways", CGSize(width: 750, height: 381), false, false), ("small phone sideways", CGSize(width: 568, height: 320), false, false),
            ("pad", CGSize(width: 1180, height: 780), false, false), ("pad split", CGSize(width: 507, height: 780), true, false),
            ("in a page", CGSize(width: 402, height: 226), true, true)]
        let leaves = PlayerLayoutTrial.leaves
        var lines: [String] = [], compared = 0, off = 0
        for classic in [false, true] {
            for (place, size, upright, inline) in sizes {
                for (name, base) in states() {
                    var state = base
                    // What the player never offers in a page (`MobilePlayerView.controlsState`).
                    if inline {
                        state.fill = nil; state.aspect = nil; state.source = false; state.skipSettings = false; state.audio = false; state.showsStatus = false
                        state.danmaku = nil; state.subtitles = nil; state.saveFrame = nil; state.timeBeside = false; state.seek.timeBeside = false
                        if !state.live { state.previous = nil; state.next = nil; state.episodes = false }
                    }
                    state.upright = upright; state.inline = inline; state.classic = classic; state.landscapePhone = !upright
                    var found: [[String: CGRect]] = []
                    for scripted in [false, true] {
                        let controller = PlayerControlsController(clock: PlayerClock())
                        controller.usesLayouts = scripted
                        controller.view.frame = CGRect(origin: .zero, size: size)
                        window.addSubview(controller.view)
                        controller.apply(state, leaves: leaves)
                        var waited = 0
                        while scripted, !controller.layoutReady, waited < 200 { try? await Task.sleep(for: .milliseconds(10)); waited += 1 }
                        // The hosted views measure themselves on a later turn.
                        try? await Task.sleep(for: .milliseconds(20))
                        controller.view.setNeedsLayout()
                        if scripted, !controller.layoutReady { lines.append("NOT READY \(place), \(name)"); off += 1 }
                        found.append(controller.places)
                        controller.stop()
                        controller.view.removeFromSuperview()
                    }
                    // The buttons by the seek bar, the row that runs out of room first.
                    for part in ["Previous", "Next", "Episodes", "Danmaku", "Subtitles", "Speed", "Rotate", "FullScreen"] {
                        guard let a = found[0][part], a.minX < -0.5 || a.maxX > size.width + 0.5 else { continue }
                        off += 1
                        lines.append("OFF THE EDGE \(place), \(name)\(classic ? ", classic" : ""): \(part) \(a)")
                    }
                    for part in Set(found[0].keys).union(found[1].keys).sorted() {
                        compared += 1
                        let a = found[0][part], b = found[1][part]
                        if let a, let b, abs(a.minX - b.minX) < 0.51, abs(a.minY - b.minY) < 0.51, abs(a.width - b.width) < 0.51, abs(a.height - b.height) < 0.51 { continue }
                        off += 1
                        lines.append("\(place), \(name)\(classic ? ", classic" : ""): \(part) standard \(a.map { "\($0)" } ?? "none") script \(b.map { "\($0)" } ?? "none")")
                    }
                }
            }
        }
        lines.insert("compared \(compared) places, \(off) differ", at: 0)
        try? lines.joined(separator: "\n").write(to: URL.documentsDirectory.appending(path: "layouts.txt"), atomically: true, encoding: .utf8)
    }
}
#endif
#endif
