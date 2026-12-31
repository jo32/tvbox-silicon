import Foundation
import Testing

/// Apple TV lets an app write only to Caches, and the simulator hides that: AI models never downloaded there. Code that names
/// Application Support has to say near it what Apple TV uses, or use `URL.keptFiles`.
@Test func applicationSupportHasAnAppleTVAnswer() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    // Not on Apple TV at all: custom app icons, the downloaded voice, voice input.
    let elsewhere: Set = ["AppIcons.swift", "KokoroVoice.swift", "SpeechModel.swift"]
    var found: [String] = []
    for folder in ["App", "Sources/TVCore"] {
        let files = try #require(FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" && !elsewhere.contains(file.lastPathComponent) {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (at, line) in lines.enumerated() where line.contains("applicationSupportDirectory") {
                let near = lines[max(0, at - 8)..<min(lines.count, at + 4)]
                if !near.contains(where: { $0.contains("tvOS") || $0.contains("cachesDirectory") }) { found.append("\(file.lastPathComponent):\(at + 1)") }
            }
        }
    }
    #expect(found.isEmpty)
}
