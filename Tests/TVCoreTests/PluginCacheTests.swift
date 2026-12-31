import Foundation
import Testing
@testable import TVCore

struct PluginCacheTests {
    @Test func breakdownMeasuresNonEmptyPluginComponentsDescending() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("plugin-cache-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let appSupport = root.appendingPathComponent("AppSupport", isDirectory: true)
        let caches = root.appendingPathComponent("Caches", isDirectory: true)

        let javaDir = appSupport.appendingPathComponent("EmbeddedPlugins", isDirectory: true)
        let nodeDir = appSupport.appendingPathComponent("EmbeddedNode", isDirectory: true)
        let downloadsDir = caches.appendingPathComponent("PluginDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: javaDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nodeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        try Data(repeating: 1, count: 8192).write(to: javaDir.appendingPathComponent("a.bin"))
        try Data(repeating: 2, count: 32768).write(to: nodeDir.appendingPathComponent("b.bin"))
        try Data(repeating: 3, count: 4096).write(to: downloadsDir.appendingPathComponent("c.bin"))

        let items = PluginCache.breakdown(applicationSupport: appSupport, caches: caches)
        #expect(items.map(\.component) == [.nodeRuntime, .javaPlugins, .downloads])
        #expect(items.allSatisfy { $0.bytes > 0 })
    }
}
