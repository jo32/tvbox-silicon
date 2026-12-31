import AVFoundation
import SwiftUI
import TVCore
import UniformTypeIdentifiers

/// Subtitle files the app shows over the picture itself (#576): those a source offers beside a video AVPlayer plays
/// directly (an MP4, an HLS stream), which used to be dropped, and those the viewer adds while watching. Files
/// the repackager made tracks of stay available for the independently rendered secondary subtitles.
///
/// They load after the picture starts, never before it. One that fails says why and can be tried again; it never
/// stops the video. Choosing a primary file turns the item's own subtitles off, and choosing one of those turns
/// the primary file off. Secondary files leave the primary subtitles alone.
@MainActor @Observable final class ExternalSubtitles {
    enum Slot: Hashable { case primary, secondary }
    struct Entry: Identifiable, Equatable {
        enum State: Equatable { case loading, ready(SubtitleDocument), failed(String) }
        let id: String
        let name: String
        /// Added by the viewer rather than offered by the source.
        let imported: Bool
        var state: State
        /// What to fetch again.
        var subtitle: ExternalSubtitle?
        /// A subtitle source's result (#576 M2), downloaded again on Try Again.
        var candidate: SubtitleCandidate?
        /// The source file, kept when an archive expands into its individual documents.
        var sourceURL: URL?

        var canRetry: Bool { subtitle != nil || candidate != nil }

        var document: SubtitleDocument? { if case .ready(let document) = state { document } else { nil } }
        /// What the file, the source or the file's name says its language is; empty when none does.
        var language: String {
            document?.language ?? subtitle.map { $0.language.isEmpty ? SubtitleMatch.language($0.name) : $0.language } ?? candidate?.language ?? ""
        }
        var title: String {
            let language = language
            guard !language.isEmpty, let named = L10n.locale.localizedString(forIdentifier: language) else { return name }
            return "\(named) · \(name)"
        }
        var priority: SubtitlePriority.Descriptor?
    }

    private(set) var entries: [Entry] = []
    private(set) var selected: String?
    private(set) var secondarySelected: String?
    private(set) var timing = SubtitleTiming()
    private(set) var secondaryTiming = SubtitleTiming()
    /// A file or address the viewer added that couldn't be read, for an alert.
    var importFailure: String?
    var document: SubtitleDocument? { document(in: .primary) }

    func selected(in slot: Slot) -> String? { slot == .primary ? selected : secondarySelected }
    func document(in slot: Slot) -> SubtitleDocument? { entries.first { $0.id == selected(in: slot) }?.document }
    func timing(in slot: Slot) -> SubtitleTiming { slot == .primary ? timing : secondaryTiming }
    /// The files a slot's menu lists. A source file that became a track of the stream is AVPlayer's own subtitle
    /// now, and the secondary menu offers it with the stream's tracks, so it is listed only while it shows there.
    func entries(in slot: Slot) -> [Entry] {
        entries.filter { !isStreamed($0) || (slot == .secondary && $0.id == secondarySelected) }
    }

    /// Searching the viewer's subtitle sources (#576 M2).
    enum OnlineState: Equatable { case idle, noSources, searching, done }
    private(set) var online = SubtitleSearchProgress()
    private(set) var onlineState = OnlineState.idle
    /// What the search asks for: the playing video, as the catalog names it, until the viewer edits it.
    private(set) var hint: SubtitleHint?
    /// Whether any subtitle source is on, for showing the search at all.
    private(set) var hasSources = false
    /// The sources' names by id, in their order, for the search's status lines.
    private(set) var sourceNames: [(id: String, name: String)] = []
    /// The viewer asked to see results in every language, not only those ticked in Subtitle Languages (#6262).
    private(set) var showsAllLanguages = false
    func showAllLanguages() { showsAllLanguages = true }
    /// The results in the viewer's languages, in their order, and those in other languages (#6262).
    var arrangedOnline: (shown: [SubtitleCandidate], hidden: [SubtitleCandidate]) {
        SubtitleLanguageList.load().arrange(online.candidates)
    }
    @ObservationIgnored private var searching: Task<Void, Never>?
    @ObservationIgnored private var sources: [SubtitleSearchSource] = []
    /// The playing file's OpenSubtitles hash, worked out once a subtitle source is on (#576 M2).
    @ObservationIgnored private var hashing: Task<Void, Never>?
    @ObservationIgnored private var fileHash: SubtitleFileHash?
    @ObservationIgnored private var hashTarget: (url: URL, headers: [String: String])?
    /// The catalog's TMDB match for a channel, as the video's page keeps it (`TMDBMatchStore`); set by the player.
    @ObservationIgnored var tmdbKey: ((Channel) -> String?)?
    /// The playing video's file name or title, for picking an archive's files and a drive folder's.
    @ObservationIgnored private var video: String?

    /// The player shows what is chosen; set by the session.
    @ObservationIgnored var cues: SubtitleCues?
    @ObservationIgnored var secondaryCues: SubtitleCues?
    @ObservationIgnored weak var player: AVPlayer?
    /// Runs when a file is chosen or put away, for the session's clock.
    @ObservationIgnored var changed: () -> Void = {}
    @ObservationIgnored private var headers: [String: String] = [:]
    @ObservationIgnored private var scope: String?
    /// The source the video plays from, and the subtitle language last picked for this title, its source or anywhere
    /// (#6818): the source's own files in that language come on first.
    @ObservationIgnored private var source: String?
    @ObservationIgnored private var preferredLanguage: String?
    /// Which file of the title is playing: a folder's files and a show's episodes share `scope`, but not this.
    @ObservationIgnored private var episode: String?
    /// The primary file's timing as the show had it when this episode began: "This Episode Only" in the Sync panel
    /// puts it back (#6819).
    @ObservationIgnored private var timingAtBegin = SubtitleTiming()
    /// The primary file's timing is kept for the show's next episodes, unless the viewer keeps it to this one.
    @ObservationIgnored private(set) var remembersTiming = true
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var retries: [String: Task<Void, Never>] = [:]
    /// The first file that loads comes on by itself, unless the viewer chose (or the video has its own on).
    @ObservationIgnored private var embedded: SubtitlePriority.Descriptor?
    @ObservationIgnored private var automatic = true
    @ObservationIgnored private var generation = UUID()
    /// A late download may populate the shared list, but only the latest choice may select it in a slot.
    @ObservationIgnored private var selectionRevisions: [Slot: UUID] = [:]
    /// Source files the repackager made tracks of; observed, so the menus drop them when the stream takes them.
    private var streamedSources: Set<URL> = []
    /// At most this many of a source's files, three at a time.
    static let limit = 8, concurrent = 3

