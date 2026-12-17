#if DEBUG
import CoreGraphics
import Foundation
import ImageIO
import TVCore
import UniformTypeIdentifiers

/// `-qaMusicDemo <n>` plays a queue of n made-up songs at launch: generated covers and 90 seconds of silence each, all
/// on this device. For screenshots and tests of Now Playing and its styles, with no search, no catalog and no network
/// in the way (a real search took long enough to spoil the timing of a run). Add `-qaMusicPresent 1` to open Now Playing.
@MainActor enum MusicQADemo {
    static var count: Int { min(60, max(0, UserDefaults.standard.integer(forKey: "qaMusicDemo"))) }
    private static let prefix = "qademo"
    /// `-qaMusicDemoSeconds <n>`: each song's length, for a `-qaMusicDemoURL` song.
    private static var seconds: Int { UserDefaults.standard.integer(forKey: "qaMusicDemoSeconds") > 0 ? UserDefaults.standard.integer(forKey: "qaMusicDemoSeconds") : 90 }
    /// `-qaMusicDemoURL <url>`: the demo songs play this FLAC stream (a local server's), as a catalog's lossless channel
    /// does: for where seeks land in it (#6416). `-qaMusicDemoAt <s>` starts there, as Continue Playing does, and
    /// `-qaMusicDemoSeeks "<s>,<s>…"` seeks to each in turn, 8 s apart. Play them silently (`-qaMute 1`).
    private static var streamURL: URL? { UserDefaults.standard.string(forKey: "qaMusicDemoURL").flatMap(URL.init(string:)) }
    private static let titles = ["Hush Room", "Blue Hour", "Still Water", "Glass Tide", "Soft Focus", "Night Line", "Red Drift",
                                 "Paper Moon", "Low Sun", "Salt Air", "Neon Rain", "Slow Bloom"]
    private static let artists = ["Demo Band", "The Test Tones", "QA Quartet", "Silent Hours"]
    /// Two colours and a shape for each cover.
    private static let palettes: [(UInt32, UInt32)] = [(0x1B2A6B, 0x6FA8FF), (0xF2C7A5, 0xD9432B), (0x0E3B33, 0x7FD1B9),
                                                      (0x2B0F3A, 0xE05FA3), (0xF5E6C8, 0x3C6E71), (0x111111, 0xF2B134),
                                                      (0x5B1A18, 0xF28C6A), (0xDDE3EA, 0x2F4B7C), (0x223322, 0xC9E265)]

    /// `-qaMusicDemoList <n>` opens a playlist page of n demo songs from the Music page, as a long chart is: for
    /// scrolling a long list under the mini player. The first songs are the ones `-qaMusicDemo` plays.
    static var list: MusicCollection? {
        let count = listCount
        guard count > 0 else { return nil }
        return MusicCollection(kind: .playlist, platform: .qq, collectionID: prefix + "list", title: "QA Demo Chart", trackCount: count)
    }

    private static var listCount: Int { min(300, max(0, UserDefaults.standard.integer(forKey: "qaMusicDemoList"))) }

    /// The demo list's songs, in place of asking a catalog for them (MusicCollectionView.load).
    static func tracks(of collection: MusicCollection) -> [MusicTrack]? {
        collection.collectionID == prefix + "list" ? (0..<listCount).map(track) : nil
    }

    /// Plays the queue, once, after QALaunch's other steps.
    static func start(_ store: Store) {
        #if os(iOS)
        QAFrameGaps.start()
        #endif
        seedLibrary(store)
        // `-qaPlaylistPrompt 1` asks for a new playlist's name, as New Playlist… does (#3551).
        if UserDefaults.standard.bool(forKey: "qaPlaylistPrompt") { store.playlistPrompt = MusicPlaylistPrompt(.create([], moveFrom: nil)) }
        let count = count
        guard count > 0 else { return }
        prepare(count)
        let tracks = (0..<count).map(track)
        let at = UserDefaults.standard.double(forKey: "qaMusicDemoAt")
        store.music.play(MusicQueue(tracks: tracks), at: at > 0 ? at : nil)
        let seeks = (UserDefaults.standard.string(forKey: "qaMusicDemoSeeks") ?? "").split(separator: ",").compactMap { Double($0) }
        guard !seeks.isEmpty else { return }
        Task { @MainActor in
            for target in seeks {
                try? await Task.sleep(for: .seconds(8))
                Diagnostics.shared.record(.info, "music", String(format: "qa seek to %.1fs", target))
                store.music.seek(to: target)
            }
        }
    }

