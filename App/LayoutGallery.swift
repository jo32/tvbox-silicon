#if os(iOS)
import SwiftUI
import TVCore

/// What the pages about layouts can do with one, and the sheets that takes. One for each page (`.layoutDesk`).
@MainActor @Observable final class LayoutDesk {
    var script: PlayerLayoutDraft?
    var project: LayoutProjectDraft?
    var publishing: PlayerLayoutLibrary.Item?
    var naming: PlayerLayoutLibrary.Item?
    /// One in the store whose price is being changed.
    var pricing: LayoutStore.Layout?
    var picking = false
    var signingIn = false
    var copying: LayoutPick?
    var merging: LayoutPick?
    var trying: LayoutTry?
    /// About to be paid for.
    var buying: LayoutStore.Layout?
    /// Just made: said at the foot of the page for a while.
    var duplicated: PlayerLayoutLibrary.Item?
    /// Just published: its link is offered at the foot of the page for a while.
    var published: LayoutStore.Layout?
    var failure: String?
    /// What is being fetched, by `LayoutPick.id`.
    private(set) var busy: String?

    func run(_ id: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard busy == nil else { return }
        busy = id; failure = nil
        Task {
            do { try await work() } catch is CancellationError {} catch { failure = error.localizedDescription }
            busy = nil
        }
    }
    /// The layout being put in use and how far that is, at the foot of the page.
    private(set) var using: (name: String, step: LayoutStep)?
    private func at(_ name: String, _ step: LayoutStep?) { withAnimation(.snappy(duration: 0.3)) { using = step.map { (name, $0) } } }
    func used() { if using?.step == .done { at("", nil) } }
    /// Waits for an answer: used by itself it would take pages away.
    var alone: LayoutPick?
    func use(_ pick: LayoutPick, anyway: Bool = false) {
        if !anyway, LayoutMergeView.losing(pick) != nil { alone = pick; return }
        let name = pick.name
        run(pick.id) {
            self.duplicated = nil; self.published = nil
            do { try await LayoutShop.use(pick) { self.at(name, $0) } } catch { self.at(name, nil); throw error }
            self.at(name, .done); UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }
    func update(_ item: PlayerLayoutLibrary.Item) {
        run(item.id) {
            do { try await PlayerLayoutLibrary.shared.update(item.id) }
            catch { throw TVError.unsupported(L10n.text("%@ could not be refreshed; its last copy stays in use.", item.displayName) + " " + error.localizedDescription) }
        }
    }
    /// One of the viewer's own.
    func edit(_ item: PlayerLayoutLibrary.Item) {
        // One whose files can't be read says so, instead of opening an empty editor whose Save would write over what is still there.
        guard let existing = PlayerLayoutLibrary.shared.project(of: item.id) else { failure = PlayerLayoutError.unreadable.errorDescription; return }
        if existing.isFolder { project = LayoutProjectDraft(id: item.id, project: existing) } else { script = PlayerLayoutDraft(id: item.id, text: existing.files["player.js"] ?? "") }
    }
    /// Makes the viewer's own from it, puts it in use and opens it.
    func copy(_ pick: LayoutPick, named name: String) { 
        run(pick.id) {
            defer { self.at(name, nil) }
            self.edit(try await LayoutShop.copy(pick, named: name) { self.at(name, $0) })
        }
    }
    func duplicate(_ item: PlayerLayoutLibrary.Item) {
        run(item.id) {
            let copy = try await PlayerLayoutLibrary.shared.duplicate(item.id)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            withAnimation(.snappy(duration: 0.35)) { self.duplicated = copy }
        }
    }
    /// Shows what it costs and what there is, with the points as they are now.
    func buy(_ layout: LayoutStore.Layout) { signedIn { self.buying = layout } }
    func publish(_ item: PlayerLayoutLibrary.Item) { signedIn { self.publishing = item } }
    /// Does it now, or shows where to sign in. Right after a launch the account may not be known yet.
    func signedIn(_ then: @escaping @MainActor () -> Void) {
        if AccountStore.shared.signedIn { return then() }
        Task { await AccountStore.shared.refresh(); if AccountStore.shared.signedIn { then() } else { signingIn = true } }
    }
    func takeDown(_ layout: LayoutStore.Layout) { run(layout.id) { try await AccountStore.shared.removeLayout(layout.id); await LayoutShop.shared.changed() } }
}

extension View {
    func layoutDesk(_ desk: LayoutDesk) -> some View { modifier(LayoutDeskSheets(desk: desk)) }
}
private struct LayoutDeskSheets: ViewModifier {
    @Bindable var desk: LayoutDesk
    @State private var name = ""
    private var openSection = SectionOpener()
    init(desk: LayoutDesk) { self.desk = desk }
    func body(content: Content) -> some View {
        content
            .sheet(item: $desk.script) { PlayerLayoutEditor(draft: $0) }
            .sheet(item: $desk.project) { LayoutProjectEditor(draft: $0) }
            .sheet(item: $desk.publishing) { LayoutPublishView(item: $0) { layout in withAnimation(.snappy(duration: 0.35)) { desk.duplicated = nil; desk.published = layout } } }
            .sheet(item: $desk.merging) { LayoutMergeView(pick: $0) }
            .sheet(item: $desk.pricing) { LayoutTermsView(layout: $0) }
            .sheet(item: $desk.buying) { layout in LayoutBuyView(layout: layout) { desk.use(.store($0)) } }
            .modifier(LayoutAlone(pick: desk.alone, shown: Binding(get: { desk.alone != nil }, set: { if !$0 { desk.alone = nil } }), add: { [pick = desk.alone] in desk.merging = pick }, use: { [pick = desk.alone] in if let pick { desk.use(pick, anyway: true) } }))
            .fullScreenCover(item: $desk.trying) { LayoutTryView(pick: $0.pick, page: $0.page) }
            .overlay(alignment: .bottom) {
                if let using = desk.using {
                    LayoutNote(name: using.name, words: using.step.words, busy: using.step != .done) {
                        if using.step == .done { Button { desk.used(); openSection(.discover) } label: { LayoutNote<EmptyView>.face(L10n.text("See It")) }.buttonStyle(.plain).accessibilityIdentifier("playerLayouts.see") }
                    }
                    .accessibilityIdentifier("playerLayouts.using")
                    .task(id: using.step) { guard using.step == .done else { return }; try? await Task.sleep(for: .seconds(6)); if !Task.isCancelled { desk.used() } }
                } else if let layout = desk.published {
                    LayoutNote(name: layout.name, words: L10n.text("It's in the store now")) {
                        ShareLink(item: layout.link, subject: Text(layout.name), preview: SharePreview(layout.name)) { LayoutNote<EmptyView>.face(L10n.text("Share Link")) }.buttonStyle(.plain).accessibilityIdentifier("playerLayouts.shareNew")
                    }
                    .accessibilityIdentifier("playerLayouts.published.note")
                    .task(id: layout.id) { try? await Task.sleep(for: .seconds(12)); if !Task.isCancelled { withAnimation(.smooth(duration: 0.3)) { desk.published = nil } } }
                } else if let copy = desk.duplicated {
                    LayoutNote(name: copy.displayName, words: L10n.text("Added to My Layouts")) {
                        Button { PlayerLayoutLibrary.shared.choose(copy.id); UISelectionFeedbackGenerator().selectionChanged(); withAnimation(.snappy(duration: 0.3)) { desk.duplicated = nil } } label: { LayoutNote<EmptyView>.face(L10n.text("Use")) }.buttonStyle(.plain)
                    }
                    .accessibilityIdentifier("playerLayouts.duplicated")
                    .task(id: copy.id) { try? await Task.sleep(for: .seconds(6)); if !Task.isCancelled { withAnimation(.smooth(duration: 0.3)) { desk.duplicated = nil } } }
                }
            }
            .sheet(isPresented: $desk.picking) { LayoutPicker { pick, name in desk.copy(pick, named: name) } }
            .sheet(isPresented: $desk.signingIn) {
                NavigationStack { AccountView().toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Done")) { desk.signingIn = false } } } }
            }
            .alert(L10n.text("Rename"), isPresented: Binding(get: { desk.naming != nil }, set: { if !$0 { desk.naming = nil } }), presenting: desk.naming) { item in
                TextField(L10n.text("Name"), text: $name, prompt: Text(item.name))
                Button(L10n.text("Cancel"), role: .cancel) {}
                Button(L10n.text("Save")) { PlayerLayoutLibrary.shared.note(item.id, name) }
            }
            .alert(L10n.text("Copy & Edit"), isPresented: Binding(get: { desk.copying != nil }, set: { if !$0 { desk.copying = nil } }), presenting: desk.copying) { pick in
                TextField(L10n.text("Name"), text: $name)
                Button(L10n.text("Cancel"), role: .cancel) {}
                Button(L10n.text("Create")) { desk.copy(pick, named: name.isEmpty ? pick.name : name) }
            } message: { _ in Text(L10n.text("This makes a layout of your own that starts out the same.")) }
            .onChange(of: desk.naming) { _, item in if let item { name = item.note ?? "" } }
            .onChange(of: desk.copying) { _, pick in if let pick { name = L10n.text("My %@", pick.name) } }
    }
}

/// What just happened to a layout, at the foot of the page, with what comes next.
struct LayoutNote<Next: View>: View {
    let name: String, words: String
    var busy = false
    @ViewBuilder let next: () -> Next
    var body: some View {
        HStack(spacing: 14) {
            if busy { ProgressView() } else { Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(Brand.accent).transition(.scale.combined(with: .opacity)) }
            VStack(alignment: .leading, spacing: 1) { Text(name).font(.subheadline.weight(.semibold)).lineLimit(1); Text(words).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 8)
            next()
        }
        .padding(.leading, 18).padding(.trailing, 12).frame(height: 62).frame(maxWidth: 460).background(.thickMaterial, in: Capsule()).shadow(color: .black.opacity(0.2), radius: 16, y: 6)
        .padding(.horizontal, 16).padding(.bottom, 12)
        .transition(.move(edge: .bottom).combined(with: .opacity)).accessibilityElement(children: .contain)
    }
    static func face(_ words: String) -> some View { Text(words).font(.subheadline.weight(.semibold)).foregroundStyle(Brand.onAccent).padding(.horizontal, 18).frame(height: 36).background(Brand.accent, in: Capsule()).fixedSize() }
}

extension LayoutStep {
    var words: String { switch self { case .getting: L10n.text("Getting the Layout…"); case .drawing: L10n.text("Drawing the Pages…"); case .done: L10n.text("It's in use now") } }
}

/// A layout to run with samples in it, from a page of it on.
struct LayoutTry: Identifiable { let pick: LayoutPick; var page: LayoutProject.Page?; var id: String { pick.id } }

/// The menu of a layout: everything that isn't a button of its own.
struct LayoutMenu: View {
    let pick: LayoutPick
    let desk: LayoutDesk
    /// Not on a page with a button of its own for it.
    var shares = true
    var body: some View {
        let item = pick.item
        if let item, item.isOwn {
            Button { desk.edit(item) } label: { Label(L10n.text("Edit"), menuIcon: "square.and.pencil") }
        }
        if !pick.locked { Button { desk.trying = .init(pick: pick) } label: { Label(L10n.text("Visual Preview"), menuIcon: "eye") } }
        // One's own is duplicated; from any other one's own is made.
        if let item, item.isOwn { Button { desk.duplicate(item) } label: { Label(L10n.text("Duplicate Project"), menuIcon: "doc.on.doc") }.accessibilityIdentifier("playerLayouts.duplicate") }
        else if pick.copies { Button { desk.copying = pick } label: { Label(L10n.text("Copy & Edit"), menuIcon: "doc.on.doc") } }
        if !LayoutMergeView.targets(pick).isEmpty { Button { desk.merging = pick } label: { Label(L10n.text("Add to My Project"), menuIcon: "plus") } }
        if shares, let id = pick.shared { ShareLink(item: LayoutStore.link(id), subject: Text(pick.name), preview: SharePreview(pick.name)) { Label(L10n.text("Share Link"), menuIcon: "link") }.accessibilityIdentifier("playerLayouts.share") }
        if let layout = pick.offered { Button { desk.pricing = layout } label: { Label(L10n.text("Price & Access"), menuIcon: "tag") }.accessibilityIdentifier("playerLayouts.terms") }
        if let item {
            Button { desk.naming = item } label: { Label(L10n.text("Rename"), menuIcon: "pencil") }
            if item.isOwn {
                Button { desk.publish(item) } label: { Label(L10n.text(LayoutShop.shared.published(item) == nil ? "Publish to the Store" : "Update in the Store"), menuIcon: "square.and.arrow.up") }
                if let layout = LayoutShop.shared.published(item) { Button(role: .destructive) { desk.takeDown(layout) } label: { Label(L10n.text("Take Down from the Store"), menuIcon: "xmark") } }
            } else {
                Button { desk.update(item) } label: { Label(L10n.text("Update"), menuIcon: "arrow.clockwise") }
            }
            if let address = item.address { Button { UIPasteboard.general.string = address.absoluteString } label: { Label(L10n.text("Copy Address"), menuIcon: "link") } }
            Button(role: .destructive) { PlayerLayoutLibrary.shared.remove(item.id) } label: { Label(L10n.text("Remove"), menuIcon: "trash") }
        } else if case .store(let layout) = pick, LayoutShop.shared.mine(layout.id) != nil {
            // Published from another device, or removed here since.
            Button(role: .destructive) { desk.takeDown(layout) } label: { Label(L10n.text("Take Down from the Store"), menuIcon: "xmark") }
        }
    }
}

/// What a layout costs, what the viewer has and what is left of it, before it is paid for.
struct LayoutBuyView: View {
    @State var layout: LayoutStore.Layout
    let done: (LayoutStore.Layout) -> Void
    @State private var paying = false
    @State private var failure: String?
    @State private var tall: CGFloat = 420
    @Environment(\.dismiss) private var dismiss
    private var points: Account.Points? { AccountStore.shared.account?.points }
    private var balance: Int { points?.balance ?? 0 }
    private var missing: Int { max(0, layout.cost - balance) }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    HStack(spacing: 16) {
                        LayoutPhone(url: layout.shots.first?.url, page: layout.shots.first.flatMap { LayoutProject.Page(rawValue: $0.page) }, width: 72)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(layout.name).font(.title2.weight(.bold)).lineLimit(2)
                            if let person = layout.person { HStack(spacing: 6) { AudienceAvatar(person: person, size: 20); Text(person.shownName).lineLimit(1) }.font(.subheadline).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                    }
                    VStack(spacing: 0) {
                        line(L10n.text("Price"), layout.cost)
                        Divider().padding(.leading, 16)
                        line(L10n.text("Your Points"), balance)
                        if missing == 0 { Divider().padding(.leading, 16); line(L10n.text("Left After"), balance - layout.cost) }
                    }.background(.primary.opacity(0.06), in: .rect(cornerRadius: 20, style: .continuous))
                    VStack(spacing: 12) {
                        if missing > 0 {
                            Text(missing == 1 ? L10n.text("You need 1 more point.") : L10n.text("You need %lld more points.", missing)).font(.headline)
                            RouteLink { PointsGuideView(offersSignIn: false) } label: { Text(L10n.text("How Points Work")).font(.headline).foregroundStyle(Brand.onAccent).frame(maxWidth: .infinity, minHeight: 50).background(Brand.accent, in: Capsule()) }.buttonStyle(.plain)
                        } else {
                            Button(action: pay) {
                                HStack(spacing: 8) { if paying { ProgressView().tint(MemberCard.ink) } else { Image(systemName: "star.fill").font(.subheadline) }; Text(L10n.text("Buy and Use")) }
                                    .font(.headline).foregroundStyle(MemberCard.ink).frame(maxWidth: .infinity, minHeight: 50).background(MemberCard.gold, in: Capsule())
                            }.buttonStyle(.plain).disabled(paying).accessibilityIdentifier("playerLayouts.pay")
                        }
                        if let failure { Text(failure).font(.subheadline).foregroundStyle(Brand.rose).multilineTextAlignment(.center).accessibilityIdentifier("playerLayouts.buyFailure") }
                        Text(L10n.text("All of the points go to its maker. You keep the layout and get its later versions. Your place on the leaderboard doesn't change.")).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                }.padding(20).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle(L10n.text("Buy Layout")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() }.disabled(paying) } }
        }
        .presentationDetents([.height(tall + 70), .large]).interactiveDismissDisabled(paying)
        .task { await AccountStore.shared.refresh() }
    }
    private func line(_ name: String, _ points: Int) -> some View {
        HStack { Text(name); Spacer(); Image(systemName: "star.fill").font(.caption).foregroundStyle(MemberCard.gold); Text(points.formatted()).fontWeight(.semibold).monospacedDigit().contentTransition(.numericText()) }
            .padding(.horizontal, 16).frame(minHeight: 50).accessibilityElement(children: .combine)
    }
    private func pay() {
        paying = true; failure = nil
        Task {
            do { try await LayoutShop.shared.buy(layout); UINotificationFeedbackGenerator().notificationOccurred(.success); dismiss(); done(layout) }
            catch is CancellationError {}
            catch {
                failure = error.localizedDescription
                // The new price is shown before anything is paid.
                if case .priceChanged = error as? LayoutStore.Failure, let now = try? await LayoutStore.layout(layout.id) { withAnimation(.snappy(duration: 0.3)) { layout = now } }
                await AccountStore.shared.refresh()
            }
            paying = false
        }
    }
}

