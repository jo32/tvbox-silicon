import Foundation
import Testing
@testable import TVCore

@Test func drivePinsMixProvidersAndServersInPinOrder() throws {
    let suite = "CloudDrivePinsTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let server = CloudDrivePins.identity(for: .alist(AListServer(name: "Server", address: "https://example.invalid")))
    let tiles = ["quark", "uc", server]
    #expect(CloudDrivePins.load(defaults: defaults).isEmpty)
    #expect(CloudDrivePins.toggle(server, defaults: defaults) == [server])
    #expect(CloudDrivePins.arrange(tiles, pinned: CloudDrivePins.load(defaults: defaults), key: { $0 }) == [server, "quark", "uc"])
    #expect(CloudDrivePins.toggle("uc", defaults: defaults) == ["uc", server])
    #expect(CloudDrivePins.arrange(tiles, pinned: CloudDrivePins.load(defaults: defaults), key: { $0 }) == ["uc", server, "quark"])
    #expect(CloudDrivePins.toggle(server, defaults: defaults) == ["uc"])
    #expect(CloudDrivePins.arrange(tiles, pinned: CloudDrivePins.load(defaults: defaults), key: { $0 }) == ["uc", "quark", server])
}

@Test func drivePinsAreBoundedAndDoNotExposeUnknownDrives() throws {
    let suite = "CloudDrivePinsTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let servers = (0...CloudDrivePins.limit).map { _ in
        CloudDrivePins.identity(for: .alist(AListServer(name: "Server", address: "https://example.invalid")))
    }
    for server in servers { CloudDrivePins.toggle(server, defaults: defaults) }
    let saved = CloudDrivePins.load(defaults: defaults)
    #expect(saved.count == CloudDrivePins.limit)
    #expect(saved.first == servers.last && !saved.contains(servers[0]))
    #expect(CloudDrivePins.toggle("https://example.invalid/private", defaults: defaults) == saved)
    #expect(CloudDrivePins.arrange(["quark", "uc"], pinned: saved, key: { $0 }) == ["quark", "uc"])
    #expect(CloudDrivePins.arrange(["quark", "uc"], pinned: ["uc", "uc", "missing"], key: { $0 }) == ["uc", "quark"])
}

@Test func drivePinsUseOnlyTheSuppliedProfileDefaults() throws {
    let a = "CloudDrivePinsTests." + UUID().uuidString, b = "CloudDrivePinsTests." + UUID().uuidString
    let first = try #require(UserDefaults(suiteName: a)), second = try #require(UserDefaults(suiteName: b))
    defer { first.removePersistentDomain(forName: a); second.removePersistentDomain(forName: b) }
    CloudDrivePins.toggle("quark", defaults: first)
    #expect(CloudDrivePins.load(defaults: second).isEmpty)
    CloudDrivePins.toggle("uc", defaults: second)
    #expect(CloudDrivePins.load(defaults: first) == ["quark"])
    #expect(CloudDrivePins.load(defaults: second) == ["uc"])
}
