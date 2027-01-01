#if os(iOS)
import SwiftUI
import TVCore

/// The layouts of the player and the app's pages (Sources › Layouts) for the assistant: read, write, change in parts, try and undo.
/// As TikPiko's game tools: a change is tried at once and its answer says what is wrong, what doesn't work is kept as a
/// draft to mend rather than write again, and earlier versions come back.
@MainActor enum LayoutTools {
    static func make(_ context: AgentToolContext) -> [AppTool] {
        let layout = Schema.string("A layout's id or name from layouts_list, or `standard`.")
        return [
            AppTool("layouts_list", .read, """
                The layouts on this iPhone or iPad: which is in use, the pages each one draws, and drafts that don't work yet. A layout is \
                either one script that arranges the video player's controls, or a project: a folder of scripts that draws any of \
                the player, Watch Now, Explore (Discover), the Music tab, the bookshelves of Manga and Novels, the pages of a title, a video, an album, an artist, a book \
                and a comic, and the music player. Every page can have a 3D scene with three.js: Watch Now, Explore, Music, the bookshelves and a book's and a comic's page can be all scene, the others have one with their views.
                """, Schema.object()) { _ in list(context) },

            AppTool("layout_read", .read, """
                Reads a file of a layout, numbered (`  12| code`), or only the lines with `find` in them (in every file, unless `file` \
                is given), the quickest way to a place. A project without `file` answers with its files. Before the first change read \
                `guide` for the player, `project_guide` for pages and projects. `standard` is the app's own player layout as a script, `standard_pages` a \
                project with the player and every page exactly as the app has them: start from it for small changes. `example` is a project in 3D with \
                every page but the player. When `truncated` is true, read on from `last_line + 1`.
                """, Schema.object([
                    "layout": Schema.string("A layout's id or name from layouts_list, `standard`, `standard_pages`, `example`, `guide` or `project_guide`."),
                    "file": Schema.string("A file of a project, such as `pages/explore.js`."),
                    "find": Schema.string("Only the lines with these words, whatever their case."),
                    "start_line": Schema.integer("First line (default 1).", minimum: 1),
                    "end_line": Schema.integer("Last line (default: as many as fit).", minimum: 1),
                ], required: ["layout"])) { args in try read(args, context) },

            AppTool("layout_edit", .change, """
                Changes a layout, tries every page it draws and puts it in use at once. Give `edits` (each with its `file` in a project) \
                and `files` to write or remove whole files, all in one call; for a player layout of one script written anew, its `content`. Without `layout` \
                a new one is made: a project needs `project.json`. A player layout becomes a project when you add `project.json`; its script is `player.js`. `standard`, `standard_pages`, \
                `example` and layouts added by address stay as they are: the change becomes a copy, whose id is in the answer; give it a \
                name of its own. Act on the `problems` in the answer. When `ok` is false the app keeps what it had, and what you wrote is \
                kept as a draft under the id in the answer: mend it with `edits`, don't send it all again.
                """, Schema.object([
                    "layout": layout,
                    "edits": .object(["type": .str("array"), "description": .str("Made in this order; none counts when one doesn't fit."), "items": Schema.object([
                        "file": Schema.string("The project's file; not needed for a player layout of one script."),
                        "find": Schema.string("Text that is in the file exactly once, copied without the line numbers."),
                        "replace": Schema.string("What to put in its place (may be empty)."),
                    ], required: ["find", "replace"])]),
                    "files": .object(["type": .str("array"), "description": .str("Whole files of a project, written before the edits."), "items": Schema.object([
                        "file": Schema.string("Its path in the project, such as `shared/look.js`."),
                        "content": Schema.string("All of it. Left out, the file is removed."),
                    ], required: ["file"])]),
                    "content": Schema.string("The whole script of a player layout, instead of edits."),
                    "use": Schema.boolean("Put it in use (default true)."),
                ]), summary: { args in summary(args, context) }) { args in try await edit(args, context) },

            AppTool("layout_test", .read, """
                Tries every page a layout draws, out of sight, and says what looks wrong (`problems`). With `place` it lays the player out in \
                that kind of place and says where every part went ([x, y, width, height] in points from the top left) and which parts the standard \
                layout shows there but this one doesn't (`not_shown`). layout_edit already tests everything; use this to see exact positions.
                """, Schema.object([
                    "layout": layout,
                    "place": Schema.string("Where the player is: a phone held sideways or upright, a small phone, in a video's page, a live channel, while a video loads, or an iPad.", enum: PlayerLayoutTrial.scenes.map(\.name)),
                ], required: ["layout"])) { args in
                    let found = try find(args.requiredString("layout"), context)
                    let place = try args.choice("place", PlayerLayoutTrial.scenes.map(\.name))
                    return try await checked {
                        let project = try found.project
                        _ = try await PlayerLayoutScript.check(project)
                        var answer = try await report(project, only: place)
                        if let failed = try await sceneFailure(project, &answer) { answer["problems"] = .list([.str(failed)] + (answer["problems"]??.array ?? [])) }
                        answer["layout"] = .str(found.id)
                        return .obj(answer)
                    }
                },

            AppTool("layout_undo", .change, """
                Brings back a layout as it was `steps` changes ago (1 is before the last change; the last 10 are kept). What it is now \
                is kept too, so this can be undone as well. A draft is just thrown away.
                """, Schema.object(["layout": layout, "steps": Schema.integer("How many changes back (default 1).", minimum: 1, maximum: 10)], required: ["layout"]),
                summary: { args in (L10n.text("Undo changes to the layout “%@”?", name(args, context)), nil) }) { args in try await undo(args, context) },

            AppTool("layout_use", .change, "Puts a layout in use; `standard` goes back to the app's own player and pages.", Schema.object(["layout": layout], required: ["layout"]),
                summary: { args in (L10n.text("Use the layout “%@”?", name(args, context)), nil) }) { args in
                    let found = try find(args.requiredString("layout"), context)
                    guard found.kind != .draft, !["example", "standard_pages"].contains(found.id) else { throw AgentToolError("A draft doesn't work yet, and `example` and `standard_pages` have to be copied first: change it with layout_edit.") }
                    library.choose(found.kind == .standard ? nil : found.id)
                    return list(context)
                },

            AppTool("layout_add", .change, "Adds a layout (a player layout's script or a zipped project) from its web address, or updates the one added from there, and puts it in use.",
                Schema.object(["url": Schema.string("The http or https address of the layout's file.")], required: ["url"]),
                summary: { args in (L10n.text("Add a layout from %@?", ((try? args.string("url")) ?? nil).flatMap { URL(string: $0)?.host() } ?? "?"), nil) }) { args in
                    let url = try args.requiredString("url")
                    let item = try await checked { try await library.add(url) }
                    return .obj(["layout": .str(item.id), "name": .str(item.name), "in_use": .bool(true)])
                },

            AppTool("layout_remove", .destructive, "Deletes a layout and its earlier versions, only when the viewer asked for it.", Schema.object(["layout": layout], required: ["layout"]),
                summary: { args in (L10n.text("Delete the layout “%@”?", name(args, context)), nil) }) { args in
                    let found = try find(args.requiredString("layout"), context)
                    guard found.kind != .standard else { throw AgentToolError("The app's own can't be removed.") }
                    context.layoutDrafts[found.id] = nil
                    library.remove(found.id)
                    return list(context)
                },
        ]
    }

