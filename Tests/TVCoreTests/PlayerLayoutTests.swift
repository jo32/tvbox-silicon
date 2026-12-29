import CoreGraphics
import Foundation
import Testing
@testable import TVCore

// Player layouts: the script's sandbox, how its views are arranged, the app's own layout as a script, and the library.

/// The player's parts at sizes like the real ones.
private struct Sizes: PlayerLayoutMeasuring {
    var there: Set<String>
    var titleWidth: CGFloat = 300
    static let round: [String: CGFloat] = ["PlayPause": 68, "SkipBack": 52, "SkipForward": 52, "FullScreen": 36, "Next": 36, "Danmaku": 36, "Subtitles": 36, "Rotate": 36, "Unmute": 36]

    func size(of node: PlayerLayoutNode, width: CGFloat?, height: CGFloat?) -> CGSize? {
        if node.kind == .text { return CGSize(width: 40, height: 20) }
        if node.kind == .icon { return CGSize(width: 20, height: 20) }
        guard let name = node.part, there.contains(name) else { return nil }
        if let side = Self.round[name] { let side = node.options["size"]?.number.map { CGFloat($0) } ?? side; return CGSize(width: side, height: side) }
        switch name {
        case "Title": return CGSize(width: min(titleWidth, width ?? titleWidth), height: 22)
        case "SeekBar": return CGSize(width: width ?? 200, height: node.options["timeRow"] == .bool(false) ? 32 : 74)
        case "ReplayBar": return CGSize(width: width ?? 200, height: 50)
        case "Episodes": return CGSize(width: node.options["names"] == .bool(false) ? 42 : 110, height: 36)
        case "Speed": return CGSize(width: 60, height: 36)
        case "LiveBadge": return CGSize(width: 50, height: 24)
        case "Logo", "Tags": return CGSize(width: 80, height: 24)
        default: return CGSize(width: 44, height: 44)
        }
    }
}

private let film: Set<String> = ["Back", "Title", "AirPlay", "PictureInPicture", "Settings", "PlayPause", "SkipBack", "SkipForward", "SeekBar",
                                 "Next", "Episodes", "Danmaku", "Subtitles", "Speed", "Rotate", "Lock", "SaveFrame", "Logo", "Tags"]

private func arrange(_ script: String, _ context: PlayerLayoutContext, _ sizes: Sizes) async throws -> [String: CGRect] {
    let answer = try await PlayerLayoutScript.load(script).render(context)
    let bounds = CGRect(x: 0, y: 0, width: context.width, height: context.height)
    let result = PlayerLayoutEngine.arrange(answer.view, in: bounds, host: sizes)
    var frames: [String: CGRect] = [:]
    for item in result.items { if case .part(let name) = item.content { frames[name] = item.frame } }
    return frames
}

private func layout(_ body: String) -> String { "export default ({ player, state }) => { \(body) }" }
private let base = PlayerLayoutScript.samples[0]

@Suite struct PlayerLayoutScriptTests {
    @Test func aLayoutReachesNothing() async throws {
        for name in ["__host", "__tvbox", "fetch", "XMLHttpRequest", "require", "std", "os"] {
            let answer = try await PlayerLayoutScript.load(layout("return HStack(Back(), Text(typeof globalThis['\(name)']))")).render(base)
            #expect(answer.view.children.last?.options["text"] == .string("undefined"), "\(name)")
        }
        for text in ["import x from 'https://example.com/a.js'; export default () => Back()", "import x from 'assets://tvbox/prelude.js'; export default () => Back()"] {
            await #expect(throws: PlayerLayoutError.self) { _ = try await PlayerLayoutScript.load(text) }
        }
        // Loaded later, too.
        let late = try await PlayerLayoutScript.load("let got = 'nothing'; import('layout://other').then(() => got = 'loaded', () => {}); export default () => HStack(Back(), Text(got))")
        _ = try await late.render(base)
        #expect(try await late.render(base).view.children.last?.options["text"] == .string("nothing"))
    }

