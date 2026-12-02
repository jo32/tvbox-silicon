import AVFoundation
import Foundation
import Testing
@testable import TVCore

/// Converted sound stays with the picture where the source's sound has a hole: frames the decoder drops (damaged
/// TrueHD access units) used to pull everything after them early, up to 200 ms ahead of the picture (#3736, #3751).
extension RemuxTests {
    @Test(.enabled(if: RemuxTests.ffmpeg != nil, "needs the ffmpeg command-line tool"))
    func soundAfterAHoleKeepsItsTime() async throws {
        // 5.1 PCM in Matroska (converted to AAC), a click at 0.5, 1.5, 2.5 and 3.5 s, and its packets from 1.0 to
        // 1.1 s gone: the hole a decoder leaves. AVAssetWriter can't write one, so the ffmpeg tool makes the file.
        let movie = FileManager.default.temporaryDirectory.appending(path: "hole-\(UUID().uuidString).mkv")
        defer { try? FileManager.default.removeItem(at: movie) }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: try #require(Self.ffmpeg))
        tool.arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "testsrc=size=320x180:rate=10:duration=4", "-f", "lavfi", "-i",
                          "aevalsrc='if(gte(mod(t,1),0.5)*lt(mod(t,1),0.52),0.5*sin(2*PI*1000*t),0)|0|0|0|0|0':s=48000:d=4:n=1200",
                          "-c:v", "libx264", "-c:a", "pcm_s16le", "-bsf:a", "noise=drop='between(pts,48000,52799)'", movie.path]
        try tool.run()
        tool.waitUntilExit()
        try #require(tool.terminationStatus == 0)
        let url = try await Remux.open(try Remux.fileSource(movie))
        defer { Remux.stop(url) }
        let clicks = try await Self.clicks(of: url)
        try #require(clicks.count == 4, "\(clicks)")
        // A second apart, as in the file; the ones after the hole used to come 100 ms early.
        for (index, time) in clicks.enumerated() {
            #expect(abs(time - clicks[0] - Double(index)) < 0.015, "click \(index) at \(time) s: \(clicks)")
        }
    }

    static let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }

    /// The converted sound's rendition as one MP4 file: its init segment, then every segment.
    static func soundFile(_ master: URL) async throws -> URL {
        let folder = master.deletingLastPathComponent()
        let text = String(decoding: try await URLSession.shared.data(from: master).0, as: UTF8.self)
        let line = try #require(text.split(separator: "\n").first { $0.contains("TYPE=AUDIO") })
        let name = try #require(line.split(separator: "URI=\"").last?.split(separator: "\"").first)
        let playlist = String(decoding: try await URLSession.shared.data(from: folder.appending(path: String(name))).0, as: UTF8.self)
        var data = Data()
        for line in playlist.split(separator: "\n") {
            let part: Substring
            if line.hasPrefix("#EXT-X-MAP:URI=\"") { part = line.dropFirst(16).dropLast() } else if !line.hasPrefix("#") { part = line } else { continue }
            data += try await URLSession.shared.data(from: folder.appending(path: String(part))).0
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "sound-\(UUID().uuidString).mp4")
        try data.write(to: file)
        return file
    }

    /// When each click in the converted sound begins, by the sound's own clock.
    static func clicks(of master: URL) async throws -> [Double] {
        let file = try await soundFile(master)
        defer { try? FileManager.default.removeItem(at: file) }
        let asset = AVURLAsset(url: file)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        reader.add(output)
        reader.startReading()
        var clicks: [Double] = [], quietSince = -1.0
        while let buffer = output.copyNextSampleBuffer() {
            guard let format = CMSampleBufferGetFormatDescription(buffer),
                  let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let channels = Int(description.mChannelsPerFrame), rate = description.mSampleRate
            let start = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            var length = 0, pointer: UnsafeMutablePointer<CChar>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer)
            guard let pointer else { continue }
            let samples = UnsafeBufferPointer(start: UnsafeRawPointer(pointer).assumingMemoryBound(to: Float.self), count: length / 4)
            for frame in 0..<(samples.count / channels) {
                let time = start + Double(frame) / rate
                let loud = (0..<channels).contains { abs(samples[frame * channels + $0]) > 0.1 }
                if loud, quietSince >= 0, time - quietSince > 0.3 { clicks.append(time) }
                if loud { quietSince = -1 } else if quietSince < 0 { quietSince = time }
            }
        }
        return clicks
    }
}