    private static var library: PlayerLayoutLibrary { .shared }

    // MARK: Finding and reading

    private enum Kind { case standard, own, added, draft }
    private struct Found {
        let id: String, name: String, files: [String: String], assets: [String: Data], kind: Kind
        var isFolder: Bool { files[LayoutProject.manifest] != nil || files.count > 1 }
        var project: LayoutProject { get throws { try PlayerLayoutLibrary.project(files, assets: assets) } }
    }

    private static func find(_ words: String, _ context: AgentToolContext) throws -> Found {
        if words.caseInsensitiveCompare("standard") == .orderedSame { return Found(id: "standard", name: L10n.text("Standard"), files: ["player.js": PlayerLayoutLibrary.template], assets: [:], kind: .standard) }
        if words == "standard_pages", let pages = LayoutProject.standard { return Found(id: words, name: L10n.text("Standard"), files: pages.files, assets: pages.assets, kind: .standard) }
        if words == "example", let example = LayoutProject.example { return Found(id: "example", name: example.info.name, files: example.files, assets: example.assets, kind: .standard) }
        let item = library.items.first { $0.id == words } ?? library.items.first { $0.name.caseInsensitiveCompare(words) == .orderedSame }
        func called(_ files: [String: String]) -> String { files[LayoutProject.manifest].flatMap(JSONValue.parse)?.object?["name"]?.string ?? "" }
        let id = item?.id ?? context.layoutDrafts.first { called($0.value).caseInsensitiveCompare(words) == .orderedSame }?.key ?? words, kept = library.project(of: id)
        if let draft = context.layoutDrafts[id] { return Found(id: id, name: item?.name ?? L10n.text("New Layout"), files: draft, assets: kept?.assets ?? [:], kind: .draft) }
        guard let item, let kept else { throw AgentToolError("There is no layout `\(words)`. Call layouts_list.") }
        return Found(id: id, name: item.name, files: kept.files, assets: kept.assets, kind: item.address == nil ? .own : .added)
    }