    /// Generate Subtitles (#6337, #6380): the track made from the video's speech, one of the files here.
    let generated = GeneratedSubtitles()

    init() { generated.subtitles = self }

    /// A new episode: its source's files, after the picture.
    func begin(_ channel: Channel, playing url: URL) {
        stop()
        generated.begin(channel, address: url)
        let plain = Self.hint(for: channel)
        hint = plain
        hashTarget = (url, channel.headers)
        let current = generation, key = tmdbKey?(channel)
        Task { [weak self] in
            let any = await SubtitleSourceLibrary.shared.hasEnabledSources()
            guard let self, self.generation == current else { return }
            self.hasSources = any
            if any { self.startHashing() }
            // The catalog's TMDB match names the video for the sources better than its title (#576 M2).
            guard let key, let answer = await TMDBMatchStore.shared.kept(for: key), self.generation == current, self.hint == plain else { return }
            self.hint = plain.matched(answer)
        }
        headers = channel.headers
        scope = channel.historyContext?.id ?? channel.skipScope
        episode = SubtitleFileChoiceStore.episode(id: channel.historyContext?.episodeID, name: channel.historyContext?.episodeName)
        source = channel.historyContext?.trackChoiceSource
        preferredLanguage = SubtitleChoice.language(for: scope, source: source)?.language
        timing = SubtitleTimingStore.load(scope: scope)
        timingAtBegin = timing
        remembersTiming = true
        cues?.timing = timing
        let included = Remux.subtitleSources(url)
        streamedSources = included
        let video = SubtitleMatch.videoName(for: channel)
        self.video = video
        // A video cached before its source's subtitles were kept asks for them once, without delaying playback.
        if channel.url.scheme == DownloadLibrary.scheme, channel.subtitles.isEmpty {
            let active = generation
            Task { [weak self] in
                let found = await DownloadLibrary.shared.fetchSubtitlesIfNeeded(for: channel.url)
                guard let self, self.generation == active, !found.isEmpty else { return }
                self.offer(found, automatic: true)
            }
        }
        // A Cloud Files video started without its folder's listing (Continue Watching, a favorite): its subtitle
        // files are looked for now. One opened from the listing already carries the folder's own, but not any
        // kept in a `Subs` or `字幕` subfolder (#8779): those are looked for too, or a single subtitle beside
        // the episodes would hide every one in the subfolder.
        // A drive's own source never lists them (#10164).
        if let key = channel.historyContext?.sourceKey, key == CloudFiles.sourceKey || CloudFilesSource.drive(sourceKey: key) != nil {
            let listed = !channel.subtitles.isEmpty
            Task { [weak self] in
                let found = listed ? await CloudFiles.subtitlesInSubfolders(beside: channel)
                                   : await CloudFiles.subtitles(beside: channel)
                guard let self, self.generation == current, !found.isEmpty else { return }
                self.offer(SubtitleMatch.candidates(found, video: video), automatic: true)
            }
        }
        // Files already tracks of the stream are AVPlayer's, and the secondary menu offers them as those tracks:
        // downloading them again would only list them twice.
        let wanted = SubtitleMatch.candidates(channel.subtitles, video: video).filter { !included.contains($0.url) }.prefix(Self.limit)
        guard !wanted.isEmpty else {
            restoreFileChoice()
            return
        }
        entries = wanted.map { Entry(id: $0.url.absoluteString, name: $0.name, imported: false, state: .loading, subtitle: $0, sourceURL: $0.url) }
        Diagnostics.shared.record(.info, "subtitles", "external files=\(wanted.count) of=\(channel.subtitles.count) in-stream=\(included.count)")
        fetch(Array(wanted))
        // The subtitle picked from a source's results for this episode last time comes back without another
        // search (#6044): beside the source's own files, where the viewer's pick still wins.
        restoreFileChoice()
    }

    /// Files the source names after the picture started (a Bilibili part's subtitles), joining those of `begin`.
    /// `automatic` false keeps them off until chosen (Bilibili's machine-made ones).
    func offer(_ subtitles: [ExternalSubtitle], automatic: Bool) {
        let known = Set(entries.map(\.id))
        let wanted = subtitles.filter { !known.contains($0.url.absoluteString) }.prefix(max(0, Self.limit - entries.count))
        guard !wanted.isEmpty else { return }
        if !automatic, selected == nil { self.automatic = false }
        entries += wanted.map { Entry(id: $0.url.absoluteString, name: $0.name, imported: false, state: .loading, subtitle: $0, sourceURL: $0.url) }
        Diagnostics.shared.record(.info, "subtitles", "offered files=\(wanted.count)")
        fetch(Array(wanted))
    }

