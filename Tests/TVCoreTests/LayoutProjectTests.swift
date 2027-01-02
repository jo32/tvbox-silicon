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
        // Every page can have a scene with its views.
        for page in LayoutProject.Page.allCases {
            let made = try LayoutProject(files: Self.files.merging(["project.json": #"{"pages":{"\#(page.rawValue)":{"file":"player.js","scene":"shared/a.js","dark":true}}}"#]) { $1 })
            #expect(made.pages[page]?.drawnInSpace == "shared/a.js" && made.pages[page]?.dark == true)
        }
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
        refused(#"{"pages":{"player":{"file":"player.js","scene":"gone.js"}}}"#)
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
        // The music's own actions.
        let music = try LayoutProject(files: ["project.json": #"{"pages":{"music-player":"m.js"}}"#, "m.js": "export default ({ page }) => HStack(PlayPause({ size: 20 }).glass(), Button('forward', () => { page.show('queue'); page.seek(5); }))"])
        let player = try await PlayerLayoutScript.load(music, page: .musicPlayer), drawn = try await player.render(page: .object([:]))
        #expect(try await player.call(0, of: drawn.run).commands == [.init(name: "show", value: nil, text: "queue"), .init(name: "seek", value: 5)])
        // An answer that is a mistake is the script's mistake too.
        await #expect(throws: PlayerLayoutError.self) { _ = try await script.answered(ask, value: nil, error: "No such list") }
        // The player's file isn't a page's.
        await #expect(throws: PlayerLayoutError.self) { _ = try await PlayerLayoutScript.load(project) }
    }

    /// What is typed or seen reaches the script, what it keeps is there at once, and nothing happens to the app without a touch.
    @Test func aPageTakesInputAndKeepsNotes() async throws {
        let project = try LayoutProject(files: ["project.json": #"{"pages":{"explore":"explore.js"}}"#, "explore.js": """
            export default ({ page, state }) => {
              const words = state(''), many = state(1), songs = page.load('music.liked');
              page.reload('music.liked');
              return VStack(
                TextField(words.value, text => { words.value = text; }, { prompt: 'Find' }),
                Toggle('Big', page.saved.big, on => page.save('big', on)),
                Grid({ columns: 2 }, Array.from({ length: many.value }, (_, i) => Text(i).onAppear(() => { many.value = 3; page.play('a'); }))),
                Choices('ellipsis', [{ name: 'New', action: () => { page.play({ id: 'x/1' }); page.favorite('x/1'); page.run('refresh'); page.reload('music.liked'); } }]),
                Rectangle().fill(Gradient('#000', '#fff', { to: 'trailing' })).rotation(8).clip(4).shadow(9), Progress(songs ? songs.items.length : 7, { ring: true }));
            };
            """])
        let script = try await PlayerLayoutScript.load(project, page: .explore)
        let first = try await script.render(page: .object([:])), ask = try #require(first.asks.first)
        #expect(first.view.children.map(\.kind) == [.field, .toggle, .grid, .choices, .shape, .progress])
        #expect(first.view.children[4].options["fill"]?.object?["to"] == .string("trailing") && first.view.children[4].modifiers.map(\.name) == ["rotation", "clip", "shadow"] && first.view.children[5].options["value"] == .number(1))
        // Asked again while drawing, each answer would ask for the next.
        #expect(try await script.render(page: .object([:])).asks.isEmpty)
        let typed = try await script.call(0, input: .string("\"文"), of: first.run)
        #expect(typed.view.children[0].options["text"] == .string("\"文"))
        let kept = try await script.call(1, input: .bool(true), of: typed.run)
        #expect(kept.commands == [.init(name: "save", value: nil, text: #"{"big":true}"#)] && kept.view.children[1].options["on"] == .bool(true))
        let seen = try await script.call(2, of: kept.run).quiet
        #expect(seen.view.children[2].children.count == 3 && seen.commands.isEmpty)
        let action = try #require(seen.view.children[3].options["items"]?.array?.first?.object?["action"]?.int)
        let chosen = try await script.call(action, of: seen.run)
        #expect(chosen.commands == [.init(name: "play", value: nil, text: "x/1"), .init(name: "favorite", value: nil, text: "x/1"), .init(name: "refresh", value: nil)] && chosen.asks == [ask])
    }

    @MainActor @Test func theLibraryKeepsProjects() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let suite = "layouts-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        // The app's own example works, every page of views as well.
        let example = try #require(LayoutProject.example)
        #expect(example.pages.count == LayoutProject.Page.allCases.count - 1)
        let library = PlayerLayoutLibrary(folder: folder, defaults: defaults)
        let item = try await library.keep(example)
        library.choose(item.id)
        // It has no player, so the app's own plays.
        #expect(library.project == example && library.playing == nil && item.pages?.contains("explore") == true)
        // A page nothing can be played from is refused, and changes nothing.
        await #expect(throws: PlayerLayoutError.noEpisodes) { try await library.keep(example.with("pages/watch.js", "export default () => Heading()"), as: item.id) }
        // The music player keeps its play button whatever is open in it.
        await #expect(throws: PlayerLayoutError.lacks("Transport, PlayPause")) { try await library.keep(example.with("pages/music-player.js", "export default ({ page }) => page.panel ? Lyrics() : Transport()"), as: item.id) }
        try await library.keep(example.with("pages/watch.js", "export default () => Episodes()"), as: item.id)
        #expect(library.versions(of: item.id) == [example.files] && library.project?.files["pages/watch.js"] == "export default () => Episodes()")
        let again = PlayerLayoutLibrary(folder: folder, defaults: defaults)
        #expect(again.project == library.project)
        again.remove(item.id)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path())
        #expect(again.project == nil && left == ["layouts.json"])
    }

    /// A merge brings pages in with what they import, and leaves every other page and its files as they were.
    /// A page published by itself has what it is made of, and nothing of the others.
    @Test func somePagesAreAProjectOfTheirOwn() throws {
        let png = Data([1])
        let whole = try LayoutProject(files: ["project.json": #"{"name":"N","pages":{"player":"pages/player.js","explore":{"file":"pages/explore.js","dark":true}}}"#,
            "pages/player.js": "import { a } from '../shared/a.js'; 'art/mine.png'", "pages/explore.js": "import { b } from '../shared/b.js'; 'art/other.png'",
            "shared/a.js": "export const a = 1", "shared/b.js": "export const b = 1", "readme.md": "x"], assets: ["art/mine.png": png, "art/other.png": png, "art/3.png": png])
        let part = try whole.only([.player])
        #expect(Set(part.files.keys) == ["project.json", "pages/player.js", "shared/a.js", "readme.md"])
        #expect(Set(part.assets.keys) == ["art/mine.png", "art/3.png"])
        #expect(Array(part.pages.keys) == [.player] && part.info.name == "N")
        #expect(try whole.only([.player, .explore]) == whole)
        // The server takes 40 letters, digits and dashes.
        let id = UUID().uuidString, keys = [LayoutProject.storeKey(id, only: nil), LayoutProject.storeKey(id, only: [.player]), LayoutProject.storeKey(id, only: Set(LayoutProject.Page.allCases.dropFirst()))]
        #expect(keys[0] == id && Set(keys).count == 3 && keys.allSatisfy { $0.wholeMatch(of: /[A-Za-z0-9-]{4,40}/) != nil })
    }

    @Test func mergesPagesWithoutMixingFiles() throws {
        let mine = try LayoutProject(files: Self.files, assets: ["pictures/a.png": Data([1])])
        let other = try LayoutProject(files: ["project.json": #"{"name":"Other","pages":{"explore":{"file":"pages/explore.js","scene":"s/back.js","dark":true},"music":"pages/music.js"}}"#,
            "pages/explore.js": "import { gap } from '../shared/a.js'; Picture('pictures/a.png')", "s/back.js": "image(\"./pictures/a.png\")", "pages/music.js": "1", "shared/a.js": "export const gap = 99"], assets: ["pictures/a.png": Data([2])])
        let made = try mine.merging(other, pages: [.explore], folder: "灯光 Two!")
        #expect(made.info == mine.info && made.pages[.player] == mine.pages[.player] && made.pages[.music] == nil)
        #expect(made.pages[.explore] == .init(file: "two/pages/explore.js", draw: .views, scene: "two/s/back.js", dark: true))
        #expect(made.files["two/shared/a.js"] == "export const gap = 99" && made.files["two/pages/music.js"] == nil)
        #expect(made.files["two/pages/explore.js"]?.contains("'two/pictures/a.png'") == true && made.files["two/s/back.js"] == "image(\"./two/pictures/a.png\")")
        #expect(made.assets == ["pictures/a.png": Data([1]), "two/pictures/a.png": Data([2])])
        // The page that was there is gone, with what only it used.
        #expect(made.files["pages/explore.js"] == nil && made.files["shared/a.js"] == nil && made.files["player.js"] == Self.files["player.js"])
        // Again: the same files, not another set of them.
        #expect(try made.merging(other, pages: [.explore], folder: "two").files.count == made.files.count)
    }

    @MainActor @Test func takesALayoutIntoAnother() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let suite = "layouts-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let library = PlayerLayoutLibrary(folder: folder, defaults: defaults), example = try #require(LayoutProject.example), standard = try #require(LayoutProject.standard)
        let mine = try await library.keep(PlayerLayoutLibrary.template, named: "Mine"), before = library.project(of: mine.id)
        library.choose(mine.id)
        let copy = try await library.duplicate(mine.id)
        #expect(copy.id != mine.id && copy.name == "Standard 3" && library.project(of: copy.id) == before && library.chosen == mine.id)
        // A copy of a copy counts on: no "Standard 3 2".
        #expect(try await library.duplicate(copy.id).name == "Standard 4")
        // Into a duplicate: the project itself stays as it is.
        let tried = try await library.take(example, named: "Gallery", from: "g", into: mine.id, .merge([.detail, .album]), duplicate: true)
        #expect(library.project(of: mine.id) == before && tried.pages == ["player", "detail", "album"] && tried.copyOf == "g")
        // Every page of the largest example works from its folder, beside the app's own.
        let whole = try await library.take(example, named: "Gallery", from: "g", into: mine.id, .merge(Set(LayoutProject.Page.allCases)), duplicate: false)
        #expect(whole.id == mine.id && whole.name == mine.name && whole.pages?.count == LayoutProject.Page.allCases.count && library.project?.pages[.explore]?.file == "gallery/pages/explore.js")
        let over = try await library.take(standard, named: "Standard", from: nil, into: mine.id, .override, duplicate: false)
        #expect(over.name == mine.name && library.project?.files.keys.sorted() == standard.files.keys.sorted())
        // One that doesn't work changes nothing.
        let broken = try LayoutProject(files: ["project.json": #"{"pages":{"watch":"w.js"}}"#, "w.js": "export default () => Heading()"]), now = library.project
        await #expect(throws: PlayerLayoutError.noEpisodes) { try await library.take(broken, named: "B", from: nil, into: mine.id, .merge([.watch]), duplicate: false) }
        #expect(library.project == now)
        try await library.restore(mine, #require(before))
        #expect(library.project == before && library.items.first { $0.id == mine.id } == mine)
    }

    @MainActor @Test func onePageCanGoStandardAlone() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let suite = "layouts-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let library = PlayerLayoutLibrary(folder: folder, defaults: defaults)
        let item = try await library.keep(try #require(LayoutProject.example))
        library.choose(item.id)
        #expect(library.drawn(.books) != nil && library.drawn(.comics) != nil)
        // The bookshelf alone goes back to the app's own page; the comics shelf keeps the layout (#11666).
        library.useStandard(.books)
        #expect(library.drawn(.books) == nil && library.drawing(.books) == nil && library.drawn(.comics) != nil)
        #expect(library.chosen == item.id)
        // Kept across launches, and the same menu brings the page back.
        let again = PlayerLayoutLibrary(folder: folder, defaults: defaults)
        #expect(again.standardPages == [.books] && again.drawn(.books) == nil)
        again.useLayout(.books)
        #expect(again.drawn(.books) != nil && again.standardPages.isEmpty)
        // Picking the layout in use again takes it whole.
        again.useStandard(.books)
        again.choose(item.id)
        #expect(again.standardPages.isEmpty && again.drawn(.books) != nil)
    }

    /// The app's own pages as a project: what everybody's first change starts from has to hold together, every page of it.
    @Test func theStandardProjectWorks() async throws {
        let standard = try #require(LayoutProject.standard)
        #expect(standard.pages.count == LayoutProject.Page.allCases.count && standard.pages.values.filter(\.standard).count == standard.pages.count - 1)
        _ = try await PlayerLayoutScript.check(standard)
        // A page of the app's own still has to leave a way to play.
        await #expect(throws: PlayerLayoutError.noEpisodes) { _ = try await PlayerLayoutScript.check(standard.with("pages/watch.js", "export default () => Section('heading')")) }
    }

    /// What is published is what others get: every file under the name it is checked by, and a player layout of one file as a project.
    @Test func aLayoutIsPublishedWhole() throws {
        var listing = LayoutStore.Listing(); listing.title = "Mine"; listing.shots = [(.player, Data([0xFF, 0xD8, 0xFF]))]
        let (body, files) = try LayoutStore.parcel(LayoutProject(player: PlayerLayoutLibrary.template), local: "one", listing)
        let said = try #require(JSONDecoder().decode(JSONValue.self, from: body).object), source = try JSONDecoder().decode(LayoutStore.Source.self, from: Data(#require(said["source"]?.string).utf8))
        #expect(try LayoutProject(files: source.files).pages.keys.map(\.self) == [.player] && files.count == 1)
        #expect(files.allSatisfy { $0.key.prefix(64) == PluginChecksum.sha256($0.value) } && said["shots"]?.array?.first?.object?["name"]?.string == files.keys.first)
        // What is only for Pro isn't offered for others to start from.
        listing.pro = true
        let closed = try #require(JSONDecoder().decode(JSONValue.self, from: LayoutStore.parcel(LayoutProject(player: PlayerLayoutLibrary.template), local: "one", listing).body).object)
        #expect(said["copies"] == .bool(true) && said["pro"] == .bool(false) && closed["copies"] == .bool(false) && closed["pro"] == .bool(true))
    }

    @MainActor @Test func aDamagedLayoutListIsSetAside() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let suite = "layouts-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("[{\"id\":".utf8).write(to: folder.appending(path: "layouts.json"))
        let library = PlayerLayoutLibrary(folder: folder, defaults: defaults)
        #expect(library.items.isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path())
        let copy = try #require(left.first { $0.hasPrefix("layouts.json.corrupt-") })
        #expect(try Data(contentsOf: folder.appending(path: copy)) == Data("[{\"id\":".utf8))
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