    @Test func aBrokenLayoutIsRefused() async throws {
        await #expect(throws: PlayerLayoutError.noBack) { _ = try await PlayerLayoutScript.check(layout("return HStack(PlayPause())")) }
        await #expect(throws: PlayerLayoutError.slow) { _ = try await PlayerLayoutScript.check(layout("while (true) {}")) }
        await #expect(throws: PlayerLayoutError.self) { _ = try await PlayerLayoutScript.check("export const name = 'x'") }
        await #expect(throws: PlayerLayoutError.self) { _ = try await PlayerLayoutScript.check(layout("return 5")) }
        await #expect(throws: PlayerLayoutError.self) { _ = try await PlayerLayoutScript.check(layout("let v = Back(); for (;;) v = HStack(v); return v")) }
        await #expect(throws: PlayerLayoutError.self) { _ = try await PlayerLayoutScript.check("<html>") }
    }

    @Test func onlyATouchAsksThePlayer() async throws {
        let script = try await PlayerLayoutScript.load(layout("player.skip(10); return HStack(Back(), Button('star', () => player.next()))"))
        let first = try await script.render(base)
        #expect(first.commands.isEmpty)
        let action = try #require(first.view.children.last?.options["action"]?.int)
        #expect(try await script.call(action, of: first.run).commands.map(\.name) == ["next"])
    }

    @Test func aButtonChangesStateAndAsksThePlayer() async throws {
        let script = try await PlayerLayoutScript.load(layout("""
            const open = state(false);
            return HStack(Back(), open.value && Danmaku(), Button("ellipsis", () => { open.toggle(); player.skip(-10); }));
            """))
        let first = try await script.render(base)
        #expect(!first.view.parts.contains("Danmaku"))
        let action = try #require(first.view.children.last?.options["action"]?.int)
        let second = try await script.call(action, of: first.run)
        #expect(second.view.parts.contains("Danmaku"))
        #expect(second.commands == [.init(name: "skip", value: -10)])
        // A tap that comes late still finds what was on the screen.
        #expect(try await script.call(action, of: first.run).commands.count == 1)
        _ = try await script.call(action, of: second.run)
        // Kept while the player changes; the commands aren't sent again.
        let third = try await script.render(base)
        #expect(third.view.parts.contains("Danmaku"))
        #expect(third.commands.isEmpty)
    }
}

@Suite struct PlayerLayoutEngineTests {
    @Test func aSpacerTakesThePlaceOfTheGap() async throws {
        let frames = try await arrange(layout("return HStack({ spacing: 12 }, Back(), Spacer(), Settings()).align('topLeading')"), base, Sizes(there: film))
        #expect(frames["Back"] == CGRect(x: 0, y: 0, width: 44, height: 44))
        #expect(frames["Settings"] == CGRect(x: base.width - 44, y: 0, width: 44, height: 44))
    }

    @Test func aPartThatIsntThereTakesNoRoom() async throws {
        let script = layout("return HStack({ spacing: 10 }, Back(), Favorite(), HStack(Guide()).glass(), Settings()).align('topLeading')")
        let frames = try await arrange(script, base, Sizes(there: film))
        #expect(frames["Settings"]?.minX == 54)
        let answer = try await PlayerLayoutScript.load(script).render(base)
        let items = PlayerLayoutEngine.arrange(answer.view, in: CGRect(x: 0, y: 0, width: 700, height: 300), host: Sizes(there: film)).items
        #expect(!items.contains { $0.content == .glass })
    }

    @Test func aLiveWidthFollowsTheVideoWithoutTheScript() async throws {
        let answer = try await PlayerLayoutScript.load(layout("return ZStack(Back(), Capsule().fill('#ff5a5f').height(4).width(player.progress).onDrag(player.scrub))")).render(base)
        let items = PlayerLayoutEngine.arrange(answer.view, in: CGRect(x: 0, y: 0, width: 700, height: 300), host: Sizes(there: film)).items
        let bar = try #require(items.first { $0.content == .shape })
        #expect(bar.liveWidth?.name == .progress)
        #expect(bar.frame.width == 700 && bar.frame.height == 4)
        #expect(items.contains { if case .touch(_, _, _, scrub: true, _, _) = $0.content { true } else { false } })
        // Used as a number, it says what to do instead.
        await #expect(throws: PlayerLayoutError.self) { _ = try await PlayerLayoutScript.load(layout("return HStack(Back(), Text(player.progress * 2))")).render(base) }
    }

