#if os(iOS)
import CryptoKit
import SwiftUI
import TVCore

/// Pictures of a layout's pages, taken on this device with samples in them (`LayoutPreview`): for the layouts that have none
/// from the store, and for publishing. One is taken at a time, behind the app's own page.
@MainActor @Observable final class LayoutShots {
    static let shared = LayoutShots()
    /// By the layout as it is now, so a change of it takes new ones.
    private(set) var taken: [String: [LayoutProject.Page: URL]] = [:]
    private(set) var failures: [String: [LayoutProject.Page: String]] = [:]
    @ObservationIgnored private var last: Task<Void, Never>?
    @ObservationIgnored private var asked: Set<String> = []
    private static let folder = URL.cachesDirectory.appending(path: "com.tvbox.yingxia/LayoutShots", directoryHint: .isDirectory)
    /// Another number after a change of what the samples look like.
    private static let look = 4

    static func key(_ project: LayoutProject, dark: Bool) -> String {
        let text = project.files.sorted { $0.key < $1.key }.map { $0.key + "\0" + $0.value }.joined(separator: "\0") + project.assets.sorted { $0.key < $1.key }.map { $0.key + "\($0.value.count)" }.joined()
        return SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() + (dark ? "d" : "l") + "\(look)" + L10n.resolvedLanguage()
    }
    static func pages(_ project: LayoutProject) -> [LayoutProject.Page] { order.filter { project.pages[$0] != nil } }
    /// The pages that show best what a layout is like come first.
    static let order: [LayoutProject.Page] = [.explore, .musicPlayer, .detail, .watchNow, .music, .book, .books, .album, .comic, .comics, .artist, .watch, .player]

    /// Those there are, and takes the others. Every caller waits for its own.
    @discardableResult func take(_ project: LayoutProject, _ pages: [LayoutProject.Page]? = nil, dark: Bool, store: Store) async -> [LayoutProject.Page: URL] {
        let key = Self.key(project, dark: dark), wanted = pages ?? Self.pages(project), home = Self.folder.appending(path: key, directoryHint: .isDirectory)
        if taken[key] == nil {
            var found: [LayoutProject.Page: URL] = [:]
            for page in LayoutProject.Page.allCases { let file = home.appending(path: page.rawValue + ".jpg"); if FileManager.default.fileExists(atPath: file.path()) { found[page] = file } }
            taken[key] = found
        }
        for page in wanted where taken[key]?[page] == nil && failures[key]?[page] == nil {
            let before = last
            let turn = Task {
                await before?.value
                guard taken[key]?[page] == nil, failures[key]?[page] == nil, !Task.isCancelled else { return }
                await LayoutSamples.shared.prepare()
                switch await Self.picture(project, page, dark: dark, store: store) {
                case .success(let data):
                    // With drawn films for want of a network it is only for now.
                    let home = LayoutSamples.shared.real ? home : URL.temporaryDirectory.appending(path: "LayoutShots/" + key, directoryHint: .isDirectory), file = home.appending(path: page.rawValue + ".jpg")
                    try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
                    guard (try? data.write(to: file, options: .atomic)) != nil else { return }
                    withAnimation(.smooth(duration: 0.3)) { taken[key, default: [:]][page] = file }
                case .failure(let problem) where problem.reason != nil: failures[key, default: [:]][page] = problem.reason
                case .failure: break
                }
            }
            last = turn
            // A page left before its turn doesn't keep the others waiting.
            await withTaskCancellationHandler { await turn.value } onCancel: { turn.cancel() }
            if Task.isCancelled { break }
        }
        return taken[key] ?? [:]
    }

    /// No reason: it couldn't be tried now.
    private struct Problem: Error { let reason: String? }
    private static func picture(_ project: LayoutProject, _ page: LayoutProject.Page, dark: Bool, store: Store) async -> Result<Data, Problem> {
        guard UIApplication.shared.applicationState == .active, let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return .failure(.init(reason: nil)) }
        let space = project.pages[page]?.drawnInSpace != nil
        if space, !RecapFilmView.isAvailable { return .failure(.init(reason: L10n.text("This device can't draw 3D pages."))) }
        // One 3D page runs at a time: that on the screen waits.
        if space { await PageSceneTrial.over(); PageSceneTrial.running = true }
        defer { if space { PageSceneTrial.running = false } }
        var ready = false, reason: String?
        let host = UIHostingController(rootView: LayoutPreview(project: project, page: page, failed: { reason = $0 }, ready: { ready = true }).environment(store).environment(\.colorScheme, dark ? .dark : .light))
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.frame = CGRect(origin: .zero, size: LayoutPreview.size(page))
        host.view.isUserInteractionEnabled = false; host.view.accessibilityElementsHidden = true
        window.insertSubview(host.view, at: 0)
        defer { host.view.removeFromSuperview() }
        for _ in 0..<1200 where !ready && reason == nil { try? await Task.sleep(for: .milliseconds(10)); if Task.isCancelled { return .failure(.init(reason: nil)) } }
        guard ready, reason == nil else { return .failure(.init(reason: reason ?? L10n.text("The layout's script took too long."))) }
        // Its answers, pictures and what comes in over the page.
        try? await Task.sleep(for: .milliseconds(space ? 2600 : 900))
        if let reason { return .failure(.init(reason: reason)) }
        let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: host.view.bounds, format: format).image { _ in host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: false) }
        // The store takes 500 KB.
        for quality in [0.82, 0.65, 0.45] { if let data = image.jpegData(compressionQuality: quality), data.count < 480 << 10 { return .success(data) } }
        return .failure(.init(reason: nil))
    }
}

#if DEBUG
/// Takes the pictures of Yingxia's own themes (yingxia-accounts themes/), one folder after the other; `done.txt` says how it went.
struct QALayoutShots: View {
    @Environment(Store.self) private var store
    @State private var said = ""
    var body: some View {
        Text(said).padding().task {
            let home = URL(filePath: UserDefaults.standard.string(forKey: "qaLayoutShots") ?? "/tmp"), dark = UserDefaults.standard.bool(forKey: "qaLayoutDark")
            var lines: [String] = []
            for name in (UserDefaults.standard.string(forKey: "qaLayoutNames") ?? "").split(separator: ",").map(String.init) {
                said = name
                do {
                    let project = try name == "standard" ? LayoutProject.standard : name == "gallery" ? LayoutProject.example : LayoutProject(folder: home.appending(path: name))
                    guard let project else { continue }
                    // As when someone puts it in use: with little or nothing in its data.
                    _ = try await PlayerLayoutScript.check(project)
                    let shots = await LayoutShots.shared.take(project, dark: dark, store: store), out = home.appending(path: "shots/\(name)")
                    try? FileManager.default.removeItem(at: out); try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                    for (page, url) in shots { try FileManager.default.copyItem(at: url, to: out.appending(path: page.rawValue + ".jpg")) }
                    lines.append("\(name): \(shots.count) of \(LayoutShots.pages(project).count)")
                    for (page, why) in LayoutShots.shared.failures[LayoutShots.key(project, dark: dark)] ?? [:] { lines.append("\(name) \(page.rawValue): \(why)") }
                } catch { lines.append("\(name): \(error.localizedDescription)") }
            }
            try? lines.joined(separator: "\n").write(to: home.appending(path: "shots/done-\(dark ? "dark" : "light").txt"), atomically: true, encoding: .utf8)
            said = "done"
        }
    }
}
#endif
#endif