    /// `-qaMusicLibrary <n>` likes n demo songs, makes two playlists of them and likes three artists, once per QA home:
    /// Liked Songs' order and artist filter, Select and Liked Artists then have something to show without a search.
    private static func seedLibrary(_ store: Store) {
        let count = min(40, max(0, UserDefaults.standard.integer(forKey: "qaMusicLibrary")))
        guard count > 0, !store.favorites.musicTracks.contains(where: { $0.ids[.qq]?.hasPrefix(prefix) == true }) else { return }
        prepare(count)
        let tracks = (0..<count).map(track)
        store.favorites.like(tracks.reversed())
        store.playlists.create(name: "Road Trip", fallback: "Road Trip", tracks: Array(tracks.prefix(6)))
        store.playlists.create(name: "Late Night", fallback: "Late Night", tracks: Array(tracks.suffix(4)))
        for name in artists.prefix(3).reversed() { store.favorites.toggle(artist: MusicLikedArtist(name: name)) }
    }

    /// `-qaMusicDemoArtist <name>`: every demo song's artist entry, as a catalog names it ("A&B" for a duet, #7269).
    private static var artistOverride: String? { UserDefaults.standard.string(forKey: "qaMusicDemoArtist") }

    private static func track(_ index: Int) -> MusicTrack {
        MusicTrack(platform: .qq, songID: prefix + String(index), title: titles[index % titles.count] + (index >= titles.count ? " \(index / titles.count + 1)" : ""),
                   artists: [artistOverride ?? artists[index % artists.count]], album: "QA Demo", duration: Double(seconds),
                   artwork: URL(string: "https://qa.invalid/music-demo/\(index).png"))
    }

    /// A demo song's audio, in place of finding a channel for it (MusicPlaybackSession.loadCurrent).
    static func selection(for track: MusicTrack) -> MusicPlaybackSelection? {
        guard count > 0, let songID = track.ids[.qq], songID.hasPrefix(prefix) else { return nil }
        if let sourced = sourced(track, songID: songID) { return sourced }
        if let streamURL {
            return MusicPlaybackSelection(track: track, candidate: MusicCandidate(platform: .qq, songID: songID, provider: .extension),
                                          stream: ResolvedMusicStream(url: streamURL),
                                          probe: MusicProbeResult(format: MusicAudioFormat(codec: .flac, sampleRate: 44_100, bitDepth: 16),
                                                                  duration: Double(seconds), evidence: [.header]),
                                          degraded: false, attempts: [], untried: [])
        }
        return MusicPlaybackSelection(track: track, candidate: MusicCandidate(platform: .qq, songID: songID, provider: .extension),
                                      stream: ResolvedMusicStream(url: sounds ? signal(Int(songID.dropFirst(prefix.count)) ?? 0) : silence),
                                      probe: MusicProbeResult(format: MusicAudioFormat(codec: .wav, sampleRate: sounds ? 44_100 : 8000, bitDepth: 16),
                                                              duration: Double(seconds), evidence: [.header]),
                                      degraded: false, attempts: [], untried: [])
    }

    /// `-qaMusicSources lossless|single`: a demo song lists made-up audio sources, as a catalog song does, for the Audio
    /// Source sheet. "Aurora" plays (FLAC 24-bit / 48 kHz); with `lossless` "Cinder" failed, "Drift" played lossy and
    /// "Beacon" is not tried yet; with `single` Aurora is the only one. Picking one resolves after 1.5 s on this device
    /// (`choose`): Cinder fails, the others play the silence. Names are made up: no real source is named.
    private static var sourcesScenario: String? { UserDefaults.standard.string(forKey: "qaMusicSources") }