    @Test func scaleTakesItsRoom() async throws {
        let answer = try await PlayerLayoutScript.load(layout("return HStack({ spacing: 0 }, Back(), Rectangle().width(20).height(10).scale(2), Circle().width(5).height(5)).align('topLeading')")).render(base)
        let items = PlayerLayoutEngine.arrange(answer.view, in: CGRect(x: 0, y: 0, width: 700, height: 300), host: Sizes(there: film)).items.filter { $0.content == .shape }
        #expect(items.map(\.scale) == [2, 1])
        #expect(items[0].frame.size == CGSize(width: 40, height: 20))
        #expect(items[1].frame.minX == items[0].frame.maxX)
    }

    @Test func glassCanBeOffOrYourOwn() async throws {
        let answer = try await PlayerLayoutScript.load(layout("""
            return HStack(Back().glass(false), PlayPause().glass(), FullScreen().glass({ style: 'clear', tint: '#ff0000' }), HStack(Speed()).glass(false), HStack(Rotate()).glass(12));
            """)).render(base)
        let parts = answer.view.children
        #expect(parts[0].options["plain"] == .bool(true) && parts[0].modifiers.isEmpty)
        #expect(parts[1].options["plain"] == .bool(false) && parts[1].modifiers.isEmpty)
        #expect(parts[2].options["plain"] == .bool(true) && parts[2].modifiers.map(\.name) == ["glass"])
        #expect(parts[3].modifiers.isEmpty)
        #expect(parts[4].modifiers.map(\.name) == ["glass"])
    }

    @Test func tagsChangeOnlyWhatIsAsked() {
        #expect(PlaybackTagStyle.Change(["look": .null, "show": .null]) == nil)
        let viewers = PlaybackTagStyle(look: .colors, size: .large, hidden: [.bitrate])
        #expect(viewers.changed(by: nil) == viewers)
        let larger = viewers.changed(by: .init(["size": .number(26)]))
        #expect(larger.scale == 2 && larger.look == .colors && larger.hidden == [.bitrate])
        let picked = viewers.changed(by: .init(["show": .array([.string("range")]), "look": .string("badges"), "plain": .bool(true)]))
        #expect(picked.shown(PlaybackTagStyle.samples).map(\.kind) == [.range] && !picked.badgeTiles && picked.scale == 1.25)
    }

    @Test func anyNumberIsSafe() async throws {
        for number in ["1e308", "-1e308", "-5", "0", "1e9"] {
            let answer = try await PlayerLayoutScript.load(layout("""
                const n = \(number);
                return ZStack(Back(), HStack({ spacing: n }, Circle().width(n).padding(n), Text('a').offset(n, n), Settings().size(n)).padding(n).frame({ minWidth: n, height: n }), Shade('top', n));
                """)).render(base)
            for item in PlayerLayoutEngine.arrange(answer.view, in: CGRect(x: 0, y: 0, width: 700, height: 300), host: Sizes(there: film)).items {
                #expect([item.frame.minX, item.frame.minY, item.frame.width, item.frame.height].allSatisfy { $0.isFinite && abs($0) <= 20_000 })
            }
        }
    }

    @Test func aTapAndALongPressShareAView() async throws {
        let answer = try await PlayerLayoutScript.load(layout("return ZStack(Back(), Rectangle().onTap(() => {}).onLongPress(() => {}))")).render(base)
        let touches = PlayerLayoutEngine.arrange(answer.view, in: CGRect(x: 0, y: 0, width: 700, height: 300), host: Sizes(there: film)).items.compactMap {
            if case .touch(let tap, let press, _, _, _, _) = $0.content { (tap, press) } else { nil }
        }
        #expect(touches.count == 1 && touches.first?.0 != nil && touches.first?.1 != nil)
    }

    @Test func deepLayoutsStayQuick() async throws {
        let script = layout("let v = Back(); for (let i = 0; i < 30; i++) v = i % 2 ? HStack(v, Spacer()) : VStack(v, Spacer()); return v")
        let answer = try await PlayerLayoutScript.load(script).render(base)
        let start = ContinuousClock.now
        _ = PlayerLayoutEngine.arrange(answer.view, in: CGRect(x: 0, y: 0, width: 700, height: 300), host: Sizes(there: film))
        #expect(ContinuousClock.now - start < .seconds(1))
    }
}