/// The pages of a layout to swipe through, in phones, over their own light.
struct LayoutStage3: View {
    let pick: LayoutPick
    let phone: CGFloat
    @Binding var shown: LayoutProject.Page?
    var tapped: ((LayoutProject.Page) -> Void)?
    var glow: (URL?) -> Void
    var body: some View {
        LayoutPictures(pick: pick) { pictures in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 18) {
                    ForEach(pictures, id: \.page) { one in
                        VStack(spacing: 12) {
                            LayoutPhone(url: one.url, page: one.page, width: one.page == .player ? phone * 0.7 : phone, failure: one.failure)
                                .shadow(color: .black.opacity(0.35), radius: 22, y: 14)
                                .frame(height: LayoutPhone.height(phone) * 1.03)
                            Text(PlayerLayoutsView.name(one.page)).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.85))
                        }
                        .scrollTransition(.interactive, axis: .horizontal) { view, phase in view.scaleEffect(1 - abs(phase.value) * 0.08).opacity(1 - abs(phase.value) * 0.3) }
                        .onTapGesture { tapped?(one.page) }.accessibilityAddTraits(tapped == nil ? [] : .isButton)
                        .id(one.page)
                    }
                }.scrollTargetLayout()
            }
            .contentMargins(.horizontal, 24, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
            .scrollPosition(id: $shown, anchor: .leading)
            .frame(height: LayoutPhone.height(phone) * 1.03 + 34)
            .onChange(of: (pictures.first { $0.page == shown } ?? pictures.first)?.url, initial: true) { _, url in if let url { glow(url) } }
        }
    }
}

