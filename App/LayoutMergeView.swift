#if os(iOS)
import SwiftUI
import TVCore

/// Takes another layout into a project of one's own: some of its pages, or all of it in place of what is there. The pictures are the
/// project as it will be: a page turns over between one's own and theirs. Either way can break pages that work now, which it says, so
/// the first button does it in a duplicate, and both can be taken back afterwards.
struct LayoutMergeView: View {
    let pick: LayoutPick
    @State private var target: String
    @State private var overrides = false
    @State private var chosen: Set<LayoutProject.Page>
    @State private var working = false
    @State private var asking = false
    @State private var failure: String?
    @State private var done: Done?
    @State private var trying: LayoutTry?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var still
    private struct Done { let item: PlayerLayoutLibrary.Item, from: PlayerLayoutLibrary.Item, before: LayoutProject, inUse: String?, standard: Set<LayoutProject.Page>, duplicate: Bool }

    init(pick: LayoutPick) {
        self.pick = pick
        let own = Self.targets(pick), current = own.first { $0.id == PlayerLayoutLibrary.shared.chosen } ?? own.first
        _target = State(initialValue: current?.id ?? "")
        _chosen = State(initialValue: Set(pick.pages))
    }
    /// The viewer's own that `pick` can go into, and the one in use when it is someone else's: of that a duplicate takes it.
    static func targets(_ pick: LayoutPick) -> [PlayerLayoutLibrary.Item] {
        let library = PlayerLayoutLibrary.shared
        return pick.mixes && !pick.locked ? library.items.filter { ($0.isOwn || $0.id == library.chosen && LayoutPick.mine($0).copies) && $0.id != pick.item?.id } : []
    }
    /// The layout in use when `pick`, a page or a few, would put other pages of it back to standard if it were used by itself.
    static func losing(_ pick: LayoutPick) -> PlayerLayoutLibrary.Item? {
        guard pick != .standard, pick.pages.count <= 3, let item = targets(pick).first(where: { $0.id == PlayerLayoutLibrary.shared.chosen }) else { return nil }
        return Set(LayoutPick.mine(item).pages).isSubset(of: pick.pages) ? nil : item
    }
    private var isOwn: Bool { item?.isOwn ?? true }
    private var oldName: String { isOwn ? L10n.text("Yours") : name }
    private var item: PlayerLayoutLibrary.Item? { PlayerLayoutLibrary.shared.items.first { $0.id == target } }
    private var there: [LayoutProject.Page] { item.map { $0.pages?.compactMap(LayoutProject.Page.init) ?? [.player] } ?? [] }
    /// What the project will have: in an override what the other doesn't draw is the app's own again.
    private var pages: [LayoutProject.Page] { LayoutShots.order.filter { pick.pages.contains($0) || there.contains($0) } }
    private func theirs(_ page: LayoutProject.Page) -> Bool { pick.pages.contains(page) && (overrides || chosen.contains(page)) }
    private var name: String { item?.displayName ?? "" }
    private var ready: Bool { !working && item != nil && (overrides || !chosen.isEmpty) }