    private func fetch(_ wanted: [ExternalSubtitle]) {
        let active = generation, headers = headers, video = video
        let earlier = loading
        loading = Task { [weak self] in
            await earlier?.value
            await withTaskGroup(of: (String, Result<[SubtitleDocument], Error>).self) { group in
                var queued = wanted.makeIterator(), running = 0
                func next() {
                    guard let subtitle = queued.next() else { return }
                    running += 1
                    group.addTask { (subtitle.url.absoluteString, await Self.fetch(subtitle, headers: headers, video: video)) }
                }
                for _ in 0..<Self.concurrent { next() }
                while running > 0, let (id, result) = await group.next() {
                    running -= 1
                    guard let self, self.generation == active, !Task.isCancelled else { group.cancelAll(); return }
                    self.finish(id, result)
                    next()
                }
            }
        }
    }

    /// A source file that became a stream track is AVPlayer's primary subtitle now. Keep the file available for
    /// the secondary slot, including one already showing there.
    func playing(_ url: URL) {
        streamedSources = Remux.subtitleSources(url)
        generated.moved(to: url)
        if let selected, let entry = entries.first(where: { $0.id == selected }), isStreamed(entry) {
            self.selected = nil
            show(in: .primary)
        }
    }

    /// Puts everything away: the episode ended or another began.
    func stop() {
        generation = UUID()
        generated.end()
        loading?.cancel(); loading = nil
        retries.values.forEach { $0.cancel() }; retries = [:]
        entries = []; embedded = nil; automatic = true; manuallyChoseFile = false; importFailure = nil
        episode = nil; source = nil; preferredLanguage = nil
        streamedSources = []; selectionRevisions = [:]
        searching?.cancel(); searching = nil
        hashing?.cancel(); hashing = nil; fileHash = nil; hashTarget = nil; video = nil
        online = SubtitleSearchProgress(); onlineState = .idle; sources = []; showsAllLanguages = false
        selected = nil; secondarySelected = nil
        secondaryTiming = SubtitleTiming()
        show(in: .primary)
        show(in: .secondary)
    }

    /// An explicit file selection wins over an embedded track still loading for this episode.
    private(set) var manuallyChoseFile = false

    func select(_ id: String?, in slot: Slot = .primary) {
        _ = intendSelection(in: slot)
        choose(id, in: slot)
        // The pick kept for this episode follows what the viewer chooses (#6044): another file, one of the source's
        // own, or Off — the subtitle comes back next time only while it is the pick.
        if slot == .primary { SubtitleFileChoiceStore.remember(entries.first { $0.id == id }?.candidate, for: scope, episode: episode) }
        if slot == .primary, let entry = entries.first(where: { $0.id == id }) { rememberLanguage(of: entry) }
    }

    /// A file the viewer chose: its language is the one the next title from this source starts in (#6818).
    private func rememberLanguage(of entry: Entry) {
        let language = entry.language
        guard !language.isEmpty else { return }
        var kind = TrackKind()
        if entry.candidate?.forced == true { kind.insert(.forced) }
        if entry.candidate?.hearingImpaired == true { kind.insert(.sdh) }
        SubtitleChoice.rememberLanguage(of: TrackLabel.Option(displayName: entry.name, language: language, title: entry.name, kind: kind), source: source)
    }

    @discardableResult private func intendSelection(in slot: Slot) -> UUID {
        let revision = UUID()
        selectionRevisions[slot] = revision
        if slot == .primary { manuallyChoseFile = true; automatic = false }
        return revision
    }

    private func choose(_ id: String?, in slot: Slot, ranked: Bool = false) {
        let other: Slot = slot == .primary ? .secondary : .primary
        if let id, selected(in: other) == id {
            // An explicit choice moves the file, so it cannot appear twice over the picture.
            selectionRevisions[other] = UUID()
            if other == .primary { selected = nil } else { secondarySelected = nil }
            show(in: other)
        }
        if slot == .primary {
            automatic = ranked
            selected = id
            if id != nil { Task { await self.nativeOff() } }
        } else {
            secondarySelected = id
        }
        // Secondary Off must also clear an embedded track, which has no external selection id.
        show(in: slot)
        if slot == .secondary { chooseAutomatically() }
    }

    /// One of the item's own subtitles was chosen (or Off), here or in the system's menu.
    func nativeChosen() {
        selectionRevisions[.primary] = UUID()
        manuallyChoseFile = false
        automatic = false
        guard selected != nil else { return }
        selected = nil
        show(in: .primary)
    }

    /// The viewer picked one of the video's own subtitles, or Off, in the player's menu: the file kept for the show
    /// is no longer the pick (#6044, #8637).
    func viewerChoseNative() {
        nativeChosen()
        SubtitleFileChoiceStore.remember(nil, for: scope, episode: episode)
    }

    func retry(_ id: String, in slot: Slot = .primary) {
        if let candidate = entries.first(where: { $0.id == id })?.candidate { download(candidate, to: slot); return }
        guard let index = entries.firstIndex(where: { $0.id == id }), let subtitle = entries[index].subtitle else { return }
        entries[index].state = .loading
        let active = generation, headers = headers, video = video
        let revision = intendSelection(in: slot)
        retries[id]?.cancel()
        retries[id] = Task { [weak self] in
            let result = await Self.fetch(subtitle, headers: headers, video: video)
            guard let self, self.generation == active, !Task.isCancelled else { return }
            self.retries[id] = nil
            self.finish(id, result, selection: (slot, revision))
        }
    }

    /// The chosen file read again with another text encoding.
    func read(as encoding: SubtitleEncoding, in slot: Slot = .primary) {
        guard let index = entries.firstIndex(where: { $0.id == selected(in: slot) }), let document = entries[index].document,
              document.encoding != encoding else { return }
        do {
            entries[index].state = .ready(try document.reading(as: encoding))
            show(in: slot)
        } catch {
            importFailure = error.localizedDescription
        }
    }