/// The light behind the top of a page about one layout: it changes with the page that is shown and runs out into the app's own ground.
struct LayoutLight: View {
    let url: URL?
    let height: CGFloat
    var body: some View {
        ZStack { Color(white: 0.16); LayoutGlow(url: url).id(url).transition(.opacity) }
            .animation(.smooth(duration: 0.6), value: url)
            .overlay { LinearGradient(colors: [.black.opacity(0.3), .black.opacity(0.12), .black.opacity(0.4)], startPoint: .top, endPoint: .bottom) }
            .frame(height: height)
            .mask { LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.86), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            .accessibilityHidden(true)
    }
}

/// How far the picture at the top of a page has gone under the bar.
enum LayoutTop { case rest, under, past }
struct LayoutPast: ViewModifier {
    @Binding var past: LayoutTop
    func body(content: Content) -> some View {
        content.onGeometryChange(for: LayoutTop.self) { room in let place = room.frame(in: .scrollView); return place.maxY < 110 ? .past : place.minY < -24 ? .under : .rest } action: { now in withAnimation(.easeOut(duration: 0.2)) { past = now } }
    }
}
/// The bar over it: nothing of its own while the picture is under it.
struct LayoutBar: ViewModifier {
    let past: LayoutTop
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let base = content.barsColorScheme(past == .past ? scheme : .dark)
        if #available(iOS 26, *) { base.scrollEdgeEffectStyle(.soft, for: .top).scrollEdgeEffectHidden(past == .rest, for: .top) } else { base.toolbarBackground(past == .rest ? .hidden : .automatic, for: .navigationBar) }
    }
}