    var body: some View {
        NavigationStack {
            Group { if let done { result(done).transition(.opacity.combined(with: .scale(scale: 0.96))) } else { choice } }
                .background { Backdrop() }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { if done == nil { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() }.disabled(working) } } }
        }
        .interactiveDismissDisabled(working)
        .modifier(LayoutPageSheet())
        .fullScreenCover(item: $trying) { LayoutTryView(pick: $0.pick, page: $0.page) }
    }

    // MARK: Choosing

    private var choice: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("Add “%@” to", pick.name)).font(.title2.weight(.bold)).lineLimit(2)
                    Menu {
                        Picker(L10n.text("My Project"), selection: $target.animation(.smooth(duration: 0.3))) { ForEach(Self.targets(pick)) { Text($0.displayName).tag($0.id) } }
                    } label: {
                        HStack(spacing: 8) { Text(name).lineLimit(1); Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.bold)).opacity(0.6) }
                            .font(.title2.weight(.bold)).foregroundStyle(Brand.accent).contentShape(.rect)
                    }.accessibilityIdentifier("layoutMerge.target")
                }
                VStack(alignment: .leading, spacing: 10) {
                    Picker(L10n.text("How"), selection: $overrides.animation(.smooth(duration: 0.45))) { Text(L10n.text("Merge")).tag(false); Text(L10n.text("Override")).tag(true) }
                        .pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("layoutMerge.how")
                    Text(overrides ? L10n.text("All of “%@” is replaced. Only its name stays.", name) : L10n.text("Tap a page to turn it between yours and theirs."))
                        .font(.subheadline).foregroundStyle(.secondary).contentTransition(.opacity)
                }
                wall
            }.padding(20)
        }
        .disabled(working)
        .safeAreaInset(edge: .bottom, spacing: 0) { buttons }
    }

    /// The project as it will be.
    private var wall: some View {
        LayoutPictures(pick: pick) { new in
            LayoutPictures(pick: item.map(LayoutPick.mine) ?? .standard) { own in
                LayoutPictures(pick: .standard) { standard in
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 170), spacing: 14, alignment: .top)], spacing: 22) {
                        ForEach(pages, id: \.self) { page in
                            let on = theirs(page), stays = there.contains(page) && !overrides, old = (stays ? own : standard).first { $0.page == page }, locked = overrides || !pick.pages.contains(page)
                            // Not a button: in a sheet one is pressed by the drag that scrolls it too.
                                VStack(spacing: 9) {
                                    ZStack {
                                        face(page, old?.url, old?.failure, shown: !on, turned: 180)
                                        face(page, new.first { $0.page == page }?.url, new.first { $0.page == page }?.failure, shown: on, turned: -180)
                                    }
                                    .frame(height: LayoutPhone.height(Self.phone) * 1.03)
                                    .overlay(alignment: .topTrailing) { if on { Image(systemName: "checkmark.circle.fill").font(.title3).symbolRenderingMode(.palette).foregroundStyle(Brand.onAccent, Brand.accent).offset(x: 7, y: -7).transition(.scale.combined(with: .opacity)) } }
                                    VStack(spacing: 2) {
                                        Text(PlayerLayoutsView.name(page)).font(.footnote.weight(.semibold)).lineLimit(1)
                                        Text(on ? pick.name : stays ? oldName : L10n.text("Standard")).font(.caption).foregroundStyle(on ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.secondary)).lineLimit(1).contentTransition(.opacity)
                                    }
                                }.contentShape(.rect).onTapGesture { turn(page) }.allowsHitTesting(!locked)
                            .accessibilityElement(children: .ignore).accessibilityLabel(PlayerLayoutsView.name(page)).accessibilityValue(on ? pick.name : stays ? oldName : L10n.text("Standard"))
                            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton).accessibilityAction { if !locked { turn(page) } }.accessibilityIdentifier("layoutMerge." + page.rawValue)
                        }
                    }
                }
            }.id(target)
        }
    }
    private static let phone: CGFloat = 98
    private func face(_ page: LayoutProject.Page, _ url: URL?, _ failure: String?, shown: Bool, turned: Double) -> some View {
        LayoutPhone(url: url, page: page, width: page == .player ? Self.phone * 0.47 : Self.phone, failure: failure)
            .shadow(color: .black.opacity(shown ? 0.28 : 0), radius: 12, y: 7)
            .opacity(shown ? 1 : 0)
            .rotation3DEffect(.degrees(shown || still ? 0 : turned), axis: (0, 1, 0), perspective: 0.5)
            .accessibilityHidden(true)
    }
    private func turn(_ page: LayoutProject.Page) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.smooth(duration: 0.5)) { if chosen.contains(page) { chosen.remove(page) } else { chosen.insert(page) } }
    }

    private var buttons: some View {
        VStack(spacing: 4) {
            // Always in sight: the pages above scroll.
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(isOwn ? L10n.text("This can disrupt “%@”: pages that work now may stop working. Try it in a duplicate first.", name) : L10n.text("“%@” stays as it is. A project of your own is made from it with these pages, and some of them may not work.", name)).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            .font(.footnote).padding(.bottom, 10).accessibilityElement(children: .combine).accessibilityIdentifier("layoutMerge.warning")
            if let failure { Text(failure).font(.footnote).foregroundStyle(Brand.rose).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 6).accessibilityIdentifier("playerLayouts.failure") }
            Button { start(duplicate: true) } label: {
                HStack(spacing: 8) { if working { ProgressView().tint(Brand.onAccent) }; Text(L10n.text("Try It in a Duplicate")) }
                    .font(.headline).foregroundStyle(Brand.onAccent).frame(maxWidth: .infinity).frame(height: 50).background(Brand.accent, in: Capsule())
            }.buttonStyle(.plain).accessibilityIdentifier("layoutMerge.duplicate")
            if isOwn { Button { asking = true } label: { Text(L10n.text("Change “%@” Itself", name)).font(.subheadline.weight(.medium)).lineLimit(1).frame(maxWidth: .infinity).frame(height: 44).contentShape(.rect) }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityIdentifier("layoutMerge.direct")
                .confirmationDialog(L10n.text("Change “%@” without a duplicate?", name), isPresented: $asking, titleVisibility: .visible) {
                    Button(L10n.text(overrides ? "Override" : "Merge"), role: .destructive) { start(duplicate: false) }
                } message: { Text(L10n.text("You can undo it only right afterwards.")) } }
        }
        .disabled(!ready).opacity(ready || working ? 1 : 0.5)
        .frame(maxWidth: 520).frame(maxWidth: .infinity)
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 4).background(.bar)
    }

    private func start(duplicate: Bool) {
        guard let item, let before = PlayerLayoutLibrary.shared.project(of: item.id) else { failure = PlayerLayoutError.unreadable.errorDescription; return }
        let inUse = PlayerLayoutLibrary.shared.chosen, standard = PlayerLayoutLibrary.shared.standardPages
        working = true; failure = nil
        Task {
            do {
                let made = try await LayoutShop.take(pick, into: item.id, overrides ? .override : .merge(chosen), duplicate: duplicate)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                withAnimation(.smooth(duration: 0.4)) { done = Done(item: made, from: item, before: before, inUse: inUse, standard: standard, duplicate: duplicate) }
            } catch { failure = error.localizedDescription }
            working = false
        }
    }

    // MARK: Done

    private func result(_ done: Done) -> some View {
        VStack(spacing: 24) {
            Spacer(minLength: 0)
            LayoutCard(pick: .mine(done.item), height: 320).frame(maxWidth: 270)
            VStack(spacing: 8) {
                Text(L10n.text("“%@” Is in Use", done.item.displayName)).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                Text(done.duplicate ? L10n.text("“%@” is just as it was. Look around the app, and go back to it any time in Layouts.", done.from.displayName) : L10n.text("Preview it first. If something is wrong, undo it before you close this page."))
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                if let failure { Text(failure).font(.footnote).foregroundStyle(Brand.rose).textSelection(.enabled) }
            }
            Spacer(minLength: 0)
            VStack(spacing: 10) {
                Button { dismiss() } label: { Text(L10n.text("Done")).font(.headline).foregroundStyle(Brand.onAccent).frame(maxWidth: .infinity).frame(height: 50).background(Brand.accent, in: Capsule()) }.buttonStyle(.plain).accessibilityIdentifier("layoutMerge.done")
                HStack(spacing: 10) {
                    second("Visual Preview", "play.fill") { trying = .init(pick: .mine(done.item)) }
                    second(done.duplicate ? "Switch Back" : "Undo", "arrow.uturn.backward") { back(done) }.accessibilityIdentifier("layoutMerge.back")
                }
            }.frame(maxWidth: 520)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).disabled(working)
    }
    private func second(_ title: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Label(L10n.text(title), systemImage: symbol).font(.subheadline.weight(.semibold)).lineLimit(1).frame(maxWidth: .infinity).frame(height: 46).background(.primary.opacity(0.08), in: Capsule()).contentShape(Capsule()) }.buttonStyle(.plain)
    }
    private func back(_ done: Done) {
        working = true; failure = nil
        Task {
            do {
                if !done.duplicate { try await PlayerLayoutLibrary.shared.restore(done.from, done.before) }
                PlayerLayoutLibrary.shared.choose(done.inUse)
                // Those put back to the app's own one by one stay so.
                done.standard.forEach(PlayerLayoutLibrary.shared.useStandard)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } catch { failure = error.localizedDescription }
            working = false
        }
    }
}