    /// `saves`: kept for the show now; the Sync panel's ruler saves once, when it is let go.
    func setTiming(_ next: SubtitleTiming, in slot: Slot = .primary, saves: Bool = true) {
        if slot == .primary, saves, remembersTiming, next == timing { SubtitleTimingStore.save(next, scope: scope) }
        guard next != timing(in: slot) else { return }
        if slot == .primary {
            timing = next
            if saves, remembersTiming { SubtitleTimingStore.save(next, scope: scope) }
            cues?.timing = next
        } else {
            secondaryTiming = next
            secondaryCues?.timing = next
        }
    }

    /// Keeps the primary file's timing for the show's next episodes, or (off) to this episode only: the show's timing
    /// goes back to what it was when the episode began.
    func setRemembersTiming(_ on: Bool) {
        guard on != remembersTiming else { return }
        remembersTiming = on
        SubtitleTimingStore.save(on ? timing : timingAtBegin, scope: scope)
    }

    /// A file picked on this device or dropped on the player; it comes on.
    func add(file url: URL, to slot: Slot = .primary) {
        do { add(try SubtitleDocument.loadAll(file: url, video: video), to: slot) }
        catch { fail(url.lastPathComponent, error) }
    }

    /// A file at an address the viewer typed; it comes on once loaded.
    func add(address text: String, to slot: Slot = .primary) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            importFailure = L10n.text("Enter an address that starts with http:// or https://.")
            return
        }
        // A subtitle source script is not a subtitle file: fetched here it is read as captions and fails as
        // "No subtitles were found in the file." Point at the entry that does take scripts (#6258).
        if url.pathExtension.lowercased() == "js" {
            importFailure = L10n.text("This is a subtitle source script. Add it in Settings › Subtitle Sources, under Add a Source.")
            return
        }
        let id = url.absoluteString, active = generation, video = video
        if entries.contains(where: { $0.id == id && $0.document != nil }) { select(id, in: slot); return }
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].state = .loading }
        else { entries.append(Entry(id: id, name: url.lastPathComponent, imported: true, state: .loading)) }
        let revision = intendSelection(in: slot)
        retries[id]?.cancel()
        retries[id] = Task { [weak self] in
            let result = await Self.fetch(address: url, video: video)
            guard let self, self.generation == active, !Task.isCancelled else { return }
            self.retries[id] = nil
            if case .failure(let error) = result { self.fail(url.lastPathComponent, error) }
            self.finish(id, result, selection: (slot, revision))
        }
    }

    /// Update the empty search sheet without sending the viewer's title to a newly enabled source.
    func sourcesChanged(_ any: Bool) {
        hasSources = any
        if onlineState == .idle || onlineState == .noSources {
            onlineState = any ? .idle : .noSources
        }
    }

    /// Asks the enabled sources; results come in as each answers. `hint` is the viewer's edit of the video's.
    func search(_ edited: SubtitleHint? = nil) {
        searching?.cancel()
        let hint = edited ?? self.hint ?? SubtitleHint(title: "")
        self.hint = hint
        online = SubtitleSearchProgress()
        onlineState = .searching
        showsAllLanguages = false
        let active = generation
        searching = Task { [weak self] in
            let sources = await SubtitleSourceLibrary.shared.searchSources()
            guard let self, self.generation == active, !Task.isCancelled else { return }
            self.sources = sources
            // The file's hash, when it is on its way: a moment's wait, never the search's whole budget.
            if !sources.isEmpty {
                self.startHashing()
                for _ in 0..<15 where self.fileHash == nil && self.hashing != nil {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            guard self.generation == active, !Task.isCancelled else { return }
            var asked = hint.hashed(self.fileHash)
            // The languages ticked in Settings › Subtitle Languages, in their order (#6262).
            let wanted = SubtitleLanguageList.load().wanted
            if !wanted.isEmpty { asked.languages = wanted }
            self.sourceNames = sources.map { ($0.provider.manifest.id, $0.provider.manifest.name) }
            self.hasSources = !sources.isEmpty
            guard !sources.isEmpty else { self.onlineState = .noSources; return }
            Diagnostics.shared.record(.info, "subtitles", "online search sources=\(sources.count) episode=\(asked.episode != nil) hash=\(asked.movieHash != nil) tmdb=\(asked.tmdbID != nil)")
            for await progress in SubtitleSearch.shared.search(asked, sources: sources, within: SubtitleSearchPolicy.timeLimit()) {
                guard self.generation == active, !Task.isCancelled else { return }
                self.online = progress
            }
            if self.generation == active, !Task.isCancelled { self.onlineState = .done }
        }
    }

    /// A search result: downloaded (or taken from the cache) and shown.
    func download(_ candidate: SubtitleCandidate, to slot: Slot = .primary) {
        let id = candidate.id
        if entries.contains(where: { $0.id == id && $0.document != nil }) { select(id, in: slot); return }
        guard let source = sources.first(where: { $0.provider.manifest.id == candidate.provider }) else { return }
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].state = .loading }
        else { entries.append(Entry(id: id, name: candidate.title, imported: true, state: .loading, candidate: candidate)) }
        let active = generation, revision = intendSelection(in: slot)
        retries[id]?.cancel()
        retries[id] = Task { [weak self] in
            let result = await Self.fetch(candidate, from: source)
            guard let self, self.generation == active, !Task.isCancelled else { return }
            self.retries[id] = nil
            self.finish(id, result, selection: (slot, revision))
        }
    }

    /// The subtitle picked from a source's results for this episode last time, fetched again (#6044). What the
    /// source said about the file is kept, not its address: those are often signed and short-lived, so the file is
    /// asked for through its source again, as a search would.
    private func restoreFileChoice() {
        guard let candidate = SubtitleFileChoiceStore.choice(for: scope, episode: episode) else {
            reuseSourceChoice()
            return
        }
        let active = generation
        Task { [weak self] in
            let sources = await SubtitleSourceLibrary.shared.searchSources()
            guard let self, self.generation == active, !Task.isCancelled,
                  let source = sources.first(where: { $0.provider.manifest.id == candidate.provider }) else { return }
            Diagnostics.shared.record(.info, "subtitles", "kept file provider=\(candidate.provider) language=\(candidate.language)")
            self.fetchKept(candidate, from: source)
        }
    }

    /// Lists `candidate`, fetches it and shows it, unless another subtitle is chosen meanwhile.
    private func fetchKept(_ candidate: SubtitleCandidate, from source: SubtitleSearchSource) {
        // A file the source offers beside the video is already listed, and loading: choosing it is all that is left.
        if entries.contains(where: { $0.id == candidate.id && $0.document != nil }) { select(candidate.id); return }
        if let index = entries.firstIndex(where: { $0.id == candidate.id }) {
            entries[index].state = .loading
        } else {
            // The pick is one file more than a source's own offer, so it is added past the source's limit.
            entries.append(Entry(id: candidate.id, name: candidate.title, imported: true, state: .loading, candidate: candidate))
        }
        let active = generation, revision = intendSelection(in: .primary)
        retries[candidate.id] = Task { [weak self] in
            let result = await Self.fetch(candidate, from: source)
            guard let self, self.generation == active, !Task.isCancelled else { return }
            self.retries[candidate.id] = nil
            self.finish(candidate.id, result, selection: (.primary, revision))
        }
    }

    /// No pick kept for this episode, but one for an earlier episode of the show (#8637): ask that same
    /// source for this episode (the hint already names its season and episode) and take its best file in
    /// the language picked before, so the viewer does not search and try results again every episode.
    /// Nothing is shown or said when the source has no match for this episode, and a subtitle chosen
    /// meanwhile stays.
    private func reuseSourceChoice() {
        guard let previous = SubtitleFileChoiceStore.latestChoice(for: scope, excluding: episode),
              let hint, hint.episode != nil else { return }
        let active = generation, before = selectionRevisions[.primary]
        Task { [weak self] in
            let sources = await SubtitleSourceLibrary.shared.searchSources()
            guard let self, self.generation == active, self.selectionRevisions[.primary] == before,
                  let source = sources.first(where: { $0.provider.manifest.id == previous.provider }) else { return }
            // The catalog's match may have named the season since this episode began; ask with that hint.
            var asked = self.hint ?? hint
            guard asked.episode != nil else { return }
            if !previous.language.isEmpty { asked.languages = [previous.language] }
            let progress = await SubtitleSearch.shared.results(asked, sources: [source],
                                                                within: SubtitleSearchPolicy.timeLimit())
            guard self.generation == active, self.selectionRevisions[.primary] == before,
                  let match = SubtitleFileChoiceStore.match(in: progress.candidates, continuing: previous, hint: asked) else { return }
            Diagnostics.shared.record(.info, "subtitles",
                                      "reused source provider=\(previous.provider) language=\(previous.language)")
            self.fetchKept(match, from: source)
        }
    }

    /// The playing video as a search: the catalog's names, and the file's when the address has one.
    static func hint(for channel: Channel) -> SubtitleHint {
        let context = channel.historyContext
        let last = channel.url.lastPathComponent.removingPercentEncoding ?? channel.url.lastPathComponent
        let videos: Set<String> = ["mkv", "mp4", "m4v", "avi", "mov", "ts", "m2ts", "wmv", "flv", "webm", "rmvb"]
        let file = videos.contains((last as NSString).pathExtension.lowercased()) ? last : nil
        // A link played as it is is named after its file: the title is the name without the extension.
        let ext = (channel.name as NSString).pathExtension.lowercased()
        let name = videos.contains(ext) ? (channel.name as NSString).deletingPathExtension : channel.name
        return SubtitleHint(video: context?.videoName ?? name, episodeName: context?.episodeName ?? name, year: context?.year, fileName: file)
    }

    private func add(_ documents: [SubtitleDocument], to slot: Slot) {
        guard let first = documents.first else { return }
        for document in documents {
            entries.removeAll { $0.id == document.id }
            entries.append(Entry(id: document.id, name: document.name, imported: true, state: .ready(document)))
        }
        Diagnostics.shared.record(.info, "subtitles", "imported format=\(first.format.rawValue) cues=\(first.cues.count) files=\(documents.count)")
        select(first.id, in: slot)
    }

    /// Works out the playing file's hash once, in the background (two 64 KiB reads).
    private func startHashing() {
        guard hashing == nil, fileHash == nil, let target = hashTarget else { return }
        let active = generation
        hashing = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { await SubtitleFileHash.compute(target.url, headers: target.headers) }.value
            guard let self, self.generation == active else { return }
            self.fileHash = found
            self.hashing = nil
        }
    }

    private func fail(_ name: String, _ error: Error) {
        importFailure = "\(name): \(error.localizedDescription)"
    }

    private func finish(_ id: String, _ result: Result<[SubtitleDocument], Error>, selection: (slot: Slot, revision: UUID)? = nil) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let target = selection.flatMap { choice in selectionRevisions[choice.slot] == choice.revision ? choice.slot : nil }
        switch result {
        case .success(let documents) where documents.count > 1:
            // A ZIP archive's files for this video take its place in the list, best first: the list is the picker.
            let archive = entries[index]
            let selectedSlots = [Slot.primary, .secondary].filter { selected(in: $0) == id }
            var known = Set(entries.filter { $0.id != id }.map(\.id))
            let files = documents.filter { known.insert($0.id).inserted }.map {
                Entry(id: $0.id, name: $0.name, imported: archive.imported, state: .ready($0), sourceURL: archive.sourceURL ?? archive.subtitle?.url)
            }
            entries.replaceSubrange(index...index, with: files)
            let first = documents.first?.id
            for slot in selectedSlots { choose(first, in: slot) }
            if let target, !selectedSlots.contains(target) { choose(first, in: target) }
        case .success(let documents):
            guard let document = documents.first else { return }
            entries[index].state = .ready(document)
            if let target { choose(id, in: target) }
            // The viewer's own pick from a source's results, kept for this episode (#6044). A file that fails is not
            // kept: the next time the episode plays, the source's own files are offered as before.
            if let candidate = entries[index].candidate, selected(in: .primary) == id {
                SubtitleFileChoiceStore.remember(candidate, for: scope, episode: episode)
                if target == .primary { rememberLanguage(of: entries[index]) }
            }
        case .failure(let error):
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            Diagnostics.shared.record(.warning, "subtitles", "external host=\(entries[index].subtitle?.url.host() ?? "-") \(error.localizedDescription)")
            entries[index].state = .failed(error.localizedDescription)
        }
        if SubtitlePriorityList.isSaved() {
            for i in entries.indices where !entries[i].imported && entries[i].priority == nil {
                guard let document = entries[i].document else { continue }
                let sample = document.cues.prefix(200).lazy.map { $0.text.prefix(400) }.joined(separator: "\n").prefix(40_000)
                entries[i].priority = .init(language: entries[i].language, title: entries[i].name,
                                            text: String(sample), kind: .named(entries[i].name))
            }
        }
        for slot in [Slot.primary, .secondary] where selected(in: slot) == id { show(in: slot) }
        chooseAutomatically()
    }

    /// An automatic native pick leaves the door open for a better file that is still loading.
    func acceptsEmbedded(_ track: SubtitlePriority.Descriptor, list: SubtitlePriorityList) -> Bool {
        guard !manuallyChoseFile else { return false }
        embedded = track
        if let selected, let file = entries.first(where: { $0.id == selected })?.priority {
            guard automatic, !list.prefersFile(file, over: track) else { return false }
            self.selected = nil
            show(in: .primary)
        }
        return true
    }

    /// The best file (the first, by `SubtitleMatch`) comes on once it has loaded, unless the video shows its own
    /// subtitles or the viewer chose. One that failed gives way to the next.
    private func chooseAutomatically() {
        guard automatic, let best = bestAutomaticEntry, best.document != nil, selected != best.id else { return }
        if let list = SubtitlePriorityList.automatic(), let file = best.priority {
            if case .off? = SubtitleChoice.preference(for: scope, source: source) { return }
            guard list.prefersFile(file, over: embedded) else { return }
            choose(best.id, in: .primary, ranked: true)
            return
        }
        let active = generation
        Task {
            guard await self.nativeShowing() != true, self.generation == active, self.automatic, self.selected == nil,
                  self.bestAutomaticEntry?.id == best.id else { return }
            self.choose(best.id, in: .primary)
        }
    }

    /// The first of the source's files, or the first in the language last picked here (#6818), else the one the
    /// viewer's saved subtitle priority picks (#8289).
    private var bestAutomaticEntry: Entry? {
        let offered = entries.filter { entry in
            guard !entry.imported, !isStreamed(entry), entry.id != secondarySelected else { return false }
            if case .failed = entry.state { return false }
            return true
        }
        if let list = SubtitlePriorityList.automatic() {
            let ready = offered.compactMap { entry in entry.priority.map { (entry, $0) } }
            return list.best(ready, descriptor: { $0.1 }).map { ready[$0].0 }
        }
        if let preferredLanguage, let same = offered.first(where: { TrackLanguage.related($0.language, preferredLanguage) }) { return same }
        return offered.first
    }

    private func isStreamed(_ entry: Entry) -> Bool {
        guard !entry.imported, let source = entry.sourceURL ?? entry.subtitle?.url else { return false }
        return streamedSources.contains(source)
    }

    /// The generated track came or grew (`GeneratedSubtitles`): listed under its name, chosen when `select`. A slot that
    /// shows it draws the new lines from now on, and its translation goes on rather than starting over.
    func generated(_ id: String, name: String, document: SubtitleDocument?, select: Bool) {
        let entry = Entry(id: id, name: name, imported: true, state: document.map { .ready($0) } ?? .loading)
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index] = entry } else { entries.append(entry) }
        if select {
            _ = intendSelection(in: .primary)
            choose(id, in: .primary)
            return
        }
        for slot in [Slot.primary, .secondary] where selected(in: slot) == id {
            if let document, let renderer = renderer(in: slot), renderer.document?.id == id { renderer.grow(document) } else { show(in: slot) }
        }
    }

    /// The overlay that draws a slot's subtitles.
    func renderer(in slot: Slot) -> SubtitleCues? { slot == .primary ? cues : secondaryCues }

    private func show(in slot: Slot) {
        let renderer = slot == .primary ? cues : secondaryCues
        renderer?.show(document(in: slot), timing: timing(in: slot), at: player?.currentTime().seconds)
        changed()
    }

    /// Whether an engine's own subtitles show now, asked of the session (`MPVPlayback.selectedSubtitle`):
    /// nil while AVPlayer plays, where the item answers below. Set by the session.
    @ObservationIgnored var engineNativeShowing: (() -> Bool?)?

    /// Whether the item shows one of its own subtitles now; nil when it has none.
    private func nativeShowing() async -> Bool? {
        // mpv/AetherEngine: the AVPlayer item is empty, so it always answered nil and a source's file
        // came on over the embedded track already showing, turning it off.
        if let showing = engineNativeShowing?() { return showing }
        guard let item = player?.currentItem, let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return nil }
        return item.currentMediaSelection.selectedMediaOption(in: group).map { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) } ?? false
    }

    /// The item's own subtitles off, so the two don't show at once.
    private func nativeOff() async {
        guard let item = player?.currentItem, let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
              player?.currentItem === item, selected != nil, group.allowsEmptySelection, item.currentMediaSelection.selectedMediaOption(in: group) != nil else { return }
        item.select(nil, in: group)
    }

    nonisolated private static func fetch(_ subtitle: ExternalSubtitle, headers: [String: String], video: String?) async -> Result<[SubtitleDocument], Error> {
        do { return .success(try await SubtitleDocument.loadAll(subtitle, headers: headers, video: video)) } catch { return .failure(error) }
    }

    nonisolated private static func fetch(_ candidate: SubtitleCandidate, from source: SubtitleSearchSource) async -> Result<[SubtitleDocument], Error> {
        do { return .success([try await SubtitleSearch.shared.download(candidate, from: source)]) } catch { return .failure(error) }
    }

    nonisolated private static func fetch(address url: URL, video: String?) async -> Result<[SubtitleDocument], Error> {
        do { return .success(try await SubtitleDocument.loadAll(address: url, video: video)) } catch { return .failure(error) }
    }

    /// The kinds of file the import panels offer: subtitle files and ZIP archives of them.
    static let types: [UTType] = ["srt", "vtt", "ass", "ssa"].compactMap { UTType(filenameExtension: $0) } + [.zip, .plainText]
    static func handles(_ url: URL) -> Bool { ["srt", "vtt", "ass", "ssa", "zip"].contains(url.pathExtension.lowercased()) }
    static let driveCopyNote = "The drive plays only a compressed copy of this video for this account, without its own subtitles. Use Search Online to add some."
}