@Suite struct StandardPlayerLayoutTests {
    @Test func itPassesTheCheckLayoutsPass() async throws {
        let script = try await PlayerLayoutScript.check(PlayerLayoutLibrary.template)
        #expect(script.info.name == "Standard")
    }

    @Test func inLandscape() async throws {
        let frames = try await arrange(PlayerLayoutLibrary.template, base, Sizes(there: film))
        let width = CGFloat(base.width), height = CGFloat(base.height)
        #expect(frames["Back"] == CGRect(x: 16, y: 16, width: 44, height: 44))
        #expect(frames["Title"] == CGRect(x: 72, y: 27, width: 300, height: 22))
        #expect(frames["Settings"] == CGRect(x: width - 60, y: 16, width: 44, height: 44))
        #expect(frames["PlayPause"] == CGRect(x: width / 2 - 34, y: height / 2 - 34, width: 68, height: 68))
        #expect(frames["SkipBack"]?.maxX == width / 2 - 34 - 20)
        #expect(frames["SeekBar"] == CGRect(x: 16, y: height - 16 - 74, width: width - 32, height: 74))
        // The buttons stand in the seek bar's time row.
        #expect(frames["Rotate"] == CGRect(x: width - 52, y: height - 90, width: 36, height: 36))
        #expect(frames["Logo"]?.maxY == height - 92)
        #expect(frames["Lock"] == CGRect(x: 16, y: height / 2 - 22, width: 44, height: 44))
        #expect(frames["SaveFrame"]?.maxX == width - 16)
    }

    @Test func uprightTheTitleAndTheButtonsGetRows() async throws {
        var context = PlayerLayoutScript.samples[1]
        context.width = 390
        let frames = try await arrange(PlayerLayoutLibrary.template, context, Sizes(there: film))
        let bottom = CGFloat(context.height) - 16
        #expect(frames["Title"]?.minY == 70)
        #expect(frames["SeekBar"]?.maxY == bottom - 44)
        #expect(frames["Next"] == CGRect(x: 16, y: bottom - 36, width: 36, height: 36))
        #expect(frames["Episodes"]?.width == 110)
        #expect(frames["Rotate"]?.maxX == 374)
        // Too narrow for the names.
        context.width = 320
        #expect(try await arrange(PlayerLayoutLibrary.template, context, Sizes(there: film))["Episodes"]?.width == 42)
    }

    @Test func tooManyButtonsPutAudioUnderThem() async throws {
        var context = PlayerLayoutScript.samples[1]
        context.width = 320
        let many = film.union(["PictureSize", "PictureAspect", "ChangeSource", "SkipIntro", "Audio"])
        let frames = try await arrange(PlayerLayoutLibrary.template, context, Sizes(there: many))
        #expect(frames["Audio"]?.maxX == 304)
        #expect(try #require(frames["Audio"]?.minY) > #require(frames["Title"]?.maxY))
    }
}

@MainActor @Suite struct PlayerLayoutLibraryTests {
    @Test func anAddedLayoutIsKeptAndUsed() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let suite = "layouts-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let library = PlayerLayoutLibrary(folder: folder, defaults: defaults) { url in
            url.path().contains("page") ? Data("<!DOCTYPE html><html><body>Hi</body></html>".utf8) : Data(PlayerLayoutLibrary.template.utf8)
        }
        await #expect(throws: (any Error).self) { try await library.add("not an address") }
        await #expect(throws: (any Error).self) { try await library.add("https://example.com/page") }
        #expect(library.items.isEmpty && library.script == nil)
        let item = try await library.add(" https://example.com/mine.js ")
        #expect(item.name == "Standard" && library.chosen == item.id && library.script == PlayerLayoutLibrary.template)
        // The same address again is the same layout.
        #expect(try await library.add("https://example.com/mine.js").id == item.id)
        let again = PlayerLayoutLibrary(folder: folder, defaults: defaults)
        #expect(again.items == [item] && again.chosen == item.id)
        again.remove(item.id)
        #expect(again.chosen == nil && again.script == nil && again.items.isEmpty)
    }
}
