import Foundation
import Testing
@testable import TVCore

/// A file with more tracks than a player's menu usually sees still opens, and its late subtitles have their lines (#9595).
extension RemuxTests {
    @Test(.enabled(if: RemuxTests.ffmpeg != nil, "needs the ffmpeg command-line tool"))
    func aFileWithSeventySubtitlesPlaysAndKeepsTheLateOnes() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "many-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var inputs = ["-f", "lavfi", "-i", "testsrc=size=320x180:rate=10:duration=4", "-f", "lavfi", "-i", "sine=duration=4"], maps = ["-map", "0:v"]
        for _ in 0..<8 { maps += ["-map", "1:a"] }
        for number in 0..<70 {
            let file = folder.appending(path: "\(number).srt")
            try Data("1\n00:00:00,500 --> 00:00:02,000\nline \(number)\n".utf8).write(to: file)
            inputs += ["-i", file.path]; maps += ["-map", "\(number + 2):s"]
        }
        let movie = folder.appending(path: "many.mkv"), tool = Process()
        tool.executableURL = URL(fileURLWithPath: try #require(Self.ffmpeg))
        tool.arguments = ["-v", "error", "-y"] + inputs + maps + ["-c:v", "libx264", "-c:a", "aac", "-c:s", "srt", movie.path]
        try tool.run()
        tool.waitUntilExit()
        try #require(tool.terminationStatus == 0)
        let url = try await Remux.open(try Remux.fileSource(movie))
        defer { Remux.stop(url) }
        let master = String(decoding: try await URLSession.shared.data(from: url).0, as: UTF8.self)
        #expect(master.components(separatedBy: "TYPE=SUBTITLES").count - 1 == RemuxPlan.subtitleLimit)
        // After the picture and eight sounds, the subtitles start at track 9.
        for number in [0, 18, 63] {
            let cues = String(decoding: try await URLSession.shared.data(from: url.deletingLastPathComponent().appending(path: "\(number + 9)-0.vtt")).0, as: UTF8.self)
            #expect(cues.contains("line \(number)\n"), "\(cues)")
        }
    }
}