#if !os(tvOS)
/// The secondary subtitle choices share the player's loaded files and leave the primary choice independent.
struct SecondarySubtitlePicker: View {
    let session: PlaybackSession

    var body: some View {
        Toggle(L10n.text("Off"), isOn: Binding(
            get: { session.secondarySubtitleTrack == nil && session.externalSubtitles.secondarySelected == nil },
            set: { if $0 { session.chooseSecondarySubtitleTrack(nil) } }
        ))
        .settingsSwitch()
        ForEach(session.secondarySubtitleTracks) { track in
            Toggle(track.title, isOn: Binding(
                get: { session.secondarySubtitleTrack == track.id },
                set: { session.chooseSecondarySubtitleTrack($0 ? track.id : nil) }
            ))
            .settingsSwitch()
        }
    }
}

/// The subtitle-file part of the player's Subtitles menu, on iPhone, iPad and Mac: the files, adding one, and the
/// chosen one's encoding, frame rate and timing.
struct ExternalSubtitleMenu: View {
    let subtitles: ExternalSubtitles
    var slot: ExternalSubtitles.Slot = .primary
    var hasEmbeddedSelection = false
    let addFile: () -> Void
    let addAddress: () -> Void
    let searchOnline: () -> Void
    /// Over the set's first group, where no track picker above it has named the set already (#10514).
    var heading: String?

