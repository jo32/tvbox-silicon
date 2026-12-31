import Foundation

extension Profiles {
    /// The subscription addresses every profile other than `profile` lists.
    public func subscriptionAddresses(besides profile: Profile) -> [String] {
        all.filter { $0.id != profile.id }.flatMap { subscriptionAddresses(of: $0) }
    }
}

extension ImportedFiles {
    /// The names of the stored copies behind the imported ones among `addresses`, lowercased.
    public static func storedNames(of addresses: [String]) -> Set<String> {
        Set(addresses.filter(isImported).compactMap { URL(string: $0)?.lastPathComponent.lowercased() })
    }

    /// The name a picked file goes by instead of its own; `asks` when it still clashes with this profile's copy.
    public struct Settled: Equatable, Sendable {
        var name: String
        var asks = false
    }

    /// Every profile keeps its imported files in one folder, so a file added in another profile looked already added
    /// here (#11015). For each picked file whose name only another profile uses, this decides the name to store it
    /// under without asking: the same copy when the content is the same, else a free name, which leaves the other
    /// profile's copy as it is. A name this profile uses itself is left to the usual question.
    /// `own` and `others` are lowercased names; `same` tells whether a picked file holds what a stored copy holds.
    static func settledNames(for names: [String], existing: Set<String>, own: Set<String>, others: Set<String>,
                             same: (Int, String) -> Bool) -> [Int: Settled] {
        let elsewhere = others.subtracting(own)
        guard !elsewhere.isEmpty else { return [:] }
        let stored = Dictionary(existing.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let hasSubscription = names.contains { !isScript(name: $0) }
        var taken = Set(stored.keys).union(names.compactMap { storedName(for: $0)?.lowercased() })
        var seen = Set<String>(), settled: [Int: Settled] = [:], supporting: [(index: Int, name: String)] = []
        for (index, raw) in names.enumerated() {
            guard let name = storedName(for: raw), seen.insert(name.lowercased()).inserted,
                  let copy = stored[name.lowercased()], !own.contains(name.lowercased()) else { continue }
            if hasSubscription && isScript(name: name) {
                supporting.append((index, copy))
                continue
            }
            guard elsewhere.contains(name.lowercased()) else { continue }
            let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
            var candidate = copy, number = 2
            while true {
                let key = candidate.lowercased()
                if let found = stored[key] {
                    // Imported here before under this name: the usual question, about that copy.
                    if own.contains(key) { settled[index] = Settled(name: found, asks: true); break }
                    if elsewhere.contains(key), same(index, found) { settled[index] = Settled(name: found); break }
                } else if !taken.contains(key) {
                    taken.insert(key)
                    settled[index] = Settled(name: candidate)
                    break
                }
                candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
                number += 1
            }
        }
        // A script beside a subscription keeps its name, so only an identical copy can be shared without asking.
        for (index, copy) in supporting where elsewhere.contains(copy.lowercased()) || !settled.isEmpty {
            if same(index, copy) { settled[index] = Settled(name: copy) }
        }
        return settled
    }

    /// `settledNames` for picked files and the copies stored on this device.
    static func settledNames(for files: [URL], existing: Set<String>, own: [String], others: [String]) -> [Int: Settled] {
        settledNames(for: files.map(\.lastPathComponent), existing: existing, own: storedNames(of: own), others: storedNames(of: others)) { index, name in
            guard let copy = file(named: name) else { return false }
            let scoped = files[index].startAccessingSecurityScopedResource()
            defer { if scoped { files[index].stopAccessingSecurityScopedResource() } }
            guard let picked = try? contents(of: files[index], as: name).data else { return false }
            return (try? Data(contentsOf: copy)) == picked
        }
    }
}