/// The layout in use, at the top of the page.
struct LayoutHero: View {
    let pick: LayoutPick
    let desk: LayoutDesk
    let width: CGFloat
    let top: CGFloat
    @State private var shown: LayoutProject.Page?
    @State private var url: URL?
    @State private var tall: CGFloat = 700
    private var wide: Bool { width > 700 }
    var body: some View {
        let stage = LayoutStage3(pick: pick, phone: wide ? 230 : min(width * 0.54, 230), shown: $shown) { url = $0 }
        Group {
            if wide { HStack(alignment: .center, spacing: 24) { words.frame(width: min(width * 0.36, 380)).padding(.leading, 28); stage.clipped() } }
            else { VStack(alignment: .leading, spacing: 24) { words.padding(.horizontal, 24); stage } }
        }
        .padding(.top, top + 12).padding(.bottom, 28)
        .environment(\.colorScheme, .dark)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
        .background(alignment: .bottom) { LayoutLight(url: url, height: tall + 500) }
        .onChange(of: pick.id) { shown = nil }
    }
    private var words: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("In Use")).font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
            Text(pick.name).font(.system(size: 40, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6).foregroundStyle(.white)
            Text(pick.author).font(.subheadline).foregroundStyle(.white.opacity(0.75))
            HStack(spacing: 10) {
                if let item = pick.item, item.isOwn {
                    Button(L10n.text("Edit")) { desk.edit(item) }.buttonStyle(LayoutButtonStyle())
                    Button(L10n.text(LayoutShop.shared.published(item) == nil ? "Publish" : "Update in Store")) { desk.publish(item) }.buttonStyle(LayoutButtonStyle(prominent: false))
                } else if pick.copies {
                    Button(L10n.text("Customize")) { desk.copying = pick }.buttonStyle(LayoutButtonStyle())
                }
                if pick.item != nil {
                    Menu { LayoutMenu(pick: pick, desk: desk) } label: { Image(systemName: "ellipsis").font(.headline).foregroundStyle(.white).frame(width: 48, height: 48).background(.white.opacity(0.2), in: Circle()) }
                        .accessibilityLabel(L10n.text("More"))
                }
                if desk.busy == pick.id { ProgressView().tint(.white) }
            }.padding(.top, 12)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One of Yingxia's themes across the page: three of its pages stand beside its name.
struct LayoutThemeCard: View {
    let pick: LayoutPick
    var body: some View {
        LayoutPictures(pick: pick, most: 3) { pictures in
            let upright = pictures.filter { $0.page != .player }
            ZStack(alignment: .bottomLeading) {
                LayoutGlow(url: upright.first?.url)
                GeometryReader { room in
                    let phone = room.size.width * 0.44
                    ZStack {
                        ForEach(Array(upright.enumerated().reversed()), id: \.offset) { index, one in
                            LayoutPhone(url: one.url, page: one.page, width: index == 0 ? phone : phone * 0.84, failure: one.failure)
                                .rotationEffect(.degrees([0, -8, 8][index]), anchor: .bottom)
                                .offset(x: [0, -phone * 0.72, phone * 0.72][index], y: index == 0 ? 0 : phone * 0.24)
                                .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                        }
                    }.frame(width: room.size.width).offset(y: 26).accessibilityHidden(true)
                }
                LinearGradient(stops: [.init(color: .clear, location: 0.42), .init(color: .black.opacity(0.78), location: 0.82)], startPoint: .top, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 5) {
                    Text(pick.name).font(.system(size: 28, weight: .bold))
                    Text(pick.about).font(.subheadline).opacity(0.85).lineLimit(2)
                }.foregroundStyle(.white).padding(20)
            }
        }
        .frame(height: 430).clipShape(.rect(cornerRadius: 30, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1) }
        .overlay(alignment: .topTrailing) { if pick.inUse { LayoutBadge(text: L10n.text("In Use"), symbol: "checkmark").padding(14) } }
        .overlay(alignment: .topLeading) { if case .store(let layout) = pick, layout.proOnly { LayoutPro(locked: pick.needsPro).padding(14) } }
        .contentShape(.rect).accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }
}

/// A layout's own page: all of its screens to swipe through before it is put in use.
struct LayoutDetailPage: View {
    let first: LayoutPick
    @State private var fresh: LayoutStore.Layout?
    @State private var desk = LayoutDesk()
    @State private var shown: LayoutProject.Page?
    @State private var url: URL?
    @State private var width: CGFloat = 0
    @State private var tall: CGFloat = 760
    @State private var past = LayoutTop.rest
    @State private var reporting = false
    @State private var reported = false
    @Environment(\.dismiss) private var dismiss
    init(_ pick: LayoutPick) { first = pick }
    private var pick: LayoutPick { fresh.map(LayoutPick.store) ?? first }
    private var layout: LayoutStore.Layout? { if case .store(let layout) = pick { layout } else { nil } }
    private var isMine: Bool { layout.map { LayoutShop.shared.mine($0.id) != nil } ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 26) {
                    head.padding(.horizontal, 24)
                    LayoutStage3(pick: pick, phone: min(max(width * 0.58, 180), 270), shown: $shown, tapped: pick.locked ? nil : { desk.trying = .init(pick: pick, page: $0) }) { url = $0 }
                }
                .padding(.top, 12).padding(.bottom, 40)
                .environment(\.colorScheme, .dark)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
                .background(alignment: .bottom) { LayoutLight(url: url, height: tall + 500) }
                .modifier(LayoutPast(past: $past))
                facts.padding(.horizontal, 24)
            }
            .padding(.bottom, 40)
        }
        .background { Backdrop() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .modifier(LayoutBar(past: past))
        .navigationTitle(past == .past ? pick.name : "").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let id = pick.shared {
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: LayoutStore.link(id), subject: Text(pick.name), preview: SharePreview(pick.name)) { Label(L10n.text("Share Link"), systemImage: "square.and.arrow.up") }.accessibilityIdentifier("playerLayouts.shareLink")
                }
            }
            if pick.item != nil || layout?.person != nil {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        LayoutMenu(pick: pick, desk: desk, shares: false)
                        if layout?.person != nil, !isMine { Button { desk.signedIn { reporting = true } } label: { Label(L10n.text("Report"), menuIcon: "flag") } }
                    } label: { Label(L10n.text("More"), systemImage: "ellipsis") }
                }
            }
        }
        .layoutDesk(desk)
        .confirmationDialog(L10n.text("What is wrong with this layout?"), isPresented: $reporting, titleVisibility: .visible) {
            ForEach(["It doesn't work", "It copies someone else's work", "It shows something offensive"], id: \.self) { reason in
                Button(L10n.text(reason)) { if let layout { desk.run(layout.id) { try await AccountStore.shared.reportLayout(layout.id, reason); reported = true } } }
            }
        }
        .alert(L10n.text("Thank you. We'll look at it."), isPresented: $reported) { Button(L10n.text("OK")) {} }
        .task(id: [pick.inUse ? 1 : 0, pick.offered?.cost ?? 0, pick.offered?.proOnly == true ? 1 : 0, pick.offered?.copies == true ? 1 : 0]) { if let layout, let now = try? await LayoutStore.layout(layout.id) { fresh = now } }
        // A layout only kept here is gone once it is removed.
        .onChange(of: PlayerLayoutLibrary.shared.items) { if case .mine = first, pick.item == nil { dismiss() } }
        // Taken down, it is no more.
        .onChange(of: isMine) { was, now in if was, !now, AccountStore.shared.signedIn { dismiss() } }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(pick.name).font(.system(size: 36, weight: .bold)).foregroundStyle(.white)
                    if let person = layout?.person, let id = person.id {
                        RouteLink { LayoutStorePage(title: person.shownName, by: id) } label: {
                            HStack(spacing: 8) { AudienceAvatar(person: person, size: 26); Text(person.shownName).font(.subheadline.weight(.semibold)); Image(systemName: "chevron.right").font(.caption2.weight(.bold)).opacity(0.6) }.foregroundStyle(.white)
                        }.buttonStyle(.plain)
                    } else { Text(pick.author).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.75)) }
                }
                Spacer(minLength: 0)
                if let layout, !isMine { heart(layout) }
            }
            buttons.padding(.top, 8)
            if isMine, let layout {
                // What others see of it in the store.
                if layout.proOnly || layout.cost > 0 { HStack(spacing: 6) { if layout.proOnly { LayoutPro(locked: false) }; if layout.cost > 0 { LayoutPrice(points: layout.cost) } }.padding(.top, 4) }
            } else if let layout, layout.proOnly {
                HStack(spacing: 8) { MemberTag(kind: .pro); Text(L10n.text("Only for Pro members. You keep it if your Pro ends.")).fixedSize(horizontal: false, vertical: true) }
                    .font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.85)).padding(.top, 4).accessibilityElement(children: .combine).accessibilityIdentifier("playerLayouts.proNote")
            }
            if isMine, layout?.hidden == true { Label(L10n.text("Hidden: only you can see it in the store now."), systemImage: "eye.slash").font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.85)) }
            if let failure = desk.failure { Text(failure).font(.footnote).foregroundStyle(.white).padding(12).background(Brand.rose.opacity(0.75), in: .rect(cornerRadius: 14)).textSelection(.enabled) }
        }.frame(maxWidth: 620, alignment: .leading)
    }
    private struct Act { let title: String, symbol: String, id: String, run: () -> Void }
    /// Beside Use, what else can be done with it, in the order it is shown.
    private var acts: [Act] {
        // Only its pictures can be seen before it is bought.
        guard !pick.locked else { return [] }
        var all = [Act(title: L10n.text("Visual Preview"), symbol: "play.fill", id: "playerLayouts.try") { desk.trying = .init(pick: pick, page: shown) }]
        if let item = pick.item, item.isOwn {
            all.append(Act(title: L10n.text("Edit"), symbol: "pencil", id: "playerLayouts.edit") { desk.edit(item) })
            all.append(Act(title: L10n.text("Duplicate Project"), symbol: "plus.square.on.square", id: "playerLayouts.copyOwn") { desk.duplicate(item) })
            if let layout = pick.offered { all.append(Act(title: L10n.text("Price & Access"), symbol: "tag", id: "playerLayouts.pricing") { desk.pricing = layout }) }
        } else if let layout = pick.offered {
            // Published from another device.
            all.append(Act(title: L10n.text("Price & Access"), symbol: "tag", id: "playerLayouts.pricing") { desk.pricing = layout })
        } else {
            if pick.copies { all.append(Act(title: L10n.text("Copy & Edit"), symbol: "pencil", id: "playerLayouts.copy") { desk.copying = pick }) }
            if !LayoutMergeView.targets(pick).isEmpty { all.append(Act(title: L10n.text("Add to My Project"), symbol: "plus", id: "playerLayouts.merge") { desk.merging = pick }) }
        }
        return all
    }
    /// Two equal columns from edge to edge. Use has a row of its own when the others fill theirs.
    private var buttons: some View {
        let acts = acts, beside = acts.count % 2
        return VStack(spacing: 10) {
            HStack(spacing: 10) { use; ForEach(acts.prefix(beside), id: \.id, content: button) }
            ForEach(Array(stride(from: beside, to: acts.count, by: 2)), id: \.self) { first in HStack(spacing: 10) { ForEach(acts[first..<first + 2], id: \.id, content: button) } }
        }
    }
    @ViewBuilder private var use: some View {
        if pick.needsPro {
            // Where Pro isn't offered there is nothing to get, and the line below says why.
            if !AccountStore.shared.proAvailable { Button(L10n.text("Use")) {}.buttonStyle(LayoutButtonStyle(fills: true)).disabled(true) }
            else if AccountStore.shared.signedIn { RouteLink { StoreView() } label: { gold(L10n.text("Get Pro to Use It")) }.buttonStyle(.plain).accessibilityIdentifier("playerLayouts.getPro") }
            // Their account may have Pro.
            else { Button { desk.signedIn {} } label: { gold(L10n.text("Sign In to Use It")) }.buttonStyle(.plain).accessibilityIdentifier("playerLayouts.proSignIn") }
        } else if pick.locked, let layout {
            Button { desk.buy(layout) } label: { HStack(spacing: 7) { Image(systemName: "star.fill").font(.subheadline); Text(layout.cost == 1 ? L10n.text("Buy for 1 Point") : L10n.text("Buy for %lld Points", layout.cost)).monospacedDigit() } }
                .buttonStyle(LayoutButtonStyle(fills: true)).accessibilityIdentifier("playerLayouts.buy")
        } else { useIt }
    }
    private func gold(_ words: String) -> some View {
        HStack(spacing: 7) { Image(systemName: "lock.fill").font(.subheadline); Text(words) }
            .font(.headline).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(MemberCard.ink).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 48).background(MemberCard.gold, in: Capsule()).contentShape(.capsule)
    }
    private var useIt: some View {
        Button { desk.use(pick) } label: { HStack(spacing: 8) { if desk.busy == pick.id { ProgressView().tint(.black) } else if pick.inUseWhole { Image(systemName: "checkmark") }; Text(L10n.text(pick.inUseWhole ? "In Use" : "Use")) } }
            .buttonStyle(LayoutButtonStyle(fills: true)).disabled(pick.inUseWhole && desk.busy == nil).accessibilityIdentifier("playerLayouts.use")
    }
    private func button(_ act: Act) -> some View {
        // A long name goes without its symbol.
        Button(action: act.run) { ViewThatFits(in: .horizontal) { HStack(spacing: 7) { Image(systemName: act.symbol).font(.subheadline.weight(.semibold)); Text(act.title) }; Text(act.title) } }
            .buttonStyle(LayoutButtonStyle(prominent: false, fills: true)).accessibilityLabel(act.title).accessibilityIdentifier(act.id)
    }
    private func heart(_ layout: LayoutStore.Layout) -> some View {
        let on = LayoutShop.shared.liked.contains(layout.id)
        return Button {
            desk.signedIn { Task { do { try await LayoutShop.shared.like(layout.id, !on) } catch { desk.failure = error.localizedDescription } } }
        } label: {
            Image(systemName: on ? "heart.fill" : "heart").font(.headline).foregroundStyle(on ? Brand.rose : .white).frame(width: 48, height: 48).background(.white.opacity(0.2), in: Circle()).symbolEffect(.bounce, value: on)
        }.buttonStyle(.plain).accessibilityLabel(L10n.text("Like")).accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var facts: some View {
        VStack(alignment: .leading, spacing: 28) {
            if !pick.about.isEmpty { Text(pick.about).font(.title3).fixedSize(horizontal: false, vertical: true) }
            if let layout {
                HStack(spacing: 0) {
                    if layout.uses > 0 { fact(layout.uses.formatted(.number.notation(.compactName)), L10n.text("People Use It")) }
                    if isMine, let sold = layout.sold ?? LayoutShop.shared.mine(layout.id)?.sold, sold > 0 { fact(sold.formatted(.number.notation(.compactName)), L10n.text("Sold")) }
                    if layout.likes > 0 { fact(layout.likes.formatted(.number.notation(.compactName)), L10n.text("Likes")) }
                    fact("\(layout.version)", L10n.text("Version"))
                    fact(Date(timeIntervalSince1970: layout.updated > 1e11 ? layout.updated / 1000 : layout.updated).formatted(.dateTime.month(.abbreviated).day()), L10n.text("Updated"))
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.text("Pages It Changes")).font(.title3.weight(.bold))
                Text(pick.pages.map(PlayerLayoutsView.name).joined(separator: " · ")).foregroundStyle(.secondary)
                if let origin = layout?.copyOf { Text(L10n.text("Made from “%@”", origin.title)).foregroundStyle(.secondary) }
            }
            if let history = layout?.history, history.contains(where: { !$0.notes.isEmpty }) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L10n.text("What's New")).font(.title3.weight(.bold))
                    ForEach(history.filter { !$0.notes.isEmpty }.prefix(6), id: \.version) { one in
                        VStack(alignment: .leading, spacing: 3) { Text(L10n.text("Version %lld", one.version)).font(.subheadline.weight(.semibold)); Text(one.notes).font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
            }
        }.frame(maxWidth: 620, alignment: .leading)
    }
    private func fact(_ value: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) { Text(value).font(.title3.weight(.bold)).monospacedDigit(); Text(name).font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

extension LayoutPick {
    /// The layout of the store others get with a link: this one, the one it was added from, or what the viewer published of it.
    @MainActor var shared: String? {
        switch self {
        case .store(let layout): layout.hidden == true ? nil : layout.id
        default: item.flatMap { item in item.store ?? LayoutShop.shared.published(item).flatMap { $0.hidden == true ? nil : $0.id } }
        }
    }
}

/// A layout someone shared, opened by its link.
struct LayoutLinkPage: View {
    let id: String
    @State private var layout: LayoutStore.Layout?
    @State private var failure: String?
    @State private var gone = false
    @State private var tries = 0
    var body: some View {
        if let layout { LayoutDetailPage(.store(layout)) } else {
            Group {
                if let failure {
                    EmptyResults(symbol: gone ? "square.stack" : "wifi.exclamationmark", title: gone ? failure : L10n.text("The store can't be reached"), message: gone ? nil : failure) {
                        if gone { RouteLink { LayoutStorePage() } label: { Text(L10n.text("Layout Store")) }.controlButton() } else { Button(L10n.text("Try Again")) { self.failure = nil; tries += 1 }.controlButton() }
                    }
                } else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background { Backdrop() }
            .navigationTitle(L10n.text("Layout Store")).navigationBarTitleDisplayMode(.inline)
            .task(id: tries) {
                do { let found = try await LayoutStore.layout(id); withAnimation(.smooth(duration: 0.3)) { layout = found } }
                catch is CancellationError {} catch { gone = (error as? LayoutStore.Failure) == .refused("not_found"); failure = error.localizedDescription }
            }
        }
    }
}

/// The store, or what one person published there.
struct LayoutStorePage: View {
    var title: String?
    var by: String?
    var kind: LayoutStore.Kind? = .store
    @State var sort = LayoutStore.Sort.popular
    @State private var page: LayoutProject.Page?
    @State private var query = ""
    @State private var layouts: [LayoutStore.Layout] = []
    @State private var next: Int?
    @State private var loading = true
    @State private var failure: String?
    @State private var tries = 0
    private struct Ask: Hashable { let sort: LayoutStore.Sort, page: LayoutProject.Page?, query: String, tries: Int }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if by == nil {
                    ChipRow {
                        HStack(spacing: 8) {
                            chip(L10n.text("All"), nil)
                            ForEach(LayoutShots.order, id: \.self) { chip(PlayerLayoutsView.name($0), $0) }
                        }.padding(.horizontal, 20)
                    }
                }
                if layouts.isEmpty {
                    if loading { ProgressView().frame(maxWidth: .infinity, minHeight: 300) }
                    else if let failure { EmptyResults(symbol: "wifi.exclamationmark", title: L10n.text("The store can't be reached"), message: failure) { Button(L10n.text("Try Again")) { tries += 1 }.controlButton() } }
                    else { EmptyResults(symbol: "square.stack", title: L10n.text("No layouts here yet"), message: L10n.text("Make one and publish it: it could be the first."), hasActions: false) { EmptyView() } }
                } else {
                    LayoutGrid(layouts: layouts) { if $0.id == layouts.last?.id { more() } }.padding(.horizontal, 20)
                    if next != nil { ProgressView().frame(maxWidth: .infinity) }
                }
            }.padding(.vertical, 12)
        }
        .background { Backdrop() }
        .navigationTitle(title ?? L10n.text("Layout Store")).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: L10n.text("Search Layouts"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu { Picker(L10n.text("Sort"), selection: $sort) { Text(L10n.text("Popular")).tag(LayoutStore.Sort.popular); Text(L10n.text("New")).tag(LayoutStore.Sort.new); Text(L10n.text("Featured")).tag(LayoutStore.Sort.featured) } } label: { Label(L10n.text("Sort"), systemImage: "arrow.up.arrow.down") }
            }
        }
        .task(id: Ask(sort: sort, page: page, query: query, tries: tries)) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            loading = true; failure = nil
            do {
                // A pasted link is that layout.
                if let id = AppLink.layout(in: query) {
                    let found = try await LayoutStore.layout(id)
                    withAnimation(.smooth(duration: 0.3)) { layouts = [found]; next = nil }
                    loading = false
                    return
                }
                let found = try await LayoutStore.list(kind, sort: sort, page: page, by: by, query: query.trimmingCharacters(in: .whitespaces), pro: AccountStore.shared.proAvailable)
                withAnimation(.smooth(duration: 0.3)) { layouts = found.layouts; next = found.next }
            } catch is CancellationError { return } catch { layouts = []; failure = error.localizedDescription }
            loading = false
        }
    }
    private func chip(_ name: String, _ value: LayoutProject.Page?) -> some View {
        Button { page = value } label: { Text(name).font(.subheadline.weight(.medium)).foregroundStyle(page == value ? AnyShapeStyle(Brand.onAccent) : AnyShapeStyle(.primary)).padding(.horizontal, 14).frame(height: 36).background(page == value ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary.opacity(0.08)), in: Capsule()) }
            .buttonStyle(.plain).accessibilityAddTraits(page == value ? .isSelected : [])
    }
    private func more() {
        guard let from = next, !loading else { return }
        loading = true
        Task {
            let asked = Ask(sort: sort, page: page, query: query, tries: tries)
            let found = try? await LayoutStore.list(kind, sort: sort, page: page, by: by, query: query.trimmingCharacters(in: .whitespaces), offset: from, pro: AccountStore.shared.proAvailable)
            // Another list was asked for meanwhile.
            guard asked == Ask(sort: sort, page: page, query: query, tries: tries) else { return }
            if let found { layouts += found.layouts.filter { one in !layouts.contains { $0.id == one.id } } }
            next = found?.next; loading = false
        }
    }
}