/// Asks before a page or a few are used by themselves while a layout with more pages is in use.
struct LayoutAlone: ViewModifier {
    let pick: LayoutPick?
    @Binding var shown: Bool
    let add: () -> Void, use: () -> Void
    func body(content: Content) -> some View {
        let item = pick.flatMap(LayoutMergeView.losing)
        content.alert(L10n.text("Add it to “%@”?", item?.displayName ?? ""), isPresented: $shown) {
            Button(L10n.text("Add to My Project"), action: add).accessibilityIdentifier("layoutAlone.add")
            Button(L10n.text("Use Only This"), action: use)
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("“%@” changes only: %@. Used by itself, it puts your other pages back to Standard.", pick?.name ?? "", (pick?.pages ?? []).map(PlayerLayoutsView.name).joined(separator: ", ")))
        }
    }
}

/// Room for the pages on an iPad, where a sheet is as narrow as a phone by itself.
private struct LayoutPageSheet: ViewModifier {
    func body(content: Content) -> some View { if #available(iOS 18, *) { content.presentationSizing(.page) } else { content } }
}

/// A layout running as it would, full of samples, before it is on this device: its pages scroll and open each other, and nothing in it
/// reaches what the viewer watches, reads or plays.
struct LayoutTryView: View {
    let pick: LayoutPick
    @State var page: LayoutProject.Page?
    @State private var project: LayoutProject?
    @State private var failure: String?
    @State private var problems: [LayoutProject.Page: String] = [:]
    @State private var shown: Set<LayoutProject.Page> = []
    @State private var tries = 0
    @State private var holds = false
    /// The pages gone through, to go back.
    @State private var trail: [LayoutProject.Page] = []
    @State private var using = false
    @State private var step: LayoutStep?
    @State private var alone = false
    @State private var merging: LayoutPick?
    @Environment(\.dismiss) private var dismiss

