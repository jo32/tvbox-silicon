import Foundation

/// Taking another layout into a project: some of its pages (merge), or all of it in place of what was there (override).
extension LayoutProject {
    /// This one as a folder that carries a name: a player layout of one file becomes a project of one page.
    func named(_ name: String, author: String, version: String = "1") throws -> LayoutProject {
        var files = files, manifest = Self.object(files[Self.manifest])
        if !isFolder { manifest["pages"] = .object(["player": .string("player.js")]) }
        manifest["name"] = .string(name); manifest["author"] = .string(author); manifest["version"] = .string(version)
        files[Self.manifest] = try Self.text(manifest)
        return try LayoutProject(files: files, assets: assets)
    }

    /// This project with the `chosen` pages of `other` in place of its own. What they are made of goes into a folder of its own, so
    /// that a file both have, `shared/look.js`, stays what each of them wrote.
    func merging(_ other: LayoutProject, pages chosen: Set<Page>, folder name: String) throws -> LayoutProject {
        let taken = chosen.intersection(other.pages.keys)
        guard isFolder, !taken.isEmpty else { return self }
        var files = files, assets = assets, manifest = Self.object(files[Self.manifest])
        // What only the replaced pages were made of goes with them: otherwise merging again and again fills the project up.
        for file in reached(from: taken).subtracting(reached(from: Set(pages.keys).subtracting(taken))) { files[file] = nil }

        let plain = String(name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }.prefix(30)).split(separator: "-").joined(separator: "-")
        let wanted = plain.isEmpty ? "layout" : plain, there = Array(files.keys) + Array(assets.keys)
        func free(_ folder: String) -> Bool { !there.contains { $0.lowercased().hasPrefix(folder + "/") } }
        let folder = free(wanted) ? wanted : (2...).lazy.map { "\(wanted)-\($0)" }.first(where: free)!

        // Pictures are named from the top of the project, so they stay where they are unless another picture is there.
        var moved: [String: String] = [:]
        for (path, data) in other.assets where assets[path] != data {
            if assets[path] == nil { assets[path] = data } else { moved[path] = folder + "/" + path; assets[folder + "/" + path] = data }
        }
        for file in other.reached(from: taken) {
            var text = other.files[file] ?? ""
            for (old, new) in moved { for start in ["\"", "'", "`", "\"./", "'./", "`./"] { text = text.replacingOccurrences(of: start + old, with: start + new) } }
            files[folder + "/" + file] = text
        }

        var all = manifest["pages"]?.object ?? [:]
        let theirs = Self.object(other.files[Self.manifest])["pages"]?.object ?? ["player": .string("player.js")]
        for page in taken {
            guard let entry = theirs[page.rawValue] else { continue }
            if let file = entry.string { all[page.rawValue] = .string(folder + "/" + file) }
            else if var fields = entry.object {
                for key in ["file", "scene"] { if let file = fields[key]?.string { fields[key] = .string(folder + "/" + file) } }
                all[page.rawValue] = .object(fields)
            }
        }
        manifest["pages"] = .object(all)
        files[Self.manifest] = try Self.text(manifest)
        return try LayoutProject(files: files, assets: assets)
    }

    /// The files these pages are made of: their own, and what those import.
    private func reached(from pages: Set<Page>) -> Set<String> {
        var found: Set<String> = [], next = pages.compactMap { self.pages[$0] }.flatMap { [$0.file, $0.scene].compactMap(\.self) }
        while let file = next.popLast() {
            guard let text = files[file], found.insert(file).inserted else { continue }
            for match in text.matches(of: /(?:from|import)\s*\(?\s*["'](\.[^"'\n]+)["']/) {
                var parts = file.split(separator: "/").dropLast()
                for part in match.1.split(separator: "/") where part != "." { if part == ".." { _ = parts.popLast() } else { parts.append(part) } }
                next.append(parts.joined(separator: "/"))
            }
        }
        return found
    }
    private static func object(_ text: String?) -> [String: JSONValue] { text.flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }?.object ?? [:] }
    private static func text(_ object: [String: JSONValue]) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(JSONValue.object(object)), as: UTF8.self)
    }
}

extension PlayerLayoutLibrary {
    public enum Taking: Equatable, Sendable { case merge(Set<LayoutProject.Page>), override }

    /// Another of the viewer's own layouts that is the same. It isn't put in use.
    @discardableResult public func duplicate(_ id: String) async throws -> Item {
        guard let item = items.first(where: { $0.id == id }), let project = project(of: id) else { throw PlayerLayoutError.unreadable }
        return try await keep(project, copying: item)
    }
    /// Takes `other` into the viewer's own layout `id`, or into a duplicate of it that leaves it alone. Nothing changes when the
    /// result doesn't work.
    @discardableResult public func take(_ other: LayoutProject, named name: String, from origin: String?, into id: String, _ way: Taking, duplicate: Bool) async throws -> Item {
        guard let item = items.first(where: { $0.id == id }), item.isOwn, let project = project(of: id) else { throw PlayerLayoutError.unreadable }
        let made: LayoutProject, source: String?
        switch way {
        case .merge(let pages):
            let base = project.isFolder ? project : try project.named(item.name, author: item.author)
            made = try base.merging(other, pages: pages, folder: name); source = item.copyOf ?? origin
        case .override: made = try other.named(item.name, author: item.author, version: item.version); source = origin ?? item.copyOf
        }
        return duplicate ? try await keep(made, copying: item, from: source) : try await keep(made, as: id, named: item.name, from: source)
    }
    /// Puts one of the viewer's own back as it was before a change, its pictures too.
    public func restore(_ item: Item, _ project: LayoutProject) async throws {
        try await keep(project, as: item.id, named: item.name)
        put(item)
    }
    private func keep(_ project: LayoutProject, copying item: Item, from origin: String? = nil) async throws -> Item {
        let copy = try await keep(project, named: item.name, from: origin ?? item.copyOf)
        // Called by a name of the viewer's own: the copy by that name too, told apart as the others are.
        if let own = item.note {
            let taken = Set(items.map(\.displayName))
            note(copy.id, (2...).lazy.map { "\(own) \($0)" }.first { !taken.contains($0) } ?? own)
        }
        return items.first { $0.id == copy.id } ?? copy
    }
}