struct LayoutGrid: View {
    let layouts: [LayoutStore.Layout]
    var appeared: (LayoutStore.Layout) -> Void = { _ in }
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 158, maximum: 260), spacing: 14, alignment: .top)], spacing: 24) {
            ForEach(layouts) { layout in
                RouteLink { LayoutDetailPage(.store(layout)) } label: { LayoutCard(pick: .store(layout)) }.buttonStyle(.plain).onAppear { appeared(layout) }
            }
        }
    }
}

/// New Project: which layout it starts from.
struct LayoutPicker: View {
    let create: (LayoutPick, String) -> Void
    @State private var picked = LayoutPick.standard
    @State private var name = ""
    @State private var found: [LayoutStore.Layout] = []
    @State private var query = ""
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss
    private var shop: LayoutShop { .shared }
    private var own: [LayoutPick] { PlayerLayoutLibrary.shared.items.filter { $0.isOwn || $0.store == nil }.map(LayoutPick.mine) }
    private var store: [LayoutStore.Layout] { (query.isEmpty ? shop.popular + shop.fresh.filter { one in !shop.popular.contains { $0.id == one.id } } : found).filter(\.copies) }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    if query.isEmpty {
                        shelf(L10n.text("From Yingxia"), [.standard] + (shop.themes.isEmpty ? [.example] : shop.themes.filter(\.copies).map(LayoutPick.store)))
                        if !own.isEmpty { shelf(L10n.text("My Layouts"), own) }
                    }
                    if !store.isEmpty { shelf(L10n.text("From the Store"), store.map(LayoutPick.store)) }
                    else if !query.isEmpty { EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Results"), hasActions: false) { EmptyView() } }
                }.padding(20)
            }
            .background { Backdrop() }
            .navigationTitle(L10n.text("Choose a Template")).navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: L10n.text("Search Layouts"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } } }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack(spacing: 10) {
                    TextField(L10n.text("Name"), text: $name, prompt: Text(L10n.text("My %@", picked.name))).focused($typing).submitLabel(.done)
                        .padding(.horizontal, 18).frame(height: 48).background(.primary.opacity(0.08), in: Capsule())
                    Button { let chosen = name.trimmingCharacters(in: .whitespaces); dismiss(); create(picked, chosen.isEmpty ? L10n.text("My %@", picked.name) : chosen) } label: {
                        Text(L10n.text("Create")).font(.headline).foregroundStyle(Brand.onAccent).padding(.horizontal, 24).frame(height: 48).background(Brand.accent, in: Capsule())
                    }.buttonStyle(.plain).accessibilityIdentifier("playerLayouts.create")
                }.padding(.horizontal, 16).padding(.vertical, 10).background(.bar)
            }
        }
        .task { await shop.load() }
        .task(id: query) {
            guard !query.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let list = try? await LayoutStore.list(.store, query: query, pro: AccountStore.shared.proAvailable) else { return }
            found = list.layouts
        }
    }
    private func shelf(_ title: String, _ picks: [LayoutPick]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.weight(.bold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 14, alignment: .top)], spacing: 22) {
                ForEach(picks) { pick in
                    Button { withAnimation(.snappy(duration: 0.25)) { picked = pick } } label: {
                        LayoutCard(pick: pick, height: 236)
                            .overlay(alignment: .top) { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Brand.accent, lineWidth: 4).frame(height: 236).opacity(picked.id == pick.id ? 1 : 0) }
                            .overlay(alignment: .topLeading) { if picked.id == pick.id { Image(systemName: "checkmark.circle.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(Brand.onAccent, Brand.accent).padding(12).transition(.scale.combined(with: .opacity)) } }
                    }.buttonStyle(.plain).accessibilityAddTraits(picked.id == pick.id ? .isSelected : [])
                }
            }
        }
    }
}

