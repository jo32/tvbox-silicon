#if os(iOS)
import SwiftUI
import TVCore

/// The video player's layouts (Sources › Player Layouts) for the assistant: read, write, change in parts, try and undo.
/// As TikPiko's game tools: a change is tried at once and its answer says what is wrong, what doesn't work is kept as a
/// draft to mend rather than write again, and earlier versions come back.
@MainActor enum LayoutTools {
    static func make(_ context: AgentToolContext) -> [AppTool] {
        let layout = Schema.string("A layout's id or name from layouts_list, or `standard`.")
        return [
            AppTool("layouts_list", .read, """
                The layouts of the video player's controls on this iPhone or iPad: which is in use, and drafts that don't work \
                yet. A layout is a script that arranges, resizes, recolours, adds or leaves out the player's buttons, seek bar, badges and glass.
                """, Schema.object()) { _ in list(context) },

            AppTool("layout_read", .read, """
                Reads a player layout's script, numbered (`  12| code`), or only the lines with `find` in them, the quickest way to \
                a place. `guide` explains how layouts are written: read it before the first change. `standard` is the app's own \
                layout as a script, starting with a list of every size, colour, glass and gap. When `truncated` is true, read on \
                from `last_line + 1`.
                """, Schema.object([
                    "layout": Schema.string("A layout's id or name from layouts_list, `standard`, or `guide`."),
                    "find": Schema.string("Only the lines with these words, whatever their case."),
                    "start_line": Schema.integer("First line (default 1).", minimum: 1),
                    "end_line": Schema.integer("Last line (default: as many as fit).", minimum: 1),
                ], required: ["layout"])) { args in try read(args, context) },

            AppTool("layout_edit", .change, """
                Changes a player layout, tries it in every kind of place and puts it in use, also in a player that is open. Give \
                `edits`, all of them in one call, or for a layout written anew its whole `content` without `layout`. `standard` and layouts \
                added by address stay as they are: the change becomes a copy, whose id is in the answer; give it a name of its own \
                (`export const name`). Act on the `problems` in the answer. When `ok` is false the player keeps what it had, and what \
                you wrote is kept as a draft under the id in the answer: mend it with `edits`, don't send it all again.
                """, Schema.object([
                    "layout": layout,
                    "edits": .object(["type": .str("array"), "description": .str("Made in this order; none counts when one doesn't fit."), "items": Schema.object([
                        "find": Schema.string("Text that is in the script exactly once, copied without the line numbers."),
                        "replace": Schema.string("What to put in its place (may be empty)."),
                    ], required: ["find", "replace"])]),
                    "content": Schema.string("The whole script, instead of edits."),
                    "use": Schema.boolean("Put it in use (default true)."),
                ]), summary: { args in summary(args, context) }) { args in try await edit(args, context) },

            AppTool("layout_test", .read, """
                Lays the player out by a layout, out of sight, in one kind of place and says where every part went ([x, y, width, height] \
                in points from the top left), what looks wrong (`problems`) and which parts the standard layout shows there but this one \
                doesn't (`not_shown`). layout_edit already checks every place; use this to see exact positions.
                """, Schema.object([
                    "layout": layout,
                    "place": Schema.string("Where: a phone held sideways or upright, a small phone, in a video's page, a live channel, while a video loads, or an iPad. All, without positions, if left out.", enum: PlayerLayoutTrial.scenes.map(\.name)),
                ], required: ["layout"])) { args in
                    let found = try find(args.requiredString("layout"), context)
                    let place = try args.choice("place", PlayerLayoutTrial.scenes.map(\.name))
                    var answer = try await checked { _ = try await PlayerLayoutScript.check(found.text); return try await PlayerLayoutTrial.report(found.text, only: place) }
                    answer["layout"] = .str(found.id)
                    return .obj(answer)
                },

            AppTool("layout_undo", .change, """
                Brings back a layout as it was `steps` changes ago (1 is before the last change; the last 10 are kept). What it is now \
                is kept too, so this can be undone as well. A draft is just thrown away.
                """, Schema.object(["layout": layout, "steps": Schema.integer("How many changes back (default 1).", minimum: 1, maximum: 10)], required: ["layout"]),
                summary: { args in (L10n.text("Undo changes to the player layout “%@”?", name(args, context)), nil) }) { args in try await undo(args, context) },

            AppTool("layout_use", .change, "Puts a player layout in use; `standard` goes back to the app's own.", Schema.object(["layout": layout], required: ["layout"]),
                summary: { args in (L10n.text("Use the player layout “%@”?", name(args, context)), nil) }) { args in
                    let found = try find(args.requiredString("layout"), context)
                    guard found.kind != .draft else { throw AgentToolError("That layout is a draft that doesn't work yet. Mend it with layout_edit.") }
                    library.choose(found.kind == .standard ? nil : found.id)
                    return list(context)
                },

            AppTool("layout_add", .change, "Adds a player layout from its web address, or updates the one added from there, and puts it in use.",
                Schema.object(["url": Schema.string("The http or https address of the layout's file.")], required: ["url"]),
                summary: { args in (L10n.text("Add a player layout from %@?", ((try? args.string("url")) ?? nil).flatMap { URL(string: $0)?.host() } ?? "?"), nil) }) { args in
                    let url = try args.requiredString("url")
                    let item = try await checked { try await library.add(url) }
                    return .obj(["layout": .str(item.id), "name": .str(item.name), "in_use": .bool(true)])
                },

            AppTool("layout_remove", .destructive, "Deletes a player layout and its earlier versions, only when the viewer asked for it.", Schema.object(["layout": layout], required: ["layout"]),
                summary: { args in (L10n.text("Delete the player layout “%@”?", name(args, context)), nil) }) { args in
                    let found = try find(args.requiredString("layout"), context)
                    guard found.kind != .standard else { throw AgentToolError("The standard layout can't be removed.") }
                    context.layoutDrafts[found.id] = nil
                    library.remove(found.id)
                    return list(context)
                },
        ]
    }

