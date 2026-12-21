import Foundation
import Testing
@testable import TVCore

/// A drive folder kept as a comic library stays kept across launches, is told apart from the same folder of
/// another drive, and toggling it again takes it off.
@MainActor @Test func cloudComicLibrariesKeepAndToggle() {
    let defaults = UserDefaults(suiteName: "cloud-comic-libraries-tests")!
    defaults.removePersistentDomain(forName: "cloud-comic-libraries-tests")
    let libraries = CloudComicLibraries(defaults: defaults)
    #expect(libraries.libraries.isEmpty)

    libraries.toggle(drive: .quark, folder: "folder-1", name: "Manga")
    libraries.toggle(drive: .uc, folder: "folder-1", name: "Manga")
    #expect(libraries.libraries.count == 2)
    #expect(libraries.contains(drive: .quark, folder: "folder-1"))

    let kept = CloudComicLibraries(defaults: defaults)
    #expect(kept.libraries.map(\.name) == ["Manga", "Manga"])

    kept.toggle(drive: .quark, folder: "folder-1", name: "Manga")
    #expect(kept.libraries.map(\.drive) == ["uc"])
    kept.remove(kept.libraries[0])
    #expect(kept.libraries.isEmpty)
}