/// What a layout costs and who it is for, in a form.
struct LayoutTerms: View {
    @Binding var sells: Bool
    @Binding var price: Int
    @Binding var pro: Bool
    var pricing: FocusState<Bool>.Binding
    private static let usual = [20, 50, 100, 200, 500]
    static func fits(_ sells: Bool, _ price: Int) -> Bool { !sells || LayoutStore.prices.contains(price) }
    var body: some View {
        Section {
            Toggle(L10n.text("Sell for Points"), isOn: $sells.animation(.smooth(duration: 0.3))).accessibilityIdentifier("playerLayouts.sells")
            if sells {
                HStack(spacing: 10) {
                    Image(systemName: "star.fill").font(.title2).foregroundStyle(MemberCard.gold)
                    TextField(L10n.text("Price"), value: $price, format: .number).keyboardType(.numberPad).focused(pricing).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit().accessibilityIdentifier("playerLayouts.price")
                    Text(L10n.text("Points")).foregroundStyle(.secondary)
                }.listRowSeparator(.hidden, edges: .bottom).id("price")
                HStack(spacing: 8) {
                    ForEach(Self.usual, id: \.self) { one in
                        Button { pricing.wrappedValue = false; UISelectionFeedbackGenerator().selectionChanged(); withAnimation(.snappy(duration: 0.25)) { price = one } } label: { Text(one.formatted()).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(price == one ? AnyShapeStyle(MemberCard.ink) : AnyShapeStyle(.primary)).frame(maxWidth: .infinity, minHeight: 36).background(price == one ? AnyShapeStyle(MemberCard.gold) : AnyShapeStyle(.primary.opacity(0.08)), in: Capsule()) }
                            .buttonStyle(.plain).accessibilityAddTraits(price == one ? .isSelected : [])
                    }
                }.padding(.vertical, 4)
            }
        } footer: {
            if sells {
                if LayoutStore.prices.contains(price) { Text(price == 1 ? L10n.text("You get 1 point each time someone buys it. Buyers get its later versions too. Only what you made yourself can be sold.") : L10n.text("You get all %lld points each time someone buys it. Buyers get its later versions too. Only what you made yourself can be sold.", price)) }
                else { Text(L10n.text("A layout can cost %lld to %lld points.", LayoutStore.prices.lowerBound, LayoutStore.prices.upperBound)).foregroundStyle(Brand.rose) }
            }
        }
        if AccountStore.shared.proAvailable {
            Section {
                Toggle(isOn: $pro.animation(.smooth(duration: 0.3))) { HStack(spacing: 8) { Text(L10n.text("Only for Pro Members")); MemberTag(kind: .pro).accessibilityHidden(true) } }.accessibilityIdentifier("playerLayouts.proOnly")
            } footer: { if pro { Text(L10n.text("Only people with Yingxia Pro can use it. Everyone else can see its pictures. People who already use it keep it.")) } }
        }
    }
}