    private var pages: [LayoutProject.Page] { project.map(LayoutShots.pages) ?? [] }
    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                GeometryReader { room in
                    ZStack {
                        if let failure {
                            EmptyResults(symbol: "wifi.exclamationmark", title: L10n.text("The preview can't be shown"), message: failure) { Button(L10n.text("Try Again")) { self.failure = nil; tries += 1 }.controlButton() }
                        } else if let project, let page { phone(project, page, room.size) } else { ProgressView().controlSize(.large) }
                    }.frame(width: room.size.width, height: room.size.height)
                }
                if pages.count > 1 {
                    ScrollViewReader { reader in
                        ChipRow {
                            HStack(spacing: 8) { ForEach(pages, id: \.self) { chip($0).id($0) } }.padding(.horizontal, 20)
                        }.onChange(of: page) { _, page in withAnimation(.smooth(duration: 0.3)) { reader.scrollTo(page, anchor: .center) } }
                    }
                }
                Text(L10n.text("Sample titles. Scroll and tap as in the app.")).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
            }
            .padding(.vertical, 12)
            .background { LayoutGlow(url: picture ?? pick.sent?.first?.url).overlay { Rectangle().fill(.ultraThinMaterial) }.ignoresSafeArea().animation(.smooth(duration: 0.5), value: page) }
            .navigationTitle(pick.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Done")) { dismiss() }.accessibilityIdentifier("layoutTry.done") }
                ToolbarItem(placement: .confirmationAction) {
                    if using { ProgressView() } else if !pick.inUseWhole { Button(L10n.text("Use")) { if LayoutMergeView.losing(pick) != nil { alone = true } else { use() } }.disabled(project == nil).accessibilityIdentifier("layoutTry.use") }
                }
            }
        }
        .task(id: tries) {
            do {
                async let samples: Void = LayoutSamples.shared.prepare()
                let found = try await pick.project()
                await samples
                // One 3D page runs at a time: pictures being taken finish first, and the next wait for this.
                if !holds { await PageSceneTrial.over(); guard !Task.isCancelled else { return }; PageSceneTrial.running = true; holds = true }
                if page.map({ found.pages[$0] == nil }) ?? true { page = LayoutShots.pages(found).first }
                project = found
            } catch is CancellationError {} catch { failure = error.localizedDescription }
        }
        .overlay(alignment: .bottom) { if let step { LayoutNote(name: pick.name, words: step.words, busy: true) { EmptyView() } } }
        .modifier(LayoutAlone(pick: pick, shown: $alone, add: { merging = pick }, use: use))
        .sheet(item: $merging) { LayoutMergeView(pick: $0) }
        .onDisappear { if holds { PageSceneTrial.running = false; holds = false } }
    }

    private func phone(_ project: LayoutProject, _ page: LayoutProject.Page, _ room: CGSize) -> some View {
        let size = LayoutPreview.size(page), scale = min((room.width - 32) / size.width, (room.height - 8) / size.height, 1), short = min(size.width, size.height) * scale, radius = short * 0.135
        return ZStack {
            if project.pages[page]?.drawnInSpace != nil, !RecapFilmView.isAvailable { problem(L10n.text("This device can't draw 3D pages.")) }
            else if let reason = problems[page] { problem(reason) }
            else {
                LayoutPreview(project: project, page: page, live: { go($0) }, back: { goBack() }, failed: { problems[page] = $0 }, ready: { withAnimation(.smooth(duration: 0.35)) { _ = shown.insert(page) } }).id(page)
                    .scaleEffect(scale).frame(width: size.width * scale, height: size.height * scale)
                if !shown.contains(page) { LayoutPhoto(url: picture, pixels: 1200).overlay { ProgressView() }.background(.background).transition(.opacity) }
            }
        }
        .frame(width: size.width * scale, height: size.height * scale)
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.primary.opacity(0.25), lineWidth: 1) }
        .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
        .id(page).transition(.opacity.combined(with: .scale(scale: 0.94)))
        .accessibilityElement(children: .contain).accessibilityLabel(PlayerLayoutsView.name(page)).accessibilityIdentifier("layoutTry.page")
    }
    private func problem(_ reason: String) -> some View {
        VStack(spacing: 10) { Image(systemName: "exclamationmark.triangle").font(.title2); Text(reason).font(.footnote).multilineTextAlignment(.center).textSelection(.enabled) }.foregroundStyle(.secondary).padding(24)
    }
    private func chip(_ one: LayoutProject.Page) -> some View {
        Button { go(one) } label: { Text(PlayerLayoutsView.name(one)).font(.subheadline.weight(.medium)).foregroundStyle(page == one ? AnyShapeStyle(Brand.onAccent) : AnyShapeStyle(.primary)).padding(.horizontal, 14).frame(height: 36).background(page == one ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary.opacity(0.08)), in: Capsule()) }
            .buttonStyle(.plain).accessibilityAddTraits(page == one ? .isSelected : [])
    }
    /// A page the layout leaves to the app isn't here to show.
    private func go(_ next: LayoutProject.Page) {
        guard project?.pages[next] != nil, let now = page, next != now else { return }
        trail.append(now); turn(next)
    }
    /// From a page no other led to, to where the app would be.
    private func goBack() { if let last = trail.popLast() { turn(last) } else if let next = pages.first(where: { [.explore, .watchNow, .music, .comics, .books].contains($0) && $0 != page }) { turn(next) } }
    private func turn(_ next: LayoutProject.Page) {
        UISelectionFeedbackGenerator().selectionChanged()
        shown.remove(next)
        withAnimation(.smooth(duration: 0.3)) { page = next }
    }
    /// The store's picture of the page.
    private var picture: URL? { pick.sent?.first { $0.page == page?.rawValue }?.url }
    private func use() {
        using = true
        Task {
            do { try await LayoutShop.use(pick) { now in withAnimation(.snappy(duration: 0.3)) { step = now } }; UINotificationFeedbackGenerator().notificationOccurred(.success); dismiss() } catch { failure = error.localizedDescription }
            withAnimation(.snappy(duration: 0.3)) { using = false; step = nil }
        }
    }
}
#endif