    private static var library: PlayerLayoutLibrary { .shared }

    // MARK: Finding and reading

    private enum Kind { case standard, own, added, draft }
    private struct Found { let id: String, name: String, text: String, kind: Kind }

    private static func find(_ words: String, _ context: AgentToolContext) throws -> Found {
        if words.caseInsensitiveCompare("standard") == .orderedSame { return Found(id: "standard", name: L10n.text("Standard"), text: PlayerLayoutLibrary.template, kind: .standard) }
        let item = library.items.first { $0.id == words } ?? library.items.first { $0.name.caseInsensitiveCompare(words) == .orderedSame }
        let id = item?.id ?? words
        if let draft = context.layoutDrafts[id] { return Found(id: id, name: item?.name ?? L10n.text("New Layout"), text: draft, kind: .draft) }
        guard let item, let text = library.text(of: id) else { throw AgentToolError("There is no layout `\(words)`. Call layouts_list.") }
        return Found(id: id, name: item.name, text: text, kind: item.address == nil ? .own : .added)
    }

    private static func name(_ args: AgentArguments, _ context: AgentToolContext) -> String {
        let words = ((try? args.string("layout")) ?? nil) ?? "?"
        return (try? find(words, context).name) ?? words
    }

    private static func list(_ context: AgentToolContext) -> JSONValue {
        let items = library.items.map { item in
            JSONValue.obj(["id": .str(item.id), "name": .str(item.name), "author": .text(item.author), "from": .text(item.address?.host()),
                           "in_use": library.chosen == item.id ? .bool(true) : nil, "has_draft": context.layoutDrafts[item.id] == nil ? nil : .bool(true),
                           "earlier_versions": library.versions(of: item.id).isEmpty ? nil : .num(library.versions(of: item.id).count)])
        }
        let drafts = context.layoutDrafts.keys.filter { id in !library.items.contains { $0.id == id } }.sorted()
        return .capped("layouts", [.obj(["id": .str("standard"), "in_use": library.chosen == nil ? .bool(true) : nil])] + items, limit: 30, extra: [
            "drafts": drafts.isEmpty ? nil : .list(drafts.map(JSONValue.str)),
            "not_showing_because": library.failure.map(JSONValue.str),
            "needs": (UserDefaults.standard.object(forKey: NewPlayerControls.key) as? Bool ?? NewPlayerControls.standard) ? nil : .str("Layouts only show with New Player Controls (Settings › Playback), which is off."),
        ])
    }