    private static func name(_ args: AgentArguments, _ context: AgentToolContext) -> String {
        let words = ((try? args.string("layout")) ?? nil) ?? "?"
        return (try? find(words, context).name) ?? words
    }

    private static func list(_ context: AgentToolContext) -> JSONValue {
        let items = library.items.map { item in
            JSONValue.obj(["id": .str(item.id), "name": .str(item.name), "author": .text(item.author), "from": .text(item.address?.host()), "pages": .list((item.pages ?? ["player"]).map(JSONValue.str)),
                           "in_use": library.chosen == item.id ? .bool(true) : nil, "has_draft": context.layoutDrafts[item.id] == nil ? nil : .bool(true),
                           "earlier_versions": library.versions(of: item.id).isEmpty ? nil : .num(library.versions(of: item.id).count)])
        }
        let drafts = context.layoutDrafts.keys.filter { id in !library.items.contains { $0.id == id } }.sorted()
        return .capped("layouts", [.obj(["id": .str("standard"), "in_use": library.chosen == nil ? .bool(true) : nil])] + items, limit: 30, extra: [
            "drafts": drafts.isEmpty ? nil : .list(drafts.map(JSONValue.str)),
            "not_showing_because": library.failure.map(JSONValue.str),
            "pages_not_showing": library.pageFailures.isEmpty ? nil : .object(Dictionary(uniqueKeysWithValues: library.pageFailures.map { ($0.key.rawValue, JSONValue.str($0.value)) })),
            "needs": (UserDefaults.standard.object(forKey: NewPlayerControls.key) as? Bool ?? NewPlayerControls.standard) ? nil : .str("Player layouts only show with New Player Controls (Settings › Playback), which is off."),
        ])
    }

    private static func read(_ args: AgentArguments, _ context: AgentToolContext) throws -> JSONValue {
        let words = try args.requiredString("layout"), guides = ["guide": PlayerLayoutLibrary.guide, "project_guide": LayoutProject.guide]
        let found = try guides[words].map { Found(id: words, name: "", files: [words: $0], assets: [:], kind: .standard) } ?? find(words, context)
        var fields: [String: JSONValue?] = ["layout": .str(found.id), "draft": found.kind == .draft ? .bool(true) : nil]
        let file = try args.string("file") ?? (found.files.count == 1 ? found.files.keys.first : nil)
        if let find = try args.string("find") {
            // In every file: which one a line is in stands before it.
            var all: [JSONValue] = [], count = 0
            for (path, text) in found.files.sorted(by: { $0.key < $1.key }) where file == nil || file == path {
                let lines = AgentScriptText.search(find, in: text)
                count += lines.count
                all += lines.lines.map { .str(file == nil ? "\(path): \($0)" : $0) }
            }
            fields["found"] = .num(count); fields["lines"] = .list(Array(all.prefix(80)))
            return .obj(fields)
        }
        guard let file else {
            fields["files"] = .list(found.files.sorted { $0.key < $1.key }.map { .obj(["file": .str($0.key), "lines": .num(AgentScriptText.lines($0.value).count)]) })
            fields["pictures"] = found.assets.isEmpty ? nil : .list(found.assets.keys.sorted().map(JSONValue.str))
            return .obj(fields)
        }
        guard let text = found.files[file] else { throw AgentToolError("There is no file `\(file)` in it. Its files are: \(found.files.keys.sorted().joined(separator: ", ")).") }
        let excerpt = try AgentScriptText.excerpt(text, from: try args.int("start_line"), to: try args.int("end_line"))
        fields.merge(["file": found.isFolder ? .str(file) : nil, "first_line": .num(excerpt.first), "last_line": .num(excerpt.last), "total_lines": .num(excerpt.total),
                      "truncated": .bool(excerpt.truncated), "text": .str(excerpt.text)]) { _, new in new }
        return .obj(fields)
    }

