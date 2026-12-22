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

@MainActor @Test func cloudComicLibrariesStayInTheirProfile() {
    let main = UUID().uuidString, other = UUID().uuidString
    let first = UserDefaults(suiteName: main)!, second = UserDefaults(suiteName: other)!
    defer { first.removePersistentDomain(forName: main); second.removePersistentDomain(forName: other) }
    CloudComicLibraries(defaults: first).toggle(drive: .uc, folder: "1", name: "Main")
    let switched = CloudComicLibraries(defaults: second)
    #expect(switched.libraries.isEmpty)
    switched.toggle(drive: .uc, folder: "1", name: "Other")
    #expect(CloudComicLibraries(defaults: first).libraries.map(\.name) == ["Main"])
    #expect(CloudComicLibraries(defaults: second).libraries.map(\.name) == ["Other"])
}
