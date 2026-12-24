import Foundation
import Testing
@testable import TVCore

/// Clearing prepared plugins takes everything a plugin update left behind, never a sign-in, and nothing a runtime has
/// open until the app opens again.
@Test func preparedPluginsClearNowOrAtTheNextLaunch() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let suite = "prepared-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { try? FileManager.default.removeItem(at: home); defaults.removePersistentDomain(forName: suite) }
    let source = String(repeating: "a", count: 64), old = String(repeating: "b", count: 64), new = String(repeating: "c", count: 64)
    let extra = String(repeating: "d", count: 64), bundle = String(repeating: "e", count: 64)
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: home.appendingPathComponent(path).path) }
    func versioned(_ digest: String) -> [String] {
        ["EmbeddedPlugins/Jars/\(digest).jar", "EmbeddedPlugins/Converted/\(digest).7-lazy1/A.jar",
         "EmbeddedPlugins/Runtimes/\(digest)/guards/x.so", "EmbeddedPlugins/\(source)-\(digest)/session-1/guest/lib"]
    }
    let secondary = "EmbeddedPlugins/Converted/\(extra).7.jar", node = "EmbeddedNode/Bundles/\(bundle)-\(old).js"
    // A Python source's script and session folder, named by the script's digest; its profile stays.
    func python(_ digest: String) -> [String] {
        ["EmbeddedPython/Scripts/\(digest).py", "EmbeddedPython/Sessions/\(source)-\(digest)/cache.db"]
    }
    let kept = ["EmbeddedPlugins/\(source)/profile/files/mybd_cookie", "EmbeddedPlugins/Runtimes/\(old)/profile/p.xml",
                "EmbeddedNode/Profiles/\(bundle)/db.json", "EmbeddedPython/Profiles/\(source)/cookie"]
    for path in versioned(old) + versioned(new) + python(old) + python(new) + [secondary, node] + kept {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 5000).write(to: file)
    }

    let run = PreparedPlugins(homes: [home], defaults: defaults)
    run.launch()
    #expect(exists(versioned(old)[0]))
    #expect(run.sessionLeftovers().count == 2)
    let before = run.bytes()
    // Single files (archives, bundles) count as well as folders: everything but the profiles.
    let profiles = kept.map { home.appendingPathComponent($0).deletingLastPathComponent() }.reduce(0) { $0 + PluginCache.allocatedBytes(in: $1) }
    #expect(before == PluginCache.allocatedBytes(in: home) - profiles)
    // A file a source wrote beside its script, which may be its sign-in.
    let beside = "EmbeddedPython/Scripts/token.json"
    try Data("{}".utf8).write(to: home.appendingPathComponent(beside))
    #expect(run.bytes() == before)
    run.use(new)
    run.clear()
    for path in versioned(old) + python(old) + [node] { #expect(!exists(path), "\(path)") }
    #expect(!exists("EmbeddedPlugins/\(source)-\(old)"))
    for path in versioned(new) + python(new) + [secondary, beside] + kept { #expect(exists(path), "\(path)") }
    #expect(run.isPending)
    #expect(run.bytes() > 0 && run.bytes() < before)

    // The app opens again: the first plugin request finds the old files already gone, and its own new ones stay.
    let next = PreparedPlugins(homes: [home], defaults: defaults)
    next.use(new)
    for path in versioned(new) + python(new) + [secondary] { #expect(!exists(path), "\(path)") }
    for path in kept + [beside] { #expect(exists(path), "\(path)") }
    #expect(!next.isPending)
    let jar = home.appendingPathComponent(versioned(new)[0])
    try Data([1]).write(to: jar)
    next.launch()
    #expect(exists(versioned(new)[0]))
    #expect(!exists("EmbeddedPlugins/Cleared"))
}

/// Clearing profiles is its own choice: it waits for the next launch, then every profile goes and nothing else does.
@Test func pluginProfilesClearAtTheNextLaunch() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let suite = "profiles-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { try? FileManager.default.removeItem(at: home); defaults.removePersistentDomain(forName: suite) }
    let profiles = ["EmbeddedPlugins/source/profile/cookie", "EmbeddedPlugins/Runtimes/digest/profile/p.xml",
                    "EmbeddedNode/Profiles/bundle/db.json", "EmbeddedPython/Profiles/spider/db.json",
                    "EmbeddedPython/Scripts/token.json"]
    let kept = ["EmbeddedPython/Scripts/" + String(repeating: "a", count: 64) + ".py", "MusicExtensions/song.js", "EmbeddedPlugins/Jars/digest.jar"]
    for path in profiles + kept {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 5000).write(to: file)
    }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: home.appendingPathComponent(path).path) }

    let run = PreparedPlugins(homes: [home], defaults: defaults)
    run.launch()
    #expect(run.profileBytes() > 0)
    run.clearProfiles()
    run.keepProfiles()
    PreparedPlugins(homes: [home], defaults: defaults).launch()
    for path in profiles + kept { #expect(exists(path), "\(path)") }
    run.clearProfiles()
    #expect(run.profilesPending)
    for path in profiles + kept { #expect(exists(path), "\(path)") }

    let next = PreparedPlugins(homes: [home], defaults: defaults)
    next.launch()
    for path in profiles { #expect(!exists(path), "\(path)") }
    for path in kept { #expect(exists(path), "\(path)") }
    #expect(!next.profilesPending)
    #expect(next.profileBytes() == 0)
}