    // MARK: Changing

    /// What a call would change: the layout it starts from, and the files it leaves.
    private static func change(_ args: AgentArguments, _ context: AgentToolContext) throws -> (from: Found?, files: [String: String]) {
        let from = try args.string("layout").map { try find($0, context) }
        var files = from?.files ?? [:]
        if let content = try args.text("content") {
            guard !args.has("edits"), !args.has("files") else { throw AgentToolError("Give either `content`, or `edits` and `files`.") }
            guard from?.isFolder != true else { throw AgentToolError("That is a project: give `files` or `edits` with a `file`.") }
            return (from, ["player.js": content])
        }
        for item in args.values["files"]?.array ?? [] {
            guard let file = item.object?["file"]?.string else { throw AgentToolError("Each of `files` needs a `file`.") }
            files[file] = item.object?["content"]?.string
        }
        var edits: [(file: String, edits: [AgentScriptText.Edit])] = []
        for item in args.values["edits"]?.array ?? [] {
            guard let find = item.object?["find"]?.string, let replace = item.object?["replace"]?.string else { throw AgentToolError("Each edit needs `find` and `replace`.") }
            guard let file = item.object?["file"]?.string ?? (files.count == 1 ? files.keys.first : nil) else { throw AgentToolError("Each edit of a project needs its `file`.") }
            let edit = AgentScriptText.Edit(find: find, replace: replace)
            if let index = edits.firstIndex(where: { $0.file == file }) { edits[index].edits.append(edit) } else { edits.append((file, [edit])) }
        }
        for (file, list) in edits {
            guard let text = files[file] else { throw AgentToolError("There is no file `\(file)`.") }
            do { files[file] = try AgentScriptText.applying(list, to: text) } catch let error as AgentToolError { throw AgentToolError("\(file): \(error.localizedDescription)") }
        }
        guard files != from?.files, !files.isEmpty else { throw AgentToolError("Nothing changes. Give `edits`, `files` or `content`, and the `layout` they are for.") }
        return (from, files)
    }

    private static func summary(_ args: AgentArguments, _ context: AgentToolContext) -> (summary: String, detail: String?) {
        guard args.has("layout") else { return (L10n.text("Make a new layout?"), nil) }
        guard let change = try? change(args, context), let from = change.from else { return (L10n.text("Change the layout “%@”?", name(args, context)), nil) }
        let changed = Set(from.files.keys).union(change.files.keys).filter { from.files[$0] != change.files[$0] }.sorted()
        let detail = changed.prefix(6).map { AgentScriptText.unifiedDiff(old: from.files[$0] ?? "", new: change.files[$0] ?? "", name: from.isFolder ? $0 : from.name, maxLines: 60 / min(6, changed.count)) }
        return (L10n.text("Change the layout “%@”?", from.name), detail.joined(separator: "\n"))
    }

