import Foundation
import Observation

/// A folder of a drive in Cloud Files kept as a comic library: it shows in the Manga section, its subfolders and
/// comic archives are the comics, and each comic's cover is its first page. The folder is named by drive key and
/// folder id, as pins are, so the same folder of another drive stays its own.
public struct CloudComicLibrary: Codable, Hashable, Identifiable, Sendable {
    public var drive: String
    public var folder: String
    public var name: String
    public var id: String { drive + "|" + folder }

    public init(drive: String, folder: String, name: String) {
        self.drive = drive; self.folder = folder; self.name = name
    }
}

@MainActor @Observable public final class CloudComicLibraries {
    public static let shared = CloudComicLibraries()
    public private(set) var libraries: [CloudComicLibrary]
    private let defaults: UserDefaults
    private static let key = "cloudComicLibraries.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        libraries = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([CloudComicLibrary].self, from: $0) } ?? []
    }

    public func contains(drive: CloudFilesDrive, folder: String) -> Bool {
        libraries.contains { $0.drive == drive.key && $0.folder == folder }
    }

    /// Keeps the folder as a library, or takes it off the shelf when it already is one. Adding a folder that is
    /// already kept under another name renames it instead of keeping it twice.
    public func toggle(drive: CloudFilesDrive, folder: String, name: String) {
        if let index = libraries.firstIndex(where: { $0.drive == drive.key && $0.folder == folder }) {
            libraries.remove(at: index)
        } else {
            libraries.append(CloudComicLibrary(drive: drive.key, folder: folder, name: name))
        }
        save()
    }

    public func remove(_ library: CloudComicLibrary) {
        libraries.removeAll { $0.id == library.id }
        save()
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(libraries), forKey: Self.key)
    }
}
