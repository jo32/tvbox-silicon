import Foundation
import Observation
import TVCore
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Generate Subtitles (#6337, #6380): the playing video's subtitles made on this device from what is said in it
/// (`SpeechSubtitleGenerator`, Docs/speech-subtitles.md). The track joins the player's subtitle files as "Generated
/// (Japanese)": style, delay and Translate work on it as on any file, and it grows while listening runs ahead of the
/// playhead. Each video's track is kept (`SpeechSubtitleCache`): played again, it is listed at once and listening goes on
/// where it stopped.
///
/// iPhone, iPad and Apple silicon Macs, for videos on demand, in whichever engine plays them (the sound is decoded by
/// the app, not taken from the engine). Listening stops with the episode and holds still while the app is in the
/// background on iPhone and iPad.
@MainActor @Observable final class GeneratedSubtitles {
    enum Phase: Equatable {
        case off
        case starting
        /// Lines are ready `ahead` seconds past the playhead.
        case listening(ahead: Double)
        /// Done up to as far ahead as it goes, or to the end.
        case waiting(complete: Bool)
        case paused
        case failed(String)
    }

    private(set) var phase = Phase.off
    private(set) var language = GeneratedSubtitles.lastLanguage
    /// Lines in the track so far.
    private(set) var lines = 0
    /// Asks the player to show the Generate Subtitles sheet.
    var showsSheet = false

    static let entryID = "generated-subtitles"

    @ObservationIgnored weak var subtitles: ExternalSubtitles?
    /// Where playback is, in whichever engine plays; set by the session.
    @ObservationIgnored var position: () -> Double? = { nil }
    @ObservationIgnored var isLive: () -> Bool = { false }
    @ObservationIgnored private var channel: Channel?
    @ObservationIgnored private var address: URL?
    @ObservationIgnored private var video: String?
    @ObservationIgnored private var generator: SpeechSubtitleGenerator?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    #if os(macOS)
    /// A menu is open. How far ahead the lines are ready changes all the time, and each change rebuilt the open menu and
    /// closed its Subtitles submenu (#8873): it waits for the menu to close.
    @ObservationIgnored private var menuOpen = false
    @ObservationIgnored private var heldPhase: Phase?
    #endif
    /// The newest track, shown at most twice a second.
    @ObservationIgnored private var pending: SpeechTrack?
    @ObservationIgnored private var showing: Task<Void, Never>?
    /// The newest track, for the status.
    @ObservationIgnored private var latest: SpeechTrack?

    /// There is a video on demand to listen to, this device runs the model, and the model is installed or published
    /// (the CDN's models.json lists it), so the item never offers a download that can't happen.
    var isOffered: Bool { SpeechRecognition.isAvailable && channel != nil && !isLive() && SpeechModel.shared.isOffered }
    var isRunning: Bool { generator != nil }

    static let languageKey = "subtitles.generateLanguage"
    static var lastLanguage: SpokenLanguage {
        get { UserDefaults.standard.string(forKey: languageKey).flatMap(SpokenLanguage.init(rawValue:)) ?? .automatic }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: languageKey) }
    }

    init() {
        #if os(iOS)
        // iOS stops a background app that keeps the processor busy: listening holds still there.
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.generator?.pause() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.generator?.resume() }
        })
        #elseif os(macOS)
        observers.append(NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuOpen = true }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.menuOpen = false
                if let held = self.heldPhase, self.generator != nil { self.phase = held }
                self.heldPhase = nil
            }
        })
        #endif
    }

    /// A new episode. A track made for it on an earlier play is shown at once (listed only, when another subtitle is on).
    func begin(_ channel: Channel, address: URL) {
        end()
        self.channel = channel
        self.address = address
        let video = Self.videoKey(channel)
        self.video = video
        guard SpeechRecognition.isAvailable else { return }
        Task { await SpeechModel.shared.checkPublished() }
        let current = generation
        #if DEBUG
        // `-qaGenerateSubtitles <auto|zh|en|ja|ko|yue>` starts listening as each episode starts; `-qaGenerateSheet 1`
        // opens the sheet instead, for screenshots.
        let defaults = UserDefaults.standard
        if let code = defaults.string(forKey: "qaGenerateSubtitles") ?? (defaults.bool(forKey: "qaGenerateSheet") ? "sheet" : nil) {
            Task {
                try? await Task.sleep(for: .seconds(3))
                guard self.generation == current else { return }
                guard let language = SpokenLanguage(rawValue: code) else { self.showsSheet = true; return }
                if SpeechModel.installed == nil {
                    // The model first, with the sheet showing its download.
                    self.showsSheet = true
                    SpeechModel.shared.download()
                    for _ in 0..<1200 where SpeechModel.installed == nil && self.generation == current {
                        try? await Task.sleep(for: .milliseconds(500))
                    }
                    try? await Task.sleep(for: .seconds(2))
                    self.showsSheet = false
                }
                guard self.generation == current else { return }
                self.start(language)
            }
        }
        #endif
        Task {
            let found = await Task.detached(priority: .utility) {
                SpokenLanguage.allCases.lazy.compactMap { SpeechSubtitleCache.load(video: video, language: $0) }.first { !$0.cues.isEmpty }
            }.value
            guard let found, self.generation == current else { return }
            self.language = found.language
            // Shown again at once, unless another subtitle is on by now.
            self.show(found, select: self.subtitles?.selected(in: .primary) == nil)
        }
    }

    /// The episode plays from another address now (repackaged, or through a proxy): the one before it is closed.
    func moved(to url: URL) { if channel != nil { address = url } }

    /// The episode ended or another began: listening stops, what it made is kept in the cache.
    func end() {
        stopListening()
        generation = UUID()
        channel = nil; address = nil; video = nil
        lines = 0
        latest = nil; pending = nil
        phase = .off
    }

    /// Starts listening in `language`, from just before the playhead; a track kept for this video in that language
    /// goes on where it stopped. The model must be on the device (`SpeechModel`).
    func start(_ language: SpokenLanguage) {
        guard let channel, let address, let video, let folder = SpeechModel.installed, !isLive() else { return }
        stopListening()
        self.language = language
        Self.lastLanguage = language
        // Too little memory left beside the video: the system would close the app (simulators and Macs report none).
        guard SpeechRecognition.hasRoom() else {
            phase = .failed(L10n.text("There isn't enough free memory to listen while this video plays."))
            Diagnostics.shared.record(.warning, "speechsubs", "not started: too little memory")
            return
        }
        phase = .starting
        let current = generation
        let sources = Self.sources(channel, address: address)
        Diagnostics.shared.record(.info, "speechsubs", "start language=\(language.rawValue) sources=\(sources.map { $0.url.scheme ?? "-" })")
        Task {
            let track = await Task.detached(priority: .utility) {
                SpeechSubtitleCache.load(video: video, language: language) ?? SpeechTrack(language: language)
            }.value
            guard self.generation == current, self.phase == .starting else { return }
            self.show(track, select: true)
            self.listen(track, language: language, folder: folder, video: video, sources: sources, generation: current)
        }
    }

    private func listen(_ track: SpeechTrack, language: SpokenLanguage, folder: URL, video: String,
                        sources: [(url: URL, headers: [String: String])], generation current: UUID) {
        let generator = SpeechSubtitleGenerator(
            track: track, playhead: position() ?? 0,
            openAudio: { cancelled in
                var failure: Error = SpeechSubtitleError.unavailable
                for source in sources {
                    do { return try SpeechAudio.open(source.url, headers: source.headers, cancelled: cancelled) }
                    catch {
                        if !cancelled() {
                            Diagnostics.shared.record(.warning, "speechsubs", "sound not read from=\(source.url.scheme ?? "-") host=\(source.url.host() ?? "-"): \(Diagnostics.describe(error))")
                        }
                        failure = error
                    }
                }
                throw failure
            },
            listener: { try SpeechRecognition.listener(folder: folder, language: language) },
            save: { SpeechSubtitleCache.save($0, video: video) })
        generator.changed = { [weak self] track in
            Task { @MainActor in self?.grew(track, generation: current) }
        }
        generator.stateChanged = { [weak self] state in
            Task { @MainActor in self?.changed(state, generation: current) }
        }
        self.generator = generator
        generator.start()
        followPlayhead()
    }

    /// Stop Generating: listening ends; the lines made so far stay on.
    func stop() {
        stopListening()
        phase = .off
    }

    private func stopListening() {
        generator?.stop()
        generator = nil
        clock?.cancel(); clock = nil
        showing?.cancel(); showing = nil
        if let pending { show(pending, select: false); self.pending = nil }
    }

    /// The playhead, twice a second, for what to listen to next.
    private func followPlayhead() {
        clock?.cancel()
        clock = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let generator = self.generator else { return }
                if let time = self.position() { generator.setPlayhead(time) }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func grew(_ track: SpeechTrack, generation current: UUID) {
        guard generation == current, generator != nil else { return }
        pending = track
        latest = track
        guard showing == nil else { return }
        showing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            self.showing = nil
            if let track = self.pending { self.pending = nil; self.show(track, select: false) }
        }
    }

    private func move(to next: Phase) {
        #if os(macOS)
        if menuOpen { heldPhase = next; return }
        #endif
        phase = next
    }

    private func changed(_ state: SpeechSubtitleGenerator.State, generation current: UUID) {
        guard generation == current, generator != nil else { return }
        switch state {
        case .loading: move(to: .starting)
        case .listening(let reach): move(to: .listening(ahead: reach))
        case .waiting: move(to: .waiting(complete: (pending ?? latest)?.isComplete ?? false))
        case .paused: move(to: .paused)
        case .failed(let message):
            phase = .failed(message)
            Diagnostics.shared.record(.warning, "speechsubs", "failed: \(message)")
            generator = nil
            clock?.cancel(); clock = nil
        }
    }

    /// The track in the player's subtitle files, chosen when `select`.
    private func show(_ track: SpeechTrack, select: Bool) {
        lines = track.cues.count
        latest = track
        if case .waiting = phase { phase = .waiting(complete: track.isComplete) }
        subtitles?.generated(Self.entryID, name: Self.name(track), document: track.document(id: Self.entryID, name: Self.name(track)), select: select)
    }

    /// "Generated (Japanese)"; "Generated Subtitles" under Automatic until a language is heard.
    static func name(_ track: SpeechTrack) -> String {
        guard let code = track.spoken, let language = Locale.current.localizedString(forIdentifier: code) else { return L10n.text("Generated Subtitles") }
        return L10n.text("Generated (%@)", language)
    }

    /// A spoken language's name in the app's language.
    static func title(_ language: SpokenLanguage) -> String {
        guard let code = language.code else { return L10n.text("Automatic") }
        return Locale.current.localizedString(forIdentifier: code) ?? code
    }

    /// The video, for its kept track: the episode of the title it belongs to, or the file's address (without a signed
    /// link's query, which changes each time).
    static func videoKey(_ channel: Channel) -> String {
        if let context = channel.historyContext { return context.id + "|" + context.episodeID }
        guard !channel.url.isFileURL, var parts = URLComponents(url: channel.url, resolvingAgainstBaseURL: false) else { return channel.url.absoluteString }
        parts.query = nil
        return parts.string ?? channel.url.absoluteString
    }

    /// Where the sound is read from, best first: what the player opened when it is the file itself, else the episode's
    /// own address (the player may play it through a repackager or proxy in this app).
    static func sources(_ channel: Channel, address: URL) -> [(url: URL, headers: [String: String])] {
        let local = ["127.0.0.1", "localhost"].contains(address.host() ?? "")
        let played = (url: address, headers: local ? [:] : channel.headers)
        let own = (url: channel.url, headers: channel.headers)
        if address.isFileURL || address == channel.url { return [played] }
        return local || Remux.isRemuxed(address) ? [own, played] : [played, own]
    }

    /// What the menu says under Stop Generating.
    var status: String? {
        switch phase {
        case .off: nil
        case .starting: L10n.text("Loading the speech model…")
        case .listening(let ahead): L10n.text("Listening — ready %@ ahead", Self.clock(ahead))
        case .waiting(let complete):
            if complete {
                L10n.text("Done for the whole video.")
            } else if let track = latest, let duration = track.duration, let time = position(),
                      track.coverage.reach(from: max(0, time - SpeechSubtitleGenerator.behind)) >= duration - 0.5 {
                L10n.text("Ready to the end of the video.")
            } else {
                L10n.text("Ready %@ ahead", Self.clock(SpeechSubtitleGenerator.ahead))
            }
        case .paused: L10n.text("Paused while the app is in the background.")
        case .failed(let message): message
        }
    }

    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
