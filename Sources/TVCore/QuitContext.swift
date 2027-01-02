import Foundation

/// What an iPhone, iPad or Apple TV launch was doing while on screen. ErrorReports saves it as it goes
/// (every 30 seconds, on memory pressure, and when playback starts or stops), so that when a launch ends
/// on screen the next one can say why: the device restarted (not reported), the system was short of
/// memory, or neither (a crash or a watchdog). Apple TV has no MetricKit, so this is all there is about such an exit.
struct QuitContext: Codable, Equatable, Sendable {
    struct Playback: Codable, Equatable, Sendable {
        var live: Bool
        var format: String
        var source: String
        var since: Int
        var danmaku: Bool
        var sharper: Bool
    }

    var launch: String
    var started: Int
    var saved: Int
    /// Megabytes: this app's footprint, and how much more the system lets it use before ending it.
    var footprint: Int?
    var available: Int?
    var pressure: Int?
    var pressureLevel: String?
    /// What held the footprint at the last 30-second sample or memory warning (`MemoryKinds`), e.g.
    /// "untagged=610 malloc=402 gpu=230 images=88 other=40 urlcache=3": numbers only.
    var kinds: String?
    /// Megabytes of address space set aside and given (`ErrorReports.addressSpace`), and by what once it is nearly used up.
    var space: Int?
    var spaceLimit: Int?
    var reserved: String?
    var playback: Playback?
    /// Which installed copy of the app saved it (`ErrorReports.install`): an update or a reinstall from Xcode ends a
    /// launch on screen too, and the next launch is a new copy.
    var install: String?
    /// Where the launch was (`ErrorReports.screen`): the section, and the kind of page pushed in it, e.g.
    /// "Sources > SitesView". Names only, never what the page shows. Nil from builds before it was kept.
    var screen: String?

    /// Megabytes left at the last sample below which a launch counts as ended for memory.
    static let lowMemory = 64
    /// Little address space left: allocations can fail while there is plenty of memory.
    static func tight(_ used: Int, of limit: Int) -> Bool { used >= limit / 10 * 9 }
    /// What builds without this context report, so that their reports stay in the group they had.
    static let unknown = "Quit unexpectedly while on screen (a crash, or the system ended it for memory)"

    /// The report for a launch that ended on screen, or nil when the device started up after its last
    /// sample (a restart, a power cut, an update). Only the first line groups reports, so it has no numbers.
    static func report(_ context: QuitContext?, bootTime: Int) -> String? {
        guard let context else { return unknown }
        if bootTime > context.saved { return nil }
        let pressured = context.pressure.map { context.saved - $0 <= 60 } ?? false
        let cramped = context.space.flatMap { used in context.spaceLimit.map { tight(used, of: $0) } } ?? false
        let low = pressured || (context.available.map { $0 <= lowMemory } ?? false)
        // The screen is on the first line, which names the group: hangs and kills on one page group together, apart from
        // the others' (watchdog stacks are only SwiftUI's and never say which page was being laid out).
        let place = context.screen.map { " on " + $0 } ?? ""
        var lines = ["Quit unexpectedly while on screen (\(low ? "low on memory" : cramped ? "low on address space" : "not low on memory"), \(context.playback == nil ? "browsing" : "during playback"))" + place]
        var memory = "memory: footprint=\(context.footprint.map { "\($0)MB" } ?? "-") available=\(context.available.map { "\($0)MB" } ?? "-")"
        if let pressure = context.pressure, let level = context.pressureLevel {
            memory += " pressure=\(level) \(context.saved - pressure)s before the last sample"
        }
        lines.append(memory)
        if let kinds = context.kinds { lines.append("memory by kind (MB): " + kinds) }
        if let space = context.space, let limit = context.spaceLimit {
            lines.append("address space: used=\(space)MB of \(limit)MB" + (context.reserved.map { " by kind (MB): " + $0 } ?? ""))
        }
        if let playback = context.playback {
            lines.append("playing: \(playback.live ? "live" : "vod") format=\(playback.format) source=\(playback.source) "
                + "for=\((context.saved - playback.since) / 60)min danmaku=\(playback.danmaku ? "on" : "off") sharper=\(playback.sharper ? "on" : "off")")
        }
        lines.append("launched \((context.saved - context.started) / 60)min before the last sample (taken every 30s on screen)")
        return lines.joined(separator: "\n")
    }

    /// The launch was ended to put another copy of the app in its place: an update, or an install from Xcode or
    /// `devicectl` while it was playing (12-17: two "quit unexpectedly during playback" reports on a test iPhone
    /// were each a new Debug build installed over the one on screen). Not a crash, so not reported as one.
    static func replaced(_ context: QuitContext?, install: String) -> Bool {
        guard let saved = context?.install else { return false }
        return saved != install
    }
}
