import AVFoundation
import Foundation
import Testing
@testable import TVCore

/// Music Enhance (#10307): the transform around the network, which songs it takes, and what the song cache does with copies.
@Suite(.serialized) @MainActor struct MusicEnhanceTests {
    typealias Model = MusicEnhanceModel

    @Test func onlyMP3sOfLowBitrateAreEnhanced() {
        func suits(_ codec: MusicCodec, _ bitrate: Int?, _ rate: Int? = 44_100) -> Bool {
            Model.suits(MusicAudioFormat(codec: codec, sampleRate: rate, bitrate: bitrate))
        }
        #expect(suits(.mp3, 128) && suits(.mp3, 64) && suits(.mp3, 128, nil))
        #expect(!suits(.mp3, 192) && !suits(.mp3, 320) && !suits(.mp3, nil) && !suits(.mp3, 128, 48_000))
        #expect(!suits(.aac, 96) && !suits(.flac, 128) && !suits(.opus, 64))
    }

    @Test func itWaitsForACoolChargedDeviceWithMemory() {
        typealias C = MusicEnhancer.Conditions
        let plenty = 2 << 30
        #expect(C.allows(lowPower: false, thermal: .fair, memory: plenty, pressure: false))
        #expect(!C.allows(lowPower: true, thermal: .nominal, memory: plenty, pressure: false))
        #expect(!C.allows(lowPower: false, thermal: .serious, memory: plenty, pressure: false))
        #expect(!C.allows(lowPower: false, thermal: .nominal, memory: 400 << 20, pressure: false))
        #expect(!C.allows(lowPower: false, thermal: .nominal, memory: plenty, pressure: true))
    }

    /// A network that changes nothing gives the song back, sample for sample and as long, whatever pieces it comes in.
    @Test(arguments: [1, 441, 44_100, 100_003])
    func anUntouchedSongComesBackTheSame(count: Int) {
        let song = (0..<2).map { channel in (0..<count).map { i in sin(Float(i) * (0.05 + 0.31 * Float(channel))) * 0.5 } }
        var stream = Model.SpectralStream(cutoff: 16_500), out: [[Float]] = [[], []], at = 0
        while true {
            let part = song.map { Array($0[at..<min(count, at + 41_013)]) }
            at = min(count, at + 41_013)
            let made = stream.push(part, last: part[0].isEmpty) { $0 }
            for channel in 0..<2 { out[channel] += made[channel] }
            if part[0].isEmpty { break }
        }
        #expect(out[0].count == count && out[1].count == count)
        for channel in 0..<2 {
            #expect(zip(out[channel], song[channel]).allSatisfy { abs($0 - $1) < 0.001 })
        }
    }

    // MARK: The song cache

    private func makeCache(_ songs: [String: (kbps: Int, used: TimeInterval)]) throws -> (MusicSongCache, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "enhance-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var entries: [String: MusicSongCache.Entry] = [:]
        for (id, song) in songs {
            try Data(count: 1000).write(to: root.appending(path: id + ".mp3"))
            let probe = MusicProbeResult(format: MusicAudioFormat(codec: .mp3, sampleRate: 44_100, bitrate: song.kbps), duration: 200, evidence: [.header])
            entries[track(id).id] = MusicSongCache.Entry(file: id + ".mp3", candidate: MusicCandidate(platform: .qq, songID: id, provider: .lx), probe: probe, size: 1000,
                                          used: Date(timeIntervalSince1970: song.used))
        }
        try JSONEncoder().encode(entries).write(to: root.appending(path: "songs.json"))
        let cache = MusicSongCache(root: root, defaults: UserDefaults(suiteName: "enhance-\(UUID().uuidString)")!)
        cache.usesEnhanced = { true }
        return (cache, root)
    }

    private func track(_ id: String) -> TVCore.MusicTrack { TVCore.MusicTrack(platform: .qq, songID: id, title: id, artists: ["Test"], duration: 200) }

    @Test func aCopyPlaysInsteadAndLeavesWithItsSong() throws {
        let (cache, root) = try makeCache(["old": (128, 1), "new": (96, 2), "fine": (320, 3)])
        defer { try? FileManager.default.removeItem(at: root) }
        // The one played last first; never the 320 kbps one.
        let next = try #require(cache.nextToEnhance(excluding: []))
        #expect(next.id == track("new").id && next.bitrate == 96)
        #expect(cache.nextToEnhance(excluding: [next.id])?.id == track("old").id)
        try Data(count: 2500).write(to: next.target)
        cache.enhanced(next)
        #expect(cache.enhancement == (1, 2) && cache.size == 5500)
        let played = try #require(cache.selection(for: track("new"), preference: .high))
        #expect(played.isEnhanced && played.probe.format.bitrate == 96)
        // Switched off: the song itself again, untouched.
        cache.usesEnhanced = { false }
        #expect(cache.selection(for: track("new"), preference: .high)?.stream.url.lastPathComponent == "new.mp3")
        cache.removeEnhanced()
        #expect(!FileManager.default.fileExists(atPath: next.target.path) && cache.size == 3000 && cache.count == 3)
        // The song goes, by a switch of channel: so does its copy.
        try Data(count: 2500).write(to: next.target)
        cache.enhanced(next)
        cache.replace(track("new"), with: MusicCandidate(platform: .qq, songID: "other", provider: .lx))
        #expect(!FileManager.default.fileExists(atPath: next.target.path) && !FileManager.default.fileExists(atPath: next.file.path))
        // A copy finished after its song left isn't kept.
        try Data(count: 2500).write(to: next.target)
        cache.enhanced(next)
        #expect(!FileManager.default.fileExists(atPath: next.target.path))
    }

    @Test func aCopyNeverPushesASongOut() throws {
        let (cache, root) = try makeCache(["a": (128, 1)])
        defer { try? FileManager.default.removeItem(at: root) }
        cache.megabytes = 0
        #expect(cache.nextToEnhance(excluding: []) == nil)
    }

    // MARK: The real network, by hand

    /// `MUSIC_ENHANCE_MODEL=<compiled .mlmodelc> MUSIC_ENHANCE_SONGS=<folder of name-kbps.mp3>`: writes each song's copy as
    /// name-kbps-app.m4a beside it, for Docs/music-enhance.md's measurements.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MUSIC_ENHANCE_MODEL"] != nil))
    func theRealNetwork() async throws {
        let environment = ProcessInfo.processInfo.environment
        let model = URL(fileURLWithPath: environment["MUSIC_ENHANCE_MODEL"]!), folder = URL(fileURLWithPath: environment["MUSIC_ENHANCE_SONGS"]!)
        for song in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter({ $0.pathExtension == "mp3" }).sorted(by: { $0.path < $1.path }) {
            let name = song.deletingPathExtension().lastPathComponent
            let started = Date(), target = folder.appending(path: name + "-app.m4a")
            try await Model.shared.enhance(song, bitrate: Int(name.split(separator: "-").last ?? "") ?? 128, to: target, model: model) { true }
            let made = try AVAudioFile(forReading: target), original = try AVAudioFile(forReading: song)
            print("ENHANCED", name, String(format: "%.1f s for %.1f s of sound", Date().timeIntervalSince(started), Double(original.length) / 44_100), "length", made.length - original.length)
            #expect(abs(made.length - original.length) < 3000)
        }
    }
}
