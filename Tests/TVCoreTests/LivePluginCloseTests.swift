import Foundation
import Testing
@testable import TVCore

@Suite struct LivePluginCloseTests {
    /// A request the script asked for just before its plugin closed reached a session already invalidated: "Task created
    /// in a session that has been invalidated", an Objective-C exception no `catch` sees, ended the app.
    @Test func aRequestAfterClosingIsRefused() async throws {
        let folder = URL.temporaryDirectory.appending(path: "plugin-close-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(#"{"pluginId":"closing","entry":"index.js"}"#.utf8).write(to: folder.appending(path: "manifest.json"))
        try Data("globalThis.LiveParsePlugin = { apiVersion: 1 };".utf8).write(to: folder.appending(path: "index.js"))
        let plugin = try LoadedLivePlugin(id: "closing", folder: folder)
        plugin.close()
        await #expect(throws: CancellationError.self) {
            _ = try await plugin.asyncCall("http", [.object(["url": .string("http://127.0.0.1:9/")])])
        }
        await #expect(throws: CancellationError.self) {
            _ = try await plugin.asyncCall("wsOpen", [.object(["url": .string("wss://127.0.0.1:9/")])])
        }
    }
}
