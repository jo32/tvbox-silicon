import Foundation
import Testing
@testable import TVCore

@Suite struct LayoutProjectTests {
    private static let manifest = #"{"name":"Mine","author":"Me","version":"2","pages":{"player":"player.js","explore":{"file":"pages/explore.js","draw":"scene"}}}"#
    private static let files = ["project.json": manifest, "player.js": "export default () => Back()", "pages/explore.js": "import '../shared/a.js'; export default () => ({})", "shared/a.js": "export const gap = 8"]

    @Test func readsItsPages() throws {
        let project = try LayoutProject(files: Self.files)
        #expect(project.info == .init(name: "Mine", author: "Me", version: "2"))
        #expect(project.pages == [.player: .init(file: "player.js", draw: .views), .explore: .init(file: "pages/explore.js", draw: .scene)])
        #expect(LayoutProject(player: "x").pages[.player]?.file == "player.js")
    }

    @Test func refusesWhatDoesNotHoldTogether() throws {
        func refused(_ manifest: String?, _ more: [String: String] = [:]) {
            var files = Self.files.merging(more) { $1 }
            files["project.json"] = manifest
            #expect(throws: LayoutProject.Problem.self) { try LayoutProject(files: files) }
        }
        refused(nil)
        refused("{")
        refused("{}")
        refused(#"{"pages":{"home":"player.js"}}"#)
        refused(#"{"pages":{"player":"gone.js"}}"#)
        // The player holds the video.
        refused(#"{"pages":{"player":{"file":"player.js","draw":"scene"}}}"#)
        for path in ["../out.js", "/etc/a.js", "a//b.js", ".git/a.js", "a.sh", "c:a.js"] { refused(Self.manifest, [path: ""]) }
        refused(Self.manifest, ["big.js": String(repeating: "a", count: LayoutProject.mostCode)])
        #expect(throws: LayoutProject.Problem.self) { try LayoutProject(files: Self.files).with("player.js", nil) }
        #expect(throws: LayoutProject.Problem.self) { try LayoutProject(zip: Data("no archive".utf8)) }
    }

    @Test func aPageOfViewsAsksAndOpens() async throws {
        let project = try LayoutProject(files: ["project.json": #"{"pages":{"explore":"explore.js"}}"#, "explore.js": """
            export default ({ page, state }) => {
              const more = page.load('explore.list', { list: 'trending' });
              return VStack(Text(page.word), Rail(...(more ? more.items : []).map(item => Cover(item).onTap(() => page.open(item)))));
            };
            """])
        let script = try await PlayerLayoutScript.load(project, page: .explore)
        let first = try await script.render(page: .object(["word": .string(" \"文")]))
        #expect(first.view.children[0].options["text"] == .string(" \"文") && first.view.children[1].children.isEmpty)
        let ask = try #require(first.asks.first)
        #expect(ask.name == "explore.list" && ask.options == ["list": .string("trending")])
        // Asked once, however often the page runs.
        #expect(try await script.render(page: .object([:])).asks.isEmpty)
        let second = try await script.answered(ask, value: .object(["items": .array([.object(["id": .string("a"), "poster": .string("p")])])]))
        #expect(second.view.children[1].children.first?.options["address"] == .string("p"))
        #expect(try await script.call(0, of: second.run).commands == [.init(name: "open", value: nil, text: "a")])
        // An answer that is a mistake is the script's mistake too.
        await #expect(throws: PlayerLayoutError.self) { _ = try await script.answered(ask, value: nil, error: "No such list") }
        // The player's file isn't a page's.
        await #expect(throws: PlayerLayoutError.self) { _ = try await PlayerLayoutScript.load(project) }
    }

    @MainActor @Test func theLibraryKeepsProjects() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let suite = "layouts-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        // The app's own example works, every page of views as well.
        let example = try #require(LayoutProject.example)
        #expect(example.pages.count == 4)
        let library = PlayerLayoutLibrary(folder: folder, defaults: defaults)
        let item = try await library.keep(example)
        library.choose(item.id)
        // It has no player, so the app's own plays.
        #expect(library.project == example && library.playing == nil && item.pages?.contains("explore") == true)
        // A page nothing can be played from is refused, and changes nothing.
        await #expect(throws: PlayerLayoutError.noEpisodes) { try await library.keep(example.with("pages/watch.js", "export default () => Heading()"), as: item.id) }
        try await library.keep(example.with("pages/watch.js", "export default () => Episodes()"), as: item.id)
        #expect(library.versions(of: item.id) == [example.files] && library.project?.files["pages/watch.js"] == "export default () => Episodes()")
        let again = PlayerLayoutLibrary(folder: folder, defaults: defaults)
        #expect(again.project == library.project)
        again.remove(item.id)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path())
        #expect(again.project == nil && left == ["layouts.json"])
    }

    @MainActor @Test func aDamagedLayoutListIsSetAside() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let suite = "layouts-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("[{\"id\":".utf8).write(to: folder.appending(path: "layouts.json"))
        let library = PlayerLayoutLibrary(folder: folder, defaults: defaults)
        #expect(library.items.isEmpty)
        // The damaged bytes are kept beside where the list lived, and an empty save doesn't replace them.
        library.remove("nothing")
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path())
        #expect(left.count == 1 && left[0].hasPrefix("layouts.json.corrupt-"))
        #expect(try Data(contentsOf: folder.appending(path: left[0])) == Data("[{\"id\":".utf8))

    @Test func aPickedFileIsRefusedBySizeBeforeItIsRead() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let big = folder.appending(path: "big.zip"), small = folder.appending(path: "small.js")
        try Data(repeating: 0, count: PlayerLayoutLibrary.largestFile + 1).write(to: big)
        try Data("export default () => Back()".utf8).write(to: small)
        #expect(throws: LayoutProject.Problem.self) { try PlayerLayoutLibrary.project(fileAt: big) }
        #expect(try PlayerLayoutLibrary.project(fileAt: small).pages[.player]?.file == "player.js")

    @MainActor @Test func aChosenLayoutThatCantBeReadSaysWhy() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let suite = "layouts-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let library = PlayerLayoutLibrary(folder: folder, defaults: defaults)
        let item = try await library.keep(try #require(LayoutProject.example))
        library.choose(item.id)
        #expect(library.failure == nil && library.project != nil)
        // Its manifest is gone (a partial restore, storage cleared): chosen, but nothing to run.
        try FileManager.default.removeItem(at: folder.appending(path: item.id).appending(path: LayoutProject.manifest))
        let again = PlayerLayoutLibrary(folder: folder, defaults: defaults)
        #expect(again.chosen == item.id && again.project == nil && again.failure != nil)
        again.restart()
        #expect(again.failure != nil)
        again.choose(nil)
        #expect(again.failure == nil)
    }

    @Test func isKeptInAFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), home = folder.appending(path: "one")
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = try LayoutProject(files: Self.files, assets: ["pictures/shelf.webp": Data([1, 2, 3])])
        try project.write(to: home)
        #expect(try LayoutProject(folder: home) == project)
        // Written again, a file that is gone is gone.
        let next = try project.with("pages/explore.js", "export default () => 1").with("shared/a.js", nil)
        try next.write(to: home)
        #expect(try LayoutProject(folder: home) == next)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path()) == ["one"])
    }

    #if os(macOS)
    @Test func readsAZippedFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = try LayoutProject(files: Self.files, assets: ["shelf.png": Data(repeating: 7, count: 5000)])
        // As GitHub packs one: in a folder, with files that aren't the project's.
        try project.write(to: folder.appending(path: "mine-main"))
        try Data("x".utf8).write(to: folder.appending(path: "mine-main/LICENSE"))
        let zip = Process()
        zip.executableURL = URL(filePath: "/usr/bin/zip"); zip.arguments = ["-qr", "out.zip", "mine-main"]; zip.currentDirectoryURL = folder
        try zip.run(); zip.waitUntilExit()
        #expect(try LayoutProject(zip: Data(contentsOf: folder.appending(path: "out.zip"))) == project)
    }

    @Test func enforcesTheZippedProjectsFileLimitWithoutDroppingFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: "project"), withIntermediateDirectories: true)
        let names = ["project/project.json", "project/player.js"]
            + (2..<LayoutProject.mostFiles).map { "project/file\($0).js" }
        let outside = "outside.js", overflow = "project/overflow.js"
        for name in names + [outside, overflow] {
            let text = name.hasSuffix("/project.json") ? #"{"pages":{"player":"player.js"}}"# : "// \(name)"
            try Data(text.utf8).write(to: folder.appending(path: name))
        }

        func archive(_ name: String, _ entries: [String]) throws -> Data {
            let zip = Process()
            zip.executableURL = URL(filePath: "/usr/bin/zip"); zip.arguments = ["-q", name] + entries; zip.currentDirectoryURL = folder
            try zip.run(); zip.waitUntilExit()
            try #require(zip.terminationStatus == 0)
            return try Data(contentsOf: folder.appending(path: name))
        }

        // Put an unrelated file before the last two project files so it can't consume a slot.
        let entries = Array(names.dropLast(2)) + [outside] + Array(names.suffix(2))
        let atLimit = try LayoutProject(zip: archive("fits.zip", entries))
        #expect(atLimit.files.count == LayoutProject.mostFiles)
        let tooMany = try archive("overflow.zip", entries + [overflow])
        #expect(throws: LayoutProject.Problem(L10n.text("A layout project can have at most %d files.", LayoutProject.mostFiles))) {
            try LayoutProject(zip: tooMany)
        }
    }
    #endif
}