    private static func sourced(_ track: MusicTrack, songID: String) -> MusicPlaybackSelection? {
        guard let scenario = sourcesScenario else { return nil }
        func candidate(_ name: String, _ platform: MusicPlatform) -> MusicCandidate {
            MusicCandidate(platform: platform, songID: songID, provider: MusicProviderID(rawValue: name))
        }
        let current = candidate("Aurora", .qq), probe = probe(for: current)
        var attempts = [MusicAttempt(candidate: current, outcome: .playable(probe), seconds: 0.4)]
        var untried: [MusicCandidate] = []
        if scenario != "single" {
            let drift = candidate("Drift", .kuwo)
            attempts.append(MusicAttempt(candidate: candidate("Cinder", .netease), outcome: .failed(.noResource), seconds: 0.6))
            attempts.append(MusicAttempt(candidate: drift, outcome: .playable(self.probe(for: drift)), seconds: 0.5))
            untried = [candidate("Beacon", .netease)]
        }
        return MusicPlaybackSelection(track: track, candidate: current, stream: ResolvedMusicStream(url: silence), probe: probe,
                                      degraded: false, attempts: attempts, untried: untried)
    }

    /// A source picked for a `-qaMusicSources` demo song, in place of asking it (MusicPlaybackSession.choose); nil for
    /// any other song.
    static func choose(_ candidate: MusicCandidate, track: MusicTrack) -> Result<MusicPlaybackSelection, MusicProviderError>? {
        guard sourcesScenario != nil, count > 0, let songID = track.ids[.qq], songID.hasPrefix(prefix) else { return nil }
        if candidate.provider.rawValue == "Cinder" { return .failure(.noResource) }
        let probe = probe(for: candidate)
        return .success(MusicPlaybackSelection(track: track, candidate: candidate, stream: ResolvedMusicStream(url: silence), probe: probe,
                                               degraded: !probe.format.isLossless,
                                               attempts: [MusicAttempt(candidate: candidate, outcome: .playable(probe), seconds: 1.5)], untried: []))
    }

    private static func probe(for candidate: MusicCandidate) -> MusicProbeResult {
        let format = switch candidate.provider.rawValue {
        case "Aurora": MusicAudioFormat(codec: .flac, sampleRate: 48_000, bitDepth: 24)
        case "Drift": MusicAudioFormat(codec: .mp3, sampleRate: 44_100, bitrate: 320)
        default: MusicAudioFormat(codec: .flac, sampleRate: 44_100, bitDepth: 16)
        }
        return MusicProbeResult(format: format, duration: Double(seconds), completeness: .complete, evidence: [.header])
    }

    private static var silence: URL { FileManager.default.temporaryDirectory.appending(path: "yingxia-qa-silence.wav") }

