import Foundation

/// Short handles for the ids tools give the model. `AgentToolKit.encodeID` used to hand out the parts themselves as
/// base64url JSON; a video's parts carry its source's own video id, often a whole address, so an id ran past 100
/// characters and the model copied it into every call that opens, plays or saves the title (and dozens of them into
/// one call). Now an id is the prefix and 10 hex digits of a digest of its parts, and this table remembers the parts.
///
/// The app keeps the table beside the conversation (`persist(in:)`, from `AgentConversationStore.standard`) so the ids
/// in a kept conversation still work after a restart; the oldest go once there are more than `limit`. Without a file
/// (tests) it lives in memory only.
public final class AgentIDTable: @unchecked Sendable {
    public static let shared = AgentIDTable()
    public static let limit = 4000

    private let lock = NSLock()
    private var parts: [String: [String]] = [:]
    /// Handles, oldest first, for trimming.
    private var order: [String] = []
    private var file: URL?
    private var saveScheduled = false

    public init() {}

    /// Keeps the table in `folder` from now on, after reading what an earlier launch kept there.
    public func persist(in folder: URL) {
        let file = folder.appendingPathComponent("ids.json")
        lock.lock()
        defer { lock.unlock() }
        guard self.file != file else { return }
        self.file = file
        guard let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        // What the file kept is older than anything made before this call.
        var keptIDs: [String] = []
        for entry in kept where parts[entry.id] == nil {
            parts[entry.id] = entry.parts
            keptIDs.append(entry.id)
        }
        order = keptIDs + order
        trim()
    }

    /// The handle for these parts: `prefix_` and 10 hex digits.
    public func handle(_ prefix: String, _ parts: [String]) -> String {
        let id = prefix + "_" + AgentToolKit.digest(prefix + "\u{1}" + parts.joined(separator: "\u{1}")).prefix(10)
        lock.lock()
        defer { lock.unlock() }
        if self.parts[id] == nil {
            self.parts[id] = parts
            order.append(id)
            trim()
            scheduleSave()
        }
        return id
    }

    public func parts(for id: String) -> [String]? {
        lock.lock()
        defer { lock.unlock() }
        return parts[id]
    }

    public func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        parts = [:]
        order = []
        scheduleSave()
    }

    private struct Entry: Codable { var id: String; var parts: [String] }

    private func trim() {
        guard order.count > Self.limit else { return }
        for id in order.prefix(order.count - Self.limit) { parts[id] = nil }
        order.removeFirst(order.count - Self.limit)
    }

    /// Writes a second later, so a search that makes thirty ids writes once.
    private func scheduleSave() {
        guard file != nil, !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [weak self] in self?.save() }
    }

    private func save() {
        lock.lock()
        saveScheduled = false
        let file = self.file
        let entries = order.compactMap { id in parts[id].map { Entry(id: id, parts: $0) } }
        lock.unlock()
        guard let file, let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