    private static func edit(_ args: AgentArguments, _ context: AgentToolContext) async throws -> JSONValue {
        let (from, files) = try change(args, context), use = try args.bool("use") ?? true
        // The app's own and those added by address stay as they are.
        let id = switch from?.kind { case .own?, .draft?: from?.id ?? UUID().uuidString; default: UUID().uuidString }
        func draft(_ error: String) -> JSONValue {
            context.layoutDrafts[id] = files
            return .obj(["ok": .bool(false), "layout": .str(id), "error": .str(error), "kept": .str("What you wrote is kept as a draft under this id. The app shows what it did before.")])
        }
        // Taken once the scripts work: what the trial finds wrong is told, not refused.
        do {
            let project = try PlayerLayoutLibrary.project(files, assets: from?.assets ?? [:])
            _ = try await PlayerLayoutScript.check(project)
            var tried: [String: JSONValue?] = [:]
            if let failed = try await sceneFailure(project, &tried) { return draft(failed) }
            let item = try await library.keep(project, as: id)
            context.layoutDrafts[id] = nil
            if use { library.choose(item.id) }
            Diagnostics.shared.record(.info, "agent", "layout_edit files=\(files.count) bytes=\(files.values.reduce(0) { $0 + $1.utf8.count })")
            var answer: [String: JSONValue?] = ["ok": .bool(true), "layout": .str(item.id), "name": .str(item.name), "in_use": .bool(library.chosen == item.id),
                                                "pages": item.pages.map { .list($0.map(JSONValue.str)) }, "copy_of": from.flatMap { $0.kind == .standard || $0.kind == .added ? .str($0.name) : nil }]
            answer.merge(tried) { own, _ in own }
            do { answer.merge(try await report(project)) { own, _ in own } }
            catch { answer["problems"] = .list([.str(error.localizedDescription)]) }
            return .obj(answer)
        } catch let error as PlayerLayoutError { return draft(error.localizedDescription) }
        catch let error as LayoutProject.Problem { return draft(error.localizedDescription) }
    }

    /// What looks wrong in the pages made of views.
    private static func report(_ project: LayoutProject, only place: String? = nil) async throws -> [String: JSONValue?] {
        var answer = project.pages[.player] == nil ? [:] : try await PlayerLayoutTrial.report(project, only: place)
        var problems = answer["problems"]??.array ?? []
        for page in LayoutProject.Page.allCases where page != .player && project.pages[page]?.draw == .views {
            if let failed = try await PlayerLayoutScript.failingTouch(project, page: page) { problems.append(.str("\(page.rawValue): a button or gesture fails when it is touched: \(failed.localizedDescription)")) }
        }
        answer["problems"] = .list(problems)
        return answer
    }
    /// Runs the 3D pages. ThreeRT holds one page, so the one on the screen starts again after by itself.
    private static func sceneFailure(_ project: LayoutProject, _ answer: inout [String: JSONValue?]) async throws -> String? {
        let pages = LayoutProject.Page.allCases.filter { project.pages[$0]?.drawnInSpace != nil }
        guard !pages.isEmpty else { return nil }
        PageSceneTrial.running = true
        defer { PageSceneTrial.running = false }
        for page in pages {
            switch await PageSceneTrial.run(project, page) {
            case .works: break
            case .fails(let reason): return "\(page.rawValue): \(reason)"
            case .untested(let reason): answer["not_tested"] = .str(reason)
            }
        }
        return nil
    }

    private static func undo(_ args: AgentArguments, _ context: AgentToolContext) async throws -> JSONValue {
        let found = try find(args.requiredString("layout"), context)
        if found.kind == .draft { context.layoutDrafts[found.id] = nil; return list(context) }
        let versions = library.versions(of: found.id), steps = try args.int("steps", in: 1...10, default: 1)
        guard versions.indices.contains(steps - 1) else { throw AgentToolError("There are only \(versions.count) earlier versions.") }
        let item = try await checked { try await library.keep(PlayerLayoutLibrary.project(versions[steps - 1], assets: found.assets), as: found.id) }
        return .obj(["ok": .bool(true), "layout": .str(item.id), "name": .str(item.name), "in_use": .bool(library.chosen == item.id)])
    }

    private static func checked<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() }
        catch let error as PlayerLayoutError { throw AgentToolError(error.localizedDescription) }
        catch let error as LayoutProject.Problem { throw AgentToolError(error.localizedDescription) }
    }
}
#endif