    /// `-qaMusicDemoSound 1`: the demo songs play a test signal instead of silence, for Sound (equalizer, effects,
    /// levelling, crossfade) to work on: pink noise under a slowly swelling chord, 44.1 kHz stereo. Songs come in three
    /// levels (-16, -22 and -28 dBFS RMS) so levelling has something to level, and the second of every three ends with
    /// 10 s of silence, as a song with a long fade-out does, for crossfade's early start.
    private static var sounds: Bool { UserDefaults.standard.bool(forKey: "qaMusicDemoSound") }
    private static func signal(_ index: Int) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "yingxia-qa-signal-\(index % 3).wav")
    }

    /// The covers go where the artwork loader looks for saved songs' covers before the network.
    private static func prepare(_ count: Int) {
        if !FileManager.default.fileExists(atPath: silence.path) { try? wav().write(to: silence, options: .atomic) }
        if sounds {
            for index in 0..<3 where !FileManager.default.fileExists(atPath: signal(index).path) {
                try? signalWAV(index).write(to: signal(index), options: .atomic)
            }
        }
        for index in 0..<count {
            guard let url = track(index).artwork else { continue }
            let file = MusicDownloadLibrary.artworkFile(for: url)
            guard !FileManager.default.fileExists(atPath: file.path), let image = cover(index) else { continue }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(destination, image, nil)
            if CGImageDestinationFinalize(destination) { try? (data as Data).write(to: file, options: .atomic) }
        }
    }

    private static func signalWAV(_ index: Int) -> Data {
        let rate = 44_100, frames = rate * seconds, quietFrom = index == 1 ? frames - rate * 10 : frames
        let gain = pow(10, (-16 - 6 * Double(index)) / 20) * 3.2
        var samples = [Int16](repeating: 0, count: frames * 2)
        var seed: UInt64 = 0x9E3779B97F4A7C15 &+ UInt64(index)
        func white() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(Int64(bitPattern: seed >> 1) % 2_000_001 - 1_000_000) / 1_000_000
        }
        var left = (0.0, 0.0, 0.0), right = (0.0, 0.0, 0.0)
        func pink(_ b: inout (Double, Double, Double)) -> Double {
            let w = white()
            b.0 = 0.99765 * b.0 + w * 0.0990460; b.1 = 0.96300 * b.1 + w * 0.2965164; b.2 = 0.57000 * b.2 + w * 1.0526913
            return (b.0 + b.1 + b.2 + w * 0.1848) * 0.11
        }
        for i in 0..<quietFrom {
            let t = Double(i) / Double(rate)
            let swell = 0.6 + 0.4 * sin(2 * .pi * 0.2 * t)
            let chord = (sin(2 * .pi * 110 * t) + 0.6 * sin(2 * .pi * 277.2 * t) + 0.4 * sin(2 * .pi * 329.6 * t)
                         + 0.25 * sin(2 * .pi * 1318.5 * t)) * 0.3 * swell
            let l = gain * (pink(&left) + chord), r = gain * (pink(&right) + chord)
            samples[i * 2] = Int16(max(-32767, min(32767, l * 32767)))
            samples[i * 2 + 1] = Int16(max(-32767, min(32767, r * 32767)))
        }
        let bytes = frames * 4
        var data = Data()
        func put(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func put32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { data.append(contentsOf: $0) } }
        put("RIFF"); put32(36 + bytes); put("WAVE")
        put("fmt "); put32(16); put16(1); put16(2); put32(rate); put32(rate * 4); put16(4); put16(16)
        put("data"); put32(bytes)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    /// Silence: 8 kHz, 16-bit, mono.
    private static func wav() -> Data {
        let rate = 8000, samples = rate * seconds, bytes = samples * 2
        var data = Data()
        func put(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
        func put32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { data.append(contentsOf: $0) } }
        put("RIFF"); put32(36 + bytes); put("WAVE")
        put("fmt "); put32(16); put16(1); put16(1); put32(rate); put32(rate * 2); put16(2); put16(16)
        put("data"); put32(bytes)
        data.append(Data(count: bytes))
        return data
    }

    /// A gradient with a sun, a band or rings on it, different for each song.
    private static func cover(_ index: Int) -> CGImage? {
        let side = 600
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
        let (back, front) = palettes[index % palettes.count]
        let size = CGFloat(side)
        if let gradient = CGGradient(colorsSpace: space, colors: [color(back), color(front, 0.85), color(back)] as CFArray, locations: [0, 0.6, 1]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size, y: size), options: [])
        }
        context.setFillColor(color(front))
        context.setStrokeColor(color(front, 0.8))
        switch index % 3 {
        case 0:
            context.fillEllipse(in: CGRect(x: size * 0.3, y: size * 0.3, width: size * 0.4, height: size * 0.4))
        case 1:
            context.fill(CGRect(x: 0, y: size * (0.2 + 0.05 * CGFloat(index % 5)), width: size, height: size * 0.16))
        default:
            context.setLineWidth(size * 0.025)
            for ring in 1...5 {
                let r = size * 0.08 * CGFloat(ring)
                context.strokeEllipse(in: CGRect(x: size / 2 - r, y: size / 2 - r, width: r * 2, height: r * 2))
            }
        }
        return context.makeImage()
    }
}
#endif

