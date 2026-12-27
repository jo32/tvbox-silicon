import SwiftUI
import TVCore

/// Panel by Panel: a page shows whole, then the reader goes from panel to panel in the comic's order, each as large as the
/// screen takes with the rest of the page dimmed. A page with no panels to tell apart is read whole.
struct MangaPanelReader: View {
    let model: MangaReaderModel
    @State private var store = MangaStore.shared
    @Environment(\.displayScale) private var scale
    @Environment(\.mangaToggleChrome) private var toggleChrome
    /// 0 the whole page, then its panels.
    @State private var step = 0
    /// Arrived at from the page after it: opens on its last panel once they are known.
    @State private var fromEnd = false
    @State private var panels: [String: [CGRect]] = [:]
    /// Past the last page: the chapter's end.
    @State private var ended = false
    #if os(tvOS)
    @FocusState private var focused: Bool
    @Environment(\.mangaChromeShown) private var chromeShown
    #endif

    private var rtl: Bool { store.scrollsRightToLeft }
    private var page: Int { model.position.page }
    private var url: String? { model.currentPages.indices.contains(page) ? model.currentPages[page] : nil }
    private func key(_ url: String) -> String { "\(store.trimsMargins)|\(rtl)|\(url)" }
    private var found: [CGRect] { url.flatMap { panels[key($0)] } ?? [] }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let found = found, at = min(step, found.count)
            ZStack {
                if ended {
                    MangaPagedEnd(model: model)
                } else if let url {
                    let frame = pageFrame(url, in: size)
                    let panel = at > 0 ? found[at - 1] : nil
                    let shot = MangaPanels.camera(panel: panel, page: frame, screen: size)
                    MangaPageImage(model: model, chapter: model.position.chapter, index: page, url: url,
                                   pixelWidth: min(max(size.width, size.height) * scale * 1.4, 3000), fitsScreen: true)
                        .overlay { MangaPanelShade(hole: lit(panel, frame), amount: panel == nil ? 0 : 0.68) }
                        .frame(width: size.width, height: size.height)
                        .scaleEffect(shot.scale)
                        .offset(shot.offset)
                        .id("\(model.position.chapter)|\(url)")
                        .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .contentShape(Rectangle())
            #if !os(tvOS)
            .onTapGesture(coordinateSpace: .local) { point in
                let across = point.x / max(size.width, 1)
                if across < 0.3 { turn(rtl ? 1 : -1) } else if across > 0.7 { turn(rtl ? -1 : 1) } else { toggleChrome?() }
            }
            .gesture(DragGesture(minimumDistance: 24).onEnded { drag in
                guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                let on = drag.translation.width < 0
                turn(on == rtl ? -1 : 1)
            })
            #endif
            .overlay(alignment: .bottom) { counter(found.count, at: at) }
            .onChange(of: size, initial: true) { _, size in model.pagedWidth = min(max(size.width, size.height) * scale * 1.4, 3000); model.pagedSplit = false; model.showsTwo = false }
        }
        .ignoresSafeArea()
        #if os(macOS)
        .focusable().focusEffectDisabled()
        .onKeyPress(.leftArrow) { turn(rtl ? 1 : -1); return .handled }
        .onKeyPress(.rightArrow) { turn(rtl ? -1 : 1); return .handled }
        .onKeyPress(.space) { turn(1); return .handled }
        #elseif os(tvOS)
        .focusable(!chromeShown).focused($focused)
        .onAppear { focused = !chromeShown }
        .onChange(of: chromeShown) { _, shown in if !shown { focused = true } }
        .onMoveCommand { direction in
            switch direction {
            case .left: turn(-1)
            case .right: turn(1)
            case .down: jump(1)
            case .up: jump(-1)
            default: break
            }
        }
        .onPlayPauseCommand { toggleChrome?() }
        .onTapGesture { toggleChrome?() }
        #endif
        .task(id: "\(model.position.chapter)|\(page)|\(store.trimsMargins)|\(rtl)|\(model.currentPages.count)") { await study() }
        .onChange(of: model.target) { _, target in
            guard let target else { return }
            arrive(at: target.page, fromEnd: model.targetFromEnd)
            model.targetFromEnd = false
            model.target = nil
        }
        .onAppear { if model.target != nil { model.target = nil; model.targetFromEnd = false } }
        .task(id: "\(model.autoAdvance)-\(store.autoAdvancePagesPerMinute)-\(model.position.chapter)-\(page)-\(step)-\(ended)") {
            guard model.autoAdvance else { return }
            // A page's time is shared among its panels.
            let seconds = 60 / store.autoAdvancePagesPerMinute / Double(max(1, found.count + (step == 0 ? 0 : 1)))
            do { try await Task.sleep(for: .seconds(max(1.2, seconds))) } catch { return }
            guard model.autoAdvance else { return }
            if ended || page + 1 >= model.currentPages.count && step >= found.count && !model.hasNext { model.autoAdvance = false; return }
            turn(1)
        }
        #if DEBUG
        .task {
            guard let turns = UserDefaults.standard.string(forKey: "qaMangaTurn").flatMap({ Int($0) }) else { return }
            try? await Task.sleep(for: .seconds(4))
            for _ in 0..<turns { turn(1); try? await Task.sleep(for: .seconds(1)) }
        }
        #endif
    }