    private static func read(_ args: AgentArguments, _ context: AgentToolContext) throws -> JSONValue {
        let words = try args.requiredString("layout")
        let found = words == "guide" ? Found(id: "guide", name: "", text: PlayerLayoutLibrary.guide, kind: .standard) : try find(words, context)
        var fields: [String: JSONValue?] = ["layout": .str(found.id), "draft": found.kind == .draft ? .bool(true) : nil]
        if let find = try args.string("find") {
            let lines = AgentScriptText.search(find, in: found.text)
            fields["found"] = .num(lines.count); fields["lines"] = .list(lines.lines.map(JSONValue.str))
            return .obj(fields)
        }
        let excerpt = try AgentScriptText.excerpt(found.text, from: try args.int("start_line"), to: try args.int("end_line"))
        fields.merge(["first_line": .num(excerpt.first), "last_line": .num(excerpt.last), "total_lines": .num(excerpt.total),
                      "truncated": .bool(excerpt.truncated), "text": .str(excerpt.text)]) { _, new in new }
        return .obj(fields)
    }

    // MARK: Changing

    /// What a call would change: the layout it starts from, and the script it leaves.
    private static func change(_ args: AgentArguments, _ context: AgentToolContext) throws -> (from: Found?, text: String) {
        let from = try args.string("layout").map { try find($0, context) }
        let edits = try (args.values["edits"]?.array ?? []).map { item in
            guard let find = item.object?["find"]?.string, let replace = item.object?["replace"]?.string else { throw AgentToolError("Each edit needs `find` and `replace`.") }
            return AgentScriptText.Edit(find: find, replace: replace)
        }
        switch (try args.text("content"), edits.isEmpty) {
        case (let content?, true): return (from, content)
        case (nil, false):
            guard let from else { throw AgentToolError("Say which `layout` the edits are for; `standard` starts a copy of the app's own.") }
            return (from, try AgentScriptText.applying(edits, to: from.text))
        default: throw AgentToolError("Give either `edits` or `content`.")
        }
    }

    private static func summary(_ args: AgentArguments, _ context: AgentToolContext) -> (summary: String, detail: String?) {
        guard args.has("layout") else { return (L10n.text("Make a new player layout?"), nil) }
        guard let change = try? change(args, context), let from = change.from else { return (L10n.text("Change the player layout “%@”?", name(args, context)), nil) }
        return (L10n.text("Change the player layout “%@”?", from.name), AgentScriptText.unifiedDiff(old: from.text, new: change.text, name: from.name, maxLines: 60))
    }

    private static func edit(_ args: AgentArguments, _ context: AgentToolContext) async throws -> JSONValue {
        let (from, text) = try change(args, context), use = try args.bool("use") ?? true
        guard text.utf8.count <= PlayerLayoutScript.largest else { throw AgentToolError("The layout is larger than 256 KB.") }
        // The app's own and those added by address stay as they are.
        let id = switch from?.kind { case .own?, .draft?: from?.id ?? UUID().uuidString; default: UUID().uuidString }
        // Taken once the script works: what the trial finds wrong is told, not refused.
        do {
            let item = try await library.keep(text, as: id)
            context.layoutDrafts[id] = nil
            if use { library.choose(item.id) }
            Diagnostics.shared.record(.info, "agent", "layout_edit bytes=\(text.utf8.count)")
            var answer: [String: JSONValue?] = ["ok": .bool(true), "layout": .str(item.id), "name": .str(item.name), "in_use": .bool(library.chosen == item.id),
                                                "copy_of": from.flatMap { $0.kind == .standard || $0.kind == .added ? .str($0.name) : nil }]
            do { answer.merge(try await PlayerLayoutTrial.report(text)) { own, _ in own } }
            catch { answer["problems"] = .list([.str(error.localizedDescription)]) }
            return .obj(answer)
        } catch let error as PlayerLayoutError {
            context.layoutDrafts[id] = text
            return .obj(["ok": .bool(false), "layout": .str(id), "error": .str(error.localizedDescription),
                         "kept": .str("What you wrote is kept as a draft under this id. The player shows what it did before.")])
        }
    }

    private static func undo(_ args: AgentArguments, _ context: AgentToolContext) async throws -> JSONValue {
        let found = try find(args.requiredString("layout"), context)
        if found.kind == .draft { context.layoutDrafts[found.id] = nil; return list(context) }
        let versions = library.versions(of: found.id), steps = try args.int("steps", in: 1...10, default: 1)
        guard versions.indices.contains(steps - 1) else { throw AgentToolError("There are only \(versions.count) earlier versions.") }
        let item = try await checked { try await library.keep(versions[steps - 1], as: found.id) }
        return .obj(["ok": .bool(true), "layout": .str(item.id), "name": .str(item.name), "in_use": .bool(library.chosen == item.id)])
    }

    private static func checked<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() }
        catch let error as PlayerLayoutError { throw AgentToolError(error.localizedDescription) }
    }
}
#endif