#if DEBUG && os(iOS)
import QuartzCore
import UIKit

/// `-qaFrameGaps 1`: logs every late frame (a display-link tick more than half a frame late) and the notes views leave
/// with `QAFrameGaps.note`, to tmp/qa-frames.log, for measuring hitches during an animation in the simulator.
@MainActor final class QAFrameGaps: NSObject {
    static let enabled = UserDefaults.standard.bool(forKey: "qaFrameGaps")
    private static var shared: QAFrameGaps?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var lines: [String] = []
    private static let file = FileManager.default.temporaryDirectory.appending(path: "qa-frames.log")

    static func start() {
        guard enabled, shared == nil else { return }
        try? Data().write(to: file)
        let gaps = QAFrameGaps()
        shared = gaps
        let link = CADisplayLink(target: gaps, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        gaps.link = link
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { shared?.flush() } }
    }

    static func note(_ text: String) {
        guard enabled else { return }
        shared?.lines.append(String(format: "%.4f %.3f note %@", CACurrentMediaTime(), Date().timeIntervalSince1970, text))
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp, frame = link.targetTimestamp - link.timestamp
        if last > 0, now - last > frame * 1.5 {
            lines.append(String(format: "%.4f %.3f gap %.1f ms (%d missed)", now, Date().timeIntervalSince1970, (now - last) * 1000, Int(((now - last) / frame).rounded()) - 1))
        }
        last = now
        if Self.tabState { sampleTabs() }
    }

    /// `-qaTabState`: the tab bar and its bottom accessory as drawn (frames, placement, minimizing), logged when they
    /// change, to catch the two out of step (#5309).
    static let tabState = UserDefaults.standard.bool(forKey: "qaTabState")
    private var lastTabs = ""
    private var tabTicks = 0
    private func sampleTabs() {
        tabTicks += 1
        guard tabTicks % 4 == 0, #available(iOS 26, *) else { return }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        func find(_ c: UIViewController?) -> UITabBarController? {
            guard let c else { return nil }
            if let t = c as? UITabBarController { return t }
            for child in c.children { if let t = find(child) { return t } }
            return nil
        }
        guard let window = windows.first(where: \.isKeyWindow), let tabs = find(window.rootViewController) else { return }
        func r(_ f: CGRect) -> String { "\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width))x\(Int(f.height))" }
        func drawn(_ v: UIView) -> CGRect { (v.layer.presentation() ?? v.layer).convert((v.layer.presentation() ?? v.layer).bounds, to: nil) }
        var parts = ["beh=\(tabs.tabBarMinimizeBehavior.rawValue)", "bar=\(r(drawn(tabs.tabBar)))"]
        let plates = tabs.tabBar.subviews.filter { !$0.isHidden && $0.alpha > 0.01 && $0.bounds.width > 40 }.map { "\(type(of: $0)):\(r(drawn($0)))" }
        parts.append("plates=[\(plates.joined(separator: " "))]")
        if let content = tabs.bottomAccessory?.contentView {
            parts.append("acc=\(r(drawn(content))) env=\(content.traitCollection.tabAccessoryEnvironment.rawValue)")
            if let host = content.superview { parts.append("accHost=\(type(of: host)):\(r(drawn(host)))") }
        } else {
            parts.append("acc=nil")
        }
        let line = parts.joined(separator: " ")
        guard line != lastTabs else { return }
        lastTabs = line
        lines.append(String(format: "%.4f %.3f tabs %@", CACurrentMediaTime(), Date().timeIntervalSince1970, line))
    }

    private func flush() {
        guard !lines.isEmpty, let handle = try? FileHandle(forWritingTo: Self.file) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try? handle.close()
        lines = []
    }
}
#endif