/// The price of one that is in the store, and who it is for. It changes at once: nothing is sent or checked again.
struct LayoutTermsView: View {
    let layout: LayoutStore.Layout
    @State private var sells = false
    @State private var price = 50
    @State private var pro = false
    @State private var copies = true
    @State private var saving = false
    @State private var failure: String?
    @FocusState private var pricing: Bool
    @Environment(\.dismiss) private var dismiss
    private var cost: Int { sells ? price : 0 }
    private var changed: Bool { cost != layout.cost || pro != layout.proOnly || !sells && !pro && copies != layout.copies }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        LayoutPhone(url: layout.shots.first?.url, page: layout.shots.first.flatMap { LayoutProject.Page(rawValue: $0.page) }, width: 56)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(layout.name).font(.title3.weight(.bold)).lineLimit(2)
                            // As its card in the store will say.
                            HStack(spacing: 6) {
                                if pro { LayoutPro(locked: false) }
                                if sells { LayoutPrice(points: price) } else if !pro { Text(L10n.text("Free")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary) }
                            }.frame(minHeight: 28).animation(.snappy(duration: 0.25), value: [sells, pro]).contentTransition(.numericText())
                        }
                        Spacer(minLength: 0)
                    }.padding(.vertical, 4)
                }
                LayoutTerms(sells: $sells, price: $price, pro: $pro, pricing: $pricing).disabled(saving)
                if !sells, !pro { Section { Toggle(L10n.text("Let others make their own from it"), isOn: $copies).disabled(saving) } }
                Section {} footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if let failure { Text(failure).foregroundStyle(Brand.rose).accessibilityIdentifier("playerLayouts.termsFailure") }
                        Text(L10n.text("Changes apply at once. People who already have it keep it."))
                    }
                }
            }
            .formStyle(.grouped).scrollDismissesKeyboard(.interactively)
            .navigationTitle(L10n.text("Price & Access")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else { Button(L10n.text("Save"), action: save).disabled(!changed || !LayoutTerms.fits(sells, price)).accessibilityIdentifier("playerLayouts.saveTerms") }
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .onAppear { sells = layout.cost > 0; if sells { price = layout.cost }; pro = layout.proOnly; copies = layout.copies }
    }
    private func save() {
        pricing = false; saving = true; failure = nil
        Task {
            do { try await LayoutShop.shared.edit(layout.id, price: cost, pro: pro, copies: copies); UINotificationFeedbackGenerator().notificationOccurred(.success); dismiss() }
            catch is CancellationError {} catch { withAnimation(.snappy(duration: 0.3)) { failure = error.localizedDescription } }
            saving = false
        }
    }
}

/// What others see of a layout someone publishes, or publishes again.
struct LayoutPublishView: View {
    let item: PlayerLayoutLibrary.Item
    let done: (LayoutStore.Layout) -> Void
    @State private var title = ""
    @State private var summary = ""
    @State private var notes = ""
    @State private var tags: Set<String> = []
    @State private var copies = true
    @State private var sells = false
    @State private var price = 50
    @State private var pro = false
    @FocusState private var pricing: Bool
    @State private var cover: LayoutProject.Page?
    /// Some of the pages, in the order they were picked, instead of the whole project.
    @State private var parts = false
    @State private var chosen: [LayoutProject.Page] = []
    /// What the form was filled with: words of the viewer's own stay when other pages are picked.
    @State private var given = Given()
    private struct Given: Equatable { var title = "", summary = "", tags: Set<String> = [] }
    @State private var project: LayoutProject?
    @State private var taking = true
    @State private var sending = false
    @State private var step: LayoutStore.Step?
    @State private var failure: String?
    @FocusState private var typing: Bool
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    private static let tags = ["3d", "minimal", "dark", "light", "colorful", "compact", "magazine", "retro"]
    static func tagName(_ tag: String) -> String {
        switch tag { case "3d": "3D"; case "minimal": L10n.text("Minimal"); case "dark": L10n.text("Dark"); case "light": L10n.text("Light"); case "colorful": L10n.text("Colorful"); case "compact": L10n.text("Compact"); case "magazine": L10n.text("Magazine"); case "retro": L10n.text("Retro"); default: tag }
    }
    private var only: Set<LayoutProject.Page>? { parts && chosen.count < pages.count ? Set(chosen) : nil }
    private var known: LayoutStore.Layout? { LayoutShop.shared.published(item, only: only) }
    private var key: String? { project.map { LayoutShots.key($0, dark: scheme == .dark) } }
    private var shots: [LayoutProject.Page: URL] { key.flatMap { LayoutShots.shared.taken[$0] } ?? [:] }
    private var problems: [LayoutProject.Page: String] { key.flatMap { LayoutShots.shared.failures[$0] } ?? [:] }
    private var pages: [LayoutProject.Page] { project.map(LayoutShots.pages) ?? [] }
    private var ready: Bool { (parts ? !chosen.isEmpty : !taking && !shots.isEmpty) && !sending && !title.trimmingCharacters(in: .whitespaces).isEmpty && LayoutTerms.fits(sells, price) }