    private func pageFrame(_ url: String, in size: CGSize) -> CGRect {
        let aspect = model.aspects[url] ?? 0.7
        let width = min(size.width, size.height * aspect), height = width / max(aspect, 0.01)
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    private func lit(_ panel: CGRect?, _ page: CGRect) -> CGRect {
        guard let panel else { return page }
        return CGRect(x: page.minX + panel.minX * page.width, y: page.minY + panel.minY * page.height, width: panel.width * page.width, height: panel.height * page.height)
    }

    @ViewBuilder private func counter(_ count: Int, at: Int) -> some View {
        if count > 0, !ended {
            Text(verbatim: at == 0 ? "\(count)" : "\(at) / \(count)").font(Self.counterFont).monospacedDigit().contentTransition(.numericText())
                .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(.bottom, 22)
                .allowsHitTesting(false)
                .accessibilityLabel(L10n.text("Panel %lld of %lld", at, count))
                .accessibilityIdentifier("manga.panel.counter")
        }
    }
    #if os(tvOS)
    private static let counterFont = Font.system(size: 26, weight: .semibold)
    #else
    private static let counterFont = Font.footnote.weight(.semibold)
    #endif

    // MARK: Going on

    private var camera: Animation { ContinuousMotion.reduced ? .easeInOut(duration: 0.15) : .timingCurve(0.3, 0.1, 0.1, 1, duration: 0.55) }

    private func turn(_ by: Int) {
        if ended {
            if by < 0 { withAnimation(camera) { ended = false } } else if model.hasNext { Task { await model.open(model.position.chapter + 1) } }
            return
        }
        let next = min(step, found.count) + by
        if next >= 0, next <= found.count { withAnimation(camera) { step = next }; return }
        jump(by)
    }

    private func jump(_ by: Int) {
        let next = page + by
        if next < 0 {
            if model.hasPrevious { Task { await model.open(model.position.chapter - 1, page: -1) } }
        } else if next >= model.currentPages.count {
            model.markChapterRead(model.position.chapter)
            withAnimation(camera) { ended = true }
            if model.hasNext { Task { await model.open(model.position.chapter + 1) } }
        } else {
            arrive(at: next, fromEnd: by < 0)
        }
    }

    private func arrive(at page: Int, fromEnd: Bool) {
        withAnimation(.easeInOut(duration: 0.2)) {
            ended = false
            self.fromEnd = fromEnd
            step = 0
            model.seen(.init(chapter: model.position.chapter, page: page))
            if fromEnd { step = found.count }
        }
    }

    /// Finds this page's panels, then the next one's, on small copies of their own.
    private func study() async {
        let chapter = model.position.chapter
        for at in [page, page + 1] where model.currentPages.indices.contains(at) {
            let url = model.currentPages[at], key = key(url), trim = store.trimsMargins, rtl = rtl, render = model.renderKey(url)
            if panels[key] == nil {
                guard let data = try? await model.pageData(url, chapter: chapter), !Task.isCancelled else { return }
                let found = await MangaDecodeGate.shared.decode(foreground: at == page) {
                    MangaPageRender.page(data, width: 700, part: .whole, trim: trim, key: render).map { MangaPanels.find($0.image, rightToLeft: rtl) }
                }
                guard !Task.isCancelled else { return }
                panels[key] = found ?? []
            }
            if at == page, fromEnd { fromEnd = false; withAnimation(camera) { step = found.count } }
        }
    }
}

/// The page dimmed but for one panel.
private struct MangaPanelShade: View {
    var hole: CGRect
    var amount: Double
    var body: some View {
        Hole(rect: hole).fill(.black.opacity(amount), style: FillStyle(eoFill: true)).allowsHitTesting(false).accessibilityHidden(true)
    }
    private struct Hole: Shape {
        var rect: CGRect
        var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
            get { .init(.init(rect.minX, rect.minY), .init(rect.width, rect.height)) }
            set { rect = CGRect(x: newValue.first.first, y: newValue.first.second, width: newValue.second.first, height: newValue.second.second) }
        }
        func path(in bounds: CGRect) -> Path {
            var path = Path(bounds.insetBy(dx: -bounds.width, dy: -bounds.height))
            path.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2))
            return path
        }
    }
}