    var body: some View {
        let timing = subtitles.timing(in: slot)
        let entries = subtitles.entries(in: slot)
        if !entries.isEmpty {
            Section(heading ?? L10n.text("Subtitle Files")) {
                ForEach(entries) { entry in
                    switch entry.state {
                    case .ready:
                        Toggle(entry.title, isOn: Binding(get: { subtitles.selected(in: slot) == entry.id }, set: { subtitles.select($0 ? entry.id : nil, in: slot) }))
                            .settingsSwitch()
                    case .loading:
                        Text(L10n.text("%@ (loading)", entry.title))
                    case .failed(let reason):
                        if entry.canRetry {
                            Button(L10n.text("%@: Try Again", entry.title)) { subtitles.retry(entry.id, in: slot) }
                        }
                        Text(reason)
                    }
                }
            }
        }
        let first = entries.isEmpty ? heading : nil
        if AssistantSubtitles.isAvailable {
            if let renderer = subtitles.renderer(in: slot), renderer.canTranslate {
                AssistantSubtitleToggle(subtitles: subtitles, renderer: renderer, heading: first)
            } else {
                // Shown, off, with what it needs, so it can be found before a subtitle is on (#3945).
                Section {
                    let engine = SubtitleTranslationEngine.current ?? .assistant
                    Toggle(isOn: .constant(false)) { Label(engine.toggleTitle, systemImage: engine == .onDevice ? "translate" : "sparkles") }
                        .settingsSwitch()
                        .disabled(true)
                    Text(L10n.text(hasEmbeddedSelection
                                   ? "Subtitles the video draws itself can't be translated. Search online or add a subtitle file."
                                   : "Turn on a subtitle to translate it."))
                } header: {
                    if let first { Text(first) }
                }
            }
        }
        if slot == .primary, subtitles.generated.isOffered {
            GeneratedSubtitleItems(generated: subtitles.generated)
        }
        Section {
            Button(L10n.text("Search Online…"), action: searchOnline)
            Button(L10n.text("Add Subtitle File…"), action: addFile)
            Button(L10n.text("Add Subtitles from Address…"), action: addAddress)
        } header: {
            if let first, !AssistantSubtitles.isAvailable { Text(first) }
        }
        if let document = subtitles.document(in: slot) {
            Section {
                if document.format.isStyled && !ASSRenderer.isAvailable {
                    Text(L10n.text("ASS styling and effects show as plain text."))
                }
                Menu(L10n.text("Text Encoding")) {
                    Picker(L10n.text("Text Encoding"), selection: Binding(get: { document.encoding }, set: { subtitles.read(as: $0, in: slot) })) {
                        ForEach(SubtitleEncoding.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
            }
        }
        if subtitles.document(in: slot) != nil || hasEmbeddedSelection {
            Section {
                Menu(L10n.text("Frame Rate")) {
                    Picker(L10n.text("Frame Rate"), selection: Binding(get: { timing.rate?.id ?? "" },
                                                                     set: { id in subtitles.setTiming(SubtitleTiming(delay: subtitles.timing(in: slot).delay, scale: SubtitleTiming.rates.first { $0.id == id }?.scale ?? 1), in: slot) })) {
                        Text(L10n.text("As Made")).tag("")
                        ForEach(SubtitleTiming.rates) { Text(L10n.text("%@ fps", $0.title)).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                }
                // The primary file's timing is in Subtitle & Sound Sync (`SyncPanel`); the second line keeps its steps.
                if slot == .secondary { ExternalSubtitleDelayMenu(subtitles: subtitles, slot: slot) }
            }
        }
    }
}

/// Translate on Device or with Assistant for the file or track a slot draws, with what the translation is doing under
/// it, and the engine to use where both can.
struct AssistantSubtitleToggle: View {
    let subtitles: ExternalSubtitles
    let renderer: SubtitleCues
    var heading: String?
    var body: some View {
        let engine = SubtitleTranslationEngine.current ?? .assistant
        Section {
            Toggle(isOn: Binding(get: { renderer.translates }, set: { renderer.setTranslates($0) })) {
                Label(engine.toggleTitle, systemImage: engine == .onDevice ? "translate" : "sparkles")
            }
            .settingsSwitch()
            .accessibilityIdentifier("player.subtitles.translate")
            if renderer.translates, let status = AssistantSubtitles.status(renderer.translationState) {
                Text(status)
            }
            if SubtitleTranslationEngine.onDeviceAvailable, SubtitleTranslationEngine.assistantAvailable {
                Menu(L10n.text("Translation Engine")) {
                    Picker(L10n.text("Translation Engine"), selection: Binding(get: { engine }, set: choose)) {
                        ForEach(SubtitleTranslationEngine.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
            }
        } header: {
            if let heading { Text(heading) }
        }
    }

    /// Both subtitles go on translating with the engine chosen.
    private func choose(_ engine: SubtitleTranslationEngine) {
        SubtitleTranslationEngine.choose(engine)
        for slot in [ExternalSubtitles.Slot.primary, .secondary] { subtitles.renderer(in: slot)?.restartTranslation() }
    }
}

private extension View {
    /// A step in a delay menu leaves the menu open, so several taps make one adjustment (#6243). The Mac has no such
    /// behavior: its menus close on a click.
    @ViewBuilder func keepsMenuOpen() -> some View {
        #if os(macOS)
        self
        #else
        menuActionDismissBehavior(.disabled)
        #endif
    }
}

/// The chosen file's timing: a tenth of a second at a time, earlier as well as later. Stepping usually
/// takes several taps, so the menu stays open (#6243).
struct ExternalSubtitleDelayMenu: View {
    let subtitles: ExternalSubtitles
    var slot: ExternalSubtitles.Slot = .primary
    private var timing: SubtitleTiming { subtitles.timing(in: slot) }
    var body: some View {
        Menu(L10n.text("Subtitle Delay")) {
            Text(timing.title)
            Button(String(format: "%+.1f s", -SubtitleTiming.step)) { shift(-SubtitleTiming.step) }
                .disabled(timing.delay <= SubtitleTiming.delays.lowerBound)
                .keepsMenuOpen()
            Button(String(format: "%+.1f s", SubtitleTiming.step)) { shift(SubtitleTiming.step) }
                .disabled(timing.delay >= SubtitleTiming.delays.upperBound)
                .keepsMenuOpen()
            if !timing.isIdentity {
                Button(L10n.text("Reset")) { subtitles.setTiming(SubtitleTiming(), in: slot) }
                    .keepsMenuOpen()
            }
        }
    }
    private func shift(_ seconds: Double) {
        subtitles.setTiming(SubtitleTiming(delay: timing.delay + seconds, scale: timing.scale), in: slot)
    }
}

/// Asks for a subtitle file's address.
struct SubtitleAddressPrompt: ViewModifier {
    @Binding var isPresented: Bool
    let subtitles: ExternalSubtitles
    var slot: ExternalSubtitles.Slot = .primary
    @State private var address = ""
    func body(content: Content) -> some View {
        content
            .alert(slot == .secondary ? L10n.text("Add Secondary Subtitles from Address") : L10n.text("Add Subtitles from Address"), isPresented: $isPresented) {
                TextField("https://…", text: $address)
                    #if os(iOS)
                    .keyboardType(.URL).textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                Button(L10n.text("Cancel"), role: .cancel) { address = "" }
                Button(L10n.text("Add")) { subtitles.add(address: address, to: slot); address = "" }
            } message: {
                Text(L10n.text("An SRT, WebVTT or ASS file, or a ZIP archive of them, up to 8 MB."))
            }
            .alert(L10n.text("Subtitles Not Added"), isPresented: Binding(get: { subtitles.importFailure != nil }, set: { if !$0 { subtitles.importFailure = nil } })) {
                Button(L10n.text("OK"), role: .cancel) { subtitles.importFailure = nil }
            } message: {
                Text(subtitles.importFailure ?? "")
            }
    }
}

extension View {
    /// The file panel and address prompt that add subtitles to the playing video.
    func subtitleImport(files: Binding<Bool>, address: Binding<Bool>, search: Binding<Bool>, subtitles: ExternalSubtitles, slot: ExternalSubtitles.Slot = .primary) -> some View {
        fileImporter(isPresented: files, allowedContentTypes: ExternalSubtitles.types) { result in
            if case .success(let url) = result { subtitles.add(file: url, to: slot) }
        }
        .modifier(SubtitleAddressPrompt(isPresented: address, subtitles: subtitles, slot: slot))
        .sheet(isPresented: search) { SubtitleSearchSheet(subtitles: subtitles, slot: slot) }
        .sheet(isPresented: Binding(get: { subtitles.generated.showsSheet }, set: { subtitles.generated.showsSheet = $0 })) {
            GenerateSubtitlesSheet(subtitles: subtitles)
        }
    }
}
#endif