    var body: some View {
        NavigationStack {
            ScrollViewReader { form in
            Form {
                if pages.count > 1 {
                    Picker(L10n.text("What to Publish"), selection: $parts.animation(.smooth(duration: 0.3))) { Text(L10n.text("Whole Project")).tag(false); Text(L10n.text("Some Pages")).tag(true) }
                        .pickerStyle(.segmented).labelsHidden().listRowInsets(EdgeInsets()).listRowBackground(Color.clear).disabled(sending).accessibilityIdentifier("playerLayouts.parts")
                }
                Section {
                    ScrollView(.horizontal) {
                        HStack(spacing: 14) {
                            ForEach(parts ? [.player].filter(pages.contains) + pages.filter { $0 != .player } : pages, id: \.self) { page in
                                let on = parts ? chosen.contains(page) : cover == page
                                Button { if parts { pick(page) } else { cover = page } } label: {
                                    VStack(spacing: 8) {
                                        LayoutPhone(url: shots[page], page: page, width: page == .player ? 92 : 124, failure: problems[page]).frame(height: LayoutPhone.height(124) * 1.04).opacity(parts && !on ? 0.45 : 1)
                                        Label(on && !parts ? L10n.text("Cover Picture") : PlayerLayoutsView.name(page), systemImage: "checkmark.circle.fill").labelStyle(CoverLabel(on: on)).font(.caption.weight(.medium))
                                    }
                                }.buttonStyle(.plain).disabled(sending || shots[page] == nil).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("playerLayouts.part." + page.rawValue)
                            }
                        }.padding(.horizontal, 16).padding(.vertical, 8)
                    }.scrollIndicators(.hidden).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                } footer: {
                    Text(parts ? L10n.text("Tap the player or any other page. Only those are published, with the files they need. The first one you tap is the cover.") : problems.isEmpty ? L10n.text("The pictures show sample titles, never what you watch, read or listen to. Tap one to make it the cover.") : L10n.text("A page that doesn't work here has no picture. Fix it before you publish."))
                }
                Section {
                    TextField(L10n.text("Name"), text: $title).focused($typing)
                    TextField(L10n.text("What is it like?"), text: $summary, axis: .vertical).lineLimit(3...6).focused($typing)
                    if known != nil { TextField(L10n.text("What's new in this version?"), text: $notes, axis: .vertical).lineLimit(2...5).focused($typing) }
                }
                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 8)], spacing: 8) {
                        ForEach(Self.tags, id: \.self) { tag in
                            let on = tags.contains(tag)
                            Button { if on { tags.remove(tag) } else if tags.count < 5 { tags.insert(tag) } } label: { Text(Self.tagName(tag)).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(on ? AnyShapeStyle(Brand.onAccent) : AnyShapeStyle(.primary)).frame(maxWidth: .infinity).frame(height: 36).background(on ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary.opacity(0.08)), in: Capsule()) }
                                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }.padding(.vertical, 4)
                } header: { Text(L10n.text("Tags")) }
                LayoutTerms(sells: $sells, price: $price, pro: $pro, pricing: $pricing).disabled(sending)
                Section {
                    if sells || pro { EmptyView() } else if parts {
                        Label { Text(L10n.text("People can add these pages to a project of their own. Before they do, they are warned that it can break pages that work now.")) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                            .font(.subheadline).accessibilityIdentifier("playerLayouts.partsWarning")
                    } else { Toggle(L10n.text("Let others make their own from it"), isOn: $copies) }
                } footer: {
                    Text(L10n.text("Everyone can see it, with your name and picture. It is checked first, which takes up to a minute."))
                }
            }
            .formStyle(.grouped)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { status }
            // A number pad over the price would hide what is typed.
            .onChange(of: pricing) { if pricing { Task { try? await Task.sleep(for: .seconds(0.35)); withAnimation(.smooth(duration: 0.3)) { form.scrollTo("price", anchor: UnitPoint(x: 0.5, y: 0.25)) } } } }
            .contentMargins(.bottom, pricing ? 340 : nil, for: .scrollContent)
            }
            .navigationTitle(L10n.text(known == nil ? "Publish Layout" : "Update in the Store")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() }.disabled(sending) }
                ToolbarItem(placement: .confirmationAction) { if sending { ProgressView() } else { Button(L10n.text("Publish"), action: send).disabled(!ready).accessibilityIdentifier("playerLayouts.publish") } }
            }
        }
        .interactiveDismissDisabled(sending)
        .task {
            fill(); copies = known?.copies ?? true; pro = known?.proOnly ?? false
            if let cost = known?.cost, cost > 0 { sells = true; price = cost }
            guard let project = PlayerLayoutLibrary.shared.project(of: item.id) else { failure = PlayerLayoutError.unreadable.errorDescription; return }
            self.project = project
            let taken = await LayoutShots.shared.take(project, dark: scheme == .dark, store: store)
            cover = cover ?? pages.first { taken[$0] != nil }
            taking = false
        }
        .onChange(of: only) { fill() }
    }
    private func pick(_ page: LayoutProject.Page) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.snappy(duration: 0.25)) { if let at = chosen.firstIndex(of: page) { chosen.remove(at: at) } else { chosen.append(page) } }
    }
    /// With what the store has of these pages, or a name for them.
    private func fill() {
        let named = only.map { set in item.displayName + (set.count == 1 ? " · " + PlayerLayoutsView.name(set.first!) : "") } ?? item.displayName
        let next = Given(title: known?.name ?? named, summary: known?.about ?? "", tags: Set(known?.tags ?? []))
        if title == given.title { title = next.title }
        if summary == given.summary { summary = next.summary }
        if tags == given.tags { tags = next.tags }
        given = next
    }
    /// Over the foot of the form, in sight wherever it is scrolled to: how far it is, or what went wrong.
    @ViewBuilder private var status: some View {
        if sending || failure != nil {
            VStack(alignment: .leading, spacing: 10) {
                if let failure { Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Brand.rose).textSelection(.enabled).accessibilityIdentifier("playerLayouts.failure") }
                else if case .sending(let sent, let all) = step {
                    HStack { Text(L10n.text("Sending Pictures")); Spacer(); Text("\(sent) / \(all)").monospacedDigit().foregroundStyle(.secondary).contentTransition(.numericText()) }
                    ProgressView(value: Double(sent), total: Double(max(all, 1))).tint(Brand.accent)
                } else { HStack(spacing: 10) { ProgressView(); Text(L10n.text(step == .checking ? "Checking the Layout…" : parts && step == nil ? "Trying the Pages by Themselves…" : "Connecting…")) } }
            }
            .font(.subheadline.weight(.medium)).padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: .rect(cornerRadius: 22)).padding(.horizontal, 16).padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
    private struct CoverLabel: LabelStyle {
        let on: Bool
        func makeBody(configuration: Configuration) -> some View { HStack(spacing: 4) { if on { configuration.icon.foregroundStyle(Brand.accent) }; configuration.title.foregroundStyle(on ? .primary : .secondary) } }
    }
    private func send() {
        guard let project else { return }
        let only = only, order = parts ? chosen : pages.filter { $0 == cover } + pages.filter { $0 != cover }, key = LayoutProject.storeKey(item.id, only: only)
        typing = false; pricing = false
        withAnimation(.snappy(duration: 0.3)) { sending = true; step = nil; failure = nil }
        var listing = LayoutStore.Listing()
        listing.title = title.trimmingCharacters(in: .whitespaces); listing.summary = summary; listing.notes = notes; listing.tags = tags.sorted(); listing.copies = parts || copies; listing.copyOf = item.copyOf; listing.price = sells ? price : 0; listing.pro = pro
        Task {
            do {
                var sent = project, pictures = shots
                if let only {
                    // Without the rest of the project: what they miss of it shows here, not on someone else's phone.
                    sent = try project.only(only)
                    pictures = await LayoutShots.shared.take(sent, dark: scheme == .dark, store: store)
                    if let page = order.first(where: { pictures[$0] == nil }) {
                        throw TVError.unsupported(L10n.text("“%@” doesn't work without the rest of the project.", PlayerLayoutsView.name(page)) + (LayoutShots.shared.failures[LayoutShots.key(sent, dark: scheme == .dark)]?[page].map { " " + $0 } ?? ""))
                    }
                }
                listing.shots = order.compactMap { page in pictures[page].flatMap { try? Data(contentsOf: $0) }.map { (page, $0) } }
                let layout = try await AccountStore.shared.publishLayout(sent, local: key, listing) { now in Task { @MainActor in withAnimation(.smooth(duration: 0.3)) { step = now } } }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
                if layout.hidden != true { done(layout) }
                await LayoutShop.shared.changed()
            } catch { withAnimation(.snappy(duration: 0.3)) { failure = error.localizedDescription } }
            withAnimation(.snappy(duration: 0.3)) { sending = false }
        }
    }
}
#endif
