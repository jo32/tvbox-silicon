import SwiftUI
import TVCore

// Watch Together: people in one room see who is there, talk, and watch a title at the same moment. The room
// (Services/watch-room) knows only what the title is called; each device finds it in its own viewer's sources and plays it
// from there, or for a guest who doesn't have it, from the subscription the host lends the room. The lobby is App/WatchTogetherLobby.swift, the faces and words over the picture
// App/WatchTogetherPlayer.swift, SharePlay App/WatchTogetherSharePlay.swift.

/// The title as it is in one of the viewer's own sources.
struct WatchCopy {
    let client: CatalogClient
    let video: Video
    var episode: Episode
    /// From the host's subscription, lent for this room.
    var isLent = false
    var sourceName: String { SourceLabel(client.site.name).text }
    /// The episodes to choose from: the line playing.
    var line: [Episode] { video.episodes.filter { $0.flag == episode.flag } }
}

/// The room's live channel in the viewer's own playlists, with the list it is in.
struct WatchStation {
    var channel: Channel
    let lineup: LiveLineup
    var guide: LiveGuide?
    var source: LiveSource?
    /// From the host's subscription, lent for this room.
    var isLent = false
}

@MainActor @Observable final class WatchTogether {
    static let shared = WatchTogether()

    enum Stage: Equatable {
        /// Not in a room.
        case none
        /// A room needs a Yingxia account: the lobby asks for it, then carries on.
        case signIn
        case opening
        case room
        case failed(WatchRoomService.Failure)
    }
    /// Finding the title in the viewer's own sources.
    enum Finding: Equatable { case looking, ready, missing, noSources }
    /// What is said in the room, with who came and went between the messages.
    enum Line: Identifiable, Equatable {
        case message(WatchMessage)
        case note(id: UUID, text: String)
        var id: String {
            switch self {
            case .message(let message): "m\(message.id)"
            case .note(let id, _): id.uuidString
            }
        }
    }
    struct Wave: Identifiable, Equatable { let id = UUID(); let by: String; let reaction: WatchReaction; let lean = Double.random(in: -1...1) }

    private(set) var stage = Stage.none
    var followsAudio = false { didSet { if !followsAudio { audioOverride.restore() } } }
    var followsSubtitles = false { didSet { if !followsSubtitles { subtitleOverride.restore() } } }
    @ObservationIgnored private let audioOverride = RoomTrackOverride()
    @ObservationIgnored private let subtitleOverride = RoomTrackOverride()
    @ObservationIgnored private var publishedTracks: WatchTracks?
    private(set) var room: WatchRoom?
    private(set) var you = ""
    private(set) var reconnecting = false
    /// The lobby is on screen. `WatchLobbyPresenter` puts it there.
    private(set) var showsLobby = false
    /// 3, 2, 1; 0 while the screen goes dark and the player opens; nil otherwise.
    private(set) var countdown: Int?
    private(set) var finding = Finding.looking
    private(set) var copy: WatchCopy?
    /// For a room that watches live TV.
    private(set) var station: WatchStation?
    var hasCopy: Bool { title?.isLive == true ? station != nil : copy != nil }
    /// The title's search across the viewer's sources, for choosing another copy.
    private(set) var sources: DiscoverSources?
    private(set) var playError: String?
    private(set) var lines: [Line] = []
    /// Said moments ago: over the picture, and above the speaker in the lobby.
    private(set) var fresh: [WatchMessage] = []
    private(set) var waves: [Wave] = []
    /// Who came in a moment ago, for the ring around their seat.
    private(set) var arrivals: Set<String> = []
    /// Words that came while the chat was closed in the player.
    private(set) var unread = 0
    var chatOpen = false { didSet { if chatOpen { unread = 0 } } }
    /// People this viewer doesn't want to read. Only here, and only for this room.
    private(set) var muted: Set<String> = []
    /// The one title being shown while no room is open yet.
    private(set) var wanted: WatchTitle?
    /// Seconds this viewer's copy runs ahead of the others'.
    private(set) var ahead = 0.0
    /// Lined up before, per title: kept on this device for the next room of the same title.
    @ObservationIgnored private var aheadMemory = WatchAheadMemory.decoded(from: UserDefaults.standard.data(forKey: WatchTogether.aheadKey))
    private static let aheadKey = "watchTogether.aheadByTitle"
    /// Said in the player for a moment: "Alex paused".
    private(set) var notice: String?
    /// Who the host is about to lend their source to, asked in the lobby or in the player.
    struct LoanQuestion { let person: WatchPerson; let inPlayer: Bool }
    var asksToLend: LoanQuestion?
    /// The host's source is being opened.
    private(set) var borrowing = false
    private(set) var borrowFailed = false

    @ObservationIgnored private var connection: WatchConnection?
    @ObservationIgnored private(set) weak var store: Store?
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var noticeEnds: Task<Void, Never>?
    @ObservationIgnored private var entry: Entry?
    @ObservationIgnored private var sync = WatchSync()
    @ObservationIgnored private var status = WatchPerson.Status.choosing
    @ObservationIgnored private var bufferingSince: Date?
    @ObservationIgnored private var ended = false
    /// The room's video is in this device's player.
    @ObservationIgnored private var inPlayer = false
    /// Where the host was when they made a room of what they were watching.
    @ObservationIgnored private var from = 0.0
    /// Whose source this viewer said yes to, in this room: another title there needs no second answer.
    @ObservationIgnored private var lender: String?
    @ObservationIgnored private var loan: (address: String, config: Subscription, isLent: Bool)?
    /// What the room was last told, or told that it can't have.
    @ObservationIgnored private var saidUnshareable = false
    @ObservationIgnored private var saidMissing: Set<String> = []
    /// The subscription the host said yes to: another one needs its own.
    @ObservationIgnored private var agreed: String?
    private enum Entry { case new, code(String, pass: String?) }

    // MARK: Who

    var title: WatchTitle? { room?.title ?? wanted }
    var isHost: Bool { room?.host == you }
    var controls: Bool { isHost || room?.locked == false }
    var people: [WatchPerson] { room?.seated ?? [] }
    var others: [WatchPerson] { people.filter { $0.id != you } }
    var inRoom: Bool { room != nil }
    func person(_ id: String) -> WatchPerson? { room?.people.first { $0.id == id } }
    var host: WatchPerson? { room.flatMap { person($0.host) } }
    static func name(_ person: WatchPerson) -> String { name(person.name) }
    static func name(_ name: String) -> String { name.isEmpty ? L10n.text("Yingxia Viewer") : name }
    /// Someone is at the picture already.
    var someoneWatches: Bool { others.contains { [.watching, .paused, .buffering].contains($0.status) && !$0.isAway } }

    /// This device's seat: the same person's phone and Apple TV are two.
    private static let device: String = {
        let key = "watchTogether.device"
        if let kept = UserDefaults.standard.string(forKey: key) { return kept }
        let new = UUID().uuidString
        UserDefaults.standard.set(new, forKey: key)
        return new
    }()
    private static var session: String? {
        #if DEBUG
        // `-qaWatchName Ann`: signed in as Ann at Services/watch-room/test/serve.mjs.
        if let name = UserDefaults.standard.string(forKey: "qaWatchName") { return "viewer-\(name)-0123456789abcdef" }
        #endif
        return AccountKeychain.token()
    }

    // MARK: Coming and going

    /// Watch Together on a title's page. `copy`: the page's own, when it plays from a source already.
    func open(_ title: WatchTitle, copy: WatchCopy?, store: Store) {
        self.store = store
        if let room, stage == .room {
            // The room already watches it, or this copy is the one the viewer went looking for.
            if let copy, finding == .missing || room.title.name == title.name || (room.title.tmdb != nil && room.title.tmdb == title.tmdb) {
                adopt(copy)
            } else if controls, !someoneWatches, !room.started {
                self.copy = copy
                change(to: title)
            }
            return show()
        }
        wanted = title
        self.copy = copy
        restoreAhead(for: title)
        begin(.new)
    }

    /// Watch Together on a live channel.
    func open(_ station: WatchStation, store: Store) {
        self.store = store
        let title = WatchTitle(station.channel)
        if let room, stage == .room {
            if room.title.isChannel(station.channel) { self.station = station; found(.ready) }
            else if controls { self.station = station; change(to: title) }
            return show()
        }
        wanted = title
        self.station = station
        restoreAhead(for: title)
        begin(.new)
    }

    /// Watch Together in the player: a room for what is playing, from where it is. In a room already, its chat.
    func open(playing channel: Channel, at position: Double, store: Store) {
        if covers(channel) { chatOpen = true; return }
        self.store = store
        if channel.historyContext == nil {
            guard channel.replay == nil else { return }
            let lineup = store.openLineup(for: channel) ?? LiveLineup(title: channel.group, channels: [channel])
            open(WatchStation(channel: channel, lineup: lineup, guide: store.liveGuide, source: store.liveSources.first { $0.id == store.liveLineupSource }), store: store)
        } else if let catalog = store.catalog(for: channel), let episode = channel.historyContext?.episode(in: catalog.video.episodes) {
            let copy = WatchCopy(client: catalog.client, video: catalog.video, episode: episode)
            open(WatchTitle(catalog.video, details: nil).at(episode, in: catalog.video), copy: copy, store: store)
            from = position
        }
    }
    /// Whether the player can offer it: a catalog title or a live channel, not a file of the viewer's own.
    func offers(_ channel: Channel, store: Store) -> Bool {
        channel.historyContext == nil ? channel.replay == nil && (store.openLineup(for: channel) != nil || LiveCatalog.isRoomAddress(channel.url)) : store.catalog(for: channel) != nil
    }

    /// A link, a typed code, or a call with the host (`pass`).
    func join(_ code: String, pass: String? = nil, store: Store) {
        self.store = store
        if room?.code == code { return show() }
        if room != nil { leave(closing: false) }
        wanted = nil; copy = nil; station = nil
        begin(.code(code, pass: pass))
    }

    func retry() { if let entry { begin(entry) } }

    private func begin(_ entry: Entry) {
        self.entry = entry
        show()
        opening?.cancel()
        var way: WatchEntry?
        if let session = Self.session { way = .session(session) }
        else if case .code(_, let pass?) = entry { way = .guest(pass: pass, name: Self.deviceName) }
        guard let way else { stage = .signIn; return }
        stage = .opening
        opening = Task {
            do {
                let code: String
                switch entry {
                case .code(let given, _): code = given
                case .new:
                    guard let wanted, case .session(let session) = way else { return }
                    code = try await WatchRoomService.create(wanted, session: session, device: Self.device).code
                    guard !Task.isCancelled else { return }
                    self.entry = .code(code, pass: nil)
                }
                connect(code, way)
            } catch let failure as WatchRoomService.Failure {
                if !Task.isCancelled { fail(failure) }
            } catch { /* cancelled */ }
        }
    }

    private func fail(_ failure: WatchRoomService.Failure) {
        resetTracks(leaving: true)
        connection?.leave(); connection = nil
        room = nil
        if usesLent {
            search?.cancel(); starting?.cancel()
            copy = nil; station = nil; loan = nil; lender = nil
            if inPlayer { store?.playing = nil }
        }
        stage = failure == .signedOut ? .signIn : .failed(failure)
        if store?.playing == nil { show() }
    }

    private func connect(_ code: String, _ way: WatchEntry) {
        connection?.leave()
        let connection = WatchConnection(code: code, entry: way, device: Self.device)
        self.connection = connection
        connection.onEvent = { [weak self] in self?.heard($0) }
        connection.onState = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed(let failure): fail(failure)
            case .reconnecting: reconnecting = true
            case .connected: reconnecting = false
            case .connecting: break
            }
        }
        connection.start()
    }

    /// Someone signed in while the lobby waited for it.
    func signedIn() { if stage == .signIn { retry() } }
    /// The app came to the front again.
    func wake() { connection?.wake() }

    func leave(closing: Bool = true) {
        resetTracks(leaving: true)
        let givesBack = usesLent && inPlayer
        opening?.cancel(); search?.cancel(); starting?.cancel()
        connection?.leave(); connection = nil
        sources?.stop(); sources = nil
        WatchSharePlay.shared.end(everyone: isHost && others.isEmpty)
        if closing { hide() }
        stage = .none; room = nil; you = ""; copy = nil; station = nil; from = 0; wanted = nil; entry = nil; countdown = nil; reconnecting = false
        lines = []; fresh = []; waves = []; arrivals = []; muted = []; unread = 0; chatOpen = false; playError = nil; notice = nil
        finding = .looking; status = .choosing; ahead = 0; sync = WatchSync(); ended = false
        lender = nil; loan = nil; borrowing = false; borrowFailed = false; saidUnshareable = false; saidMissing = []; agreed = nil; asksToLend = nil
        // What was lent goes with the room.
        if givesBack { store?.playing = nil }
    }

    func show() {
        guard !showsLobby else { return }
        showsLobby = true
        #if os(macOS)
        // The room's film has its own window here and plays on.
        if store?.playing != nil, !inPlayer { store?.playing = nil }
        #else
        // What plays now makes way, the room's own title too: a watch page's video would move into the full-screen player
        // while the lobby is up, and that player took the lobby with it when it went (#11026, #11092).
        if store?.playing != nil { store?.playing = nil }
        #endif
        store?.watchLobbyPresented = true
        #if !os(macOS)
        if let store { WatchLobbyPresenter.shared.present(store) }
        #endif
    }
    /// The lobby goes; the room stays open, with a pill over the page to come back by.
    func hide() {
        guard showsLobby else { return }
        showsLobby = false
        store?.watchLobbyPresented = false
        #if !os(macOS)
        WatchLobbyPresenter.shared.dismiss()
        #endif
        if room == nil, stage != .none { leave(closing: false) }
    }
    /// The lobby was swept away by the system (another window, a sign-out).
    func lobbyGone() {
        showsLobby = false
        store?.watchLobbyPresented = false
    }

    // MARK: What the room says

    private func heard(_ event: WatchEvent) {
        switch event {
        case .hello(let you, let fresh):
            let first = room == nil
            let missedStart = room?.started == false && fresh.started
            let lostLoan = (usesLent || borrowing) && fresh.shared?.lends != true && fresh.people.contains { $0.id == lender }
            self.you = you
            resetTracks(leaving: room?.host != fresh.host && fresh.host == you)
            let titleChanged = room?.title.isSame(as: fresh.title) == false
            withAnimation(ContinuousMotion.settle) { room = fresh; stage = .room }
            restoreAhead(for: fresh.title)
            // Back after a gap: what was said meanwhile, without what is here already.
            let known = Set(lines.map(\.id))
            lines += fresh.messages.filter { !muted.contains($0.by) }.map(Line.message).filter { !known.contains($0.id) }
            sync.roomChanged(at: now)
            asksToLend = nil
            if agreed == nil, isHost, lends, let shared = fresh.shared, shared.lends { agreed = shared.address }
            if first { find(); return }
            if lostLoan { heard(nil, off: true); room?.shared = fresh.shared }
            if titleChanged {
                starting?.cancel(); countdown = nil
                sync.reset(); ended = false
                status = .finding
                follow(fresh.title)
            } else {
                tell(status, always: true)
                share()
            }
            // A snapshot replaces events missed during the gap. Keep deliberate lobby visits intact.
            if missedStart, !inPlayer {
                sync.reset(); ended = false
                if hasCopy { start() }
                else {
                    let pending = search
                    starting = Task {
                        await pending?.value
                        guard !Task.isCancelled, hasCopy, !inPlayer else { return }
                        start()
                    }
                }
            }
        case .people(let people, let host):
            guard let before = room else { return }
            let came = people.filter { person in !before.people.contains { $0.id == person.id } }
            let went = before.people.filter { person in !people.contains { $0.id == person.id } }
            withAnimation(ContinuousMotion.reduced ? .easeInOut(duration: 0.15) : .spring(response: 0.5, dampingFraction: 0.68)) {
                room?.people = people
                room?.host = host
            }
            room?.grants?.removeAll { id in !people.contains { $0.id == id } }
            if host != you { room?.grants = nil; agreed = nil; asksToLend = nil }
            else if let asked = asksToLend, !people.contains(where: { $0.id == asked.person.id }) { asksToLend = nil }
            for person in came { say(L10n.text("%@ joined", Self.name(person))); arrived(person.id) }
            for person in went { say(L10n.text("%@ left the room", Self.name(person))) }
            if before.host != host, let now = people.first(where: { $0.id == host }) {
                resetTracks(leaving: host == you)
                say(host == you ? L10n.text("You're the host now") : L10n.text("%@ is the host now", Self.name(now)))
                share()
            }
            for person in people where person.status == .missing { sayMissing(person) }
        case .start(let play):
            room?.started = true
            room?.play = play
            sync.reset(); ended = false
            start()
        case .play(let play, let seek):
            let before = room?.play
            room?.play = play
            sync.roomChanged(at: now)
            Diagnostics.shared.record(.info, "watch", "room playing=\(play.playing) at=\(Int(play.position)) seek=\(seek) mine=\(play.by == you)")
            guard let by = play.by, by != you, let person = person(by) else { return }
            if seek { flash(L10n.text("%@ moved to %@", Self.name(person), EpisodeSkipSettings.formatTime(play.position))) }
            else if before?.playing != play.playing { flash(play.playing ? L10n.text("%@ pressed Play", Self.name(person)) : L10n.text("%@ paused", Self.name(person))) }
        case .tracks(let tracks):
            room?.tracks = tracks
        case .title(let title, let play):
            resetTracks()
            // Where the last title was says nothing about this one; the room takes it back too, a moment later.
            if let before = room?.title, !title.isLive, before.name != title.name || before.tmdb != title.tmdb || before.season != title.season { room?.shared = nil }
            withAnimation(ContinuousMotion.settle) { room?.title = title }
            room?.play = play
            sync.reset(); ended = false
            restoreAhead(for: title)
            // The room marked everyone but the one who chose it as finding it.
            if play.by != you { status = .finding }
            if let by = play.by, by != you, let person = person(by) { flash(L10n.text("%@ chose %@", Self.name(person), Self.episodeText(title) ?? title.name)) }
            follow(title)
        case .shared(let shared, let off, let grants):
            if let grants { room?.grants = grants }
            heard(shared, off: off)
        case .chat(let message): received(message)
        case .react(let by, let reaction): if !muted.contains(by) { wave(by, reaction) }
        case .lock(let locked):
            withAnimation(ContinuousMotion.rows) { room?.locked = locked }
            say(locked ? L10n.text("Only the host controls playback now") : L10n.text("Everyone can control playback now"))
        }
    }

    var now: Double { connection?.clock.now() ?? Date().timeIntervalSince1970 * 1000 }

    private func say(_ text: String) {
        withAnimation(ContinuousMotion.rows) { lines.append(.note(id: UUID(), text: text)) }
        flash(text)
    }
    private func flash(_ text: String) {
        withAnimation(ContinuousMotion.settle) { notice = text }
        noticeEnds?.cancel()
        noticeEnds = Task {
            try? await Task.sleep(for: .seconds(2.6))
            if !Task.isCancelled { withAnimation(ContinuousMotion.settle) { notice = nil } }
        }
    }
    private func arrived(_ id: String) {
        arrivals.insert(id)
        Task { try? await Task.sleep(for: .seconds(1.6)); arrivals.remove(id) }
    }

    private func received(_ message: WatchMessage) {
        guard !muted.contains(message.by) else { return }
        withAnimation(ContinuousMotion.rows) {
            lines.append(.message(message))
            fresh.append(message)
            if fresh.count > 4 { fresh.removeFirst() }
        }
        if !chatOpen, message.by != you { unread += 1 }
        // Longer words stay longer.
        let stays = min(9, 4.5 + Double(message.text.count) / 14)
        Task {
            try? await Task.sleep(for: .seconds(stays))
            withAnimation(ContinuousMotion.settle) { fresh.removeAll { $0.id == message.id } }
        }
    }

    private func wave(_ by: String, _ reaction: WatchReaction) {
        let wave = Wave(by: by, reaction: reaction)
        // Someone holding the button down is not a snowstorm.
        if waves.count > 24 { waves.removeFirst() }
        waves.append(wave)
        Task { try? await Task.sleep(for: .seconds(2.4)); waves.removeAll { $0.id == wave.id } }
    }

    // MARK: What the viewer does

    func send(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty { connection?.send(.chat(String(words.prefix(WatchRoom.textLimit)))) }
    }
    func react(_ reaction: WatchReaction) {
        connection?.send(.react(reaction))
        // Shown at once here; the room tells only the others.
        wave(you, reaction)
    }
    func setLocked(_ locked: Bool) { connection?.send(.lock(locked)) }
    func makeHost(_ person: WatchPerson) { connection?.send(.host(person.id)) }
    func remove(_ person: WatchPerson) { connection?.send(.remove(person.id)) }
    func mute(_ person: WatchPerson, _ on: Bool) {
        if on { muted.insert(person.id) } else { muted.remove(person.id) }
        withAnimation(ContinuousMotion.rows) {
            lines.removeAll { if case .message(let message) = $0 { muted.contains(message.by) } else { false } }
            fresh.removeAll { muted.contains($0.by) }
        }
    }
    /// This viewer's copy has an intro the others' don't, or the other way round.
    func lineUp(by seconds: Double) {
        ahead = min(600, max(-600, ahead + seconds))
        sync.ahead = ahead
        sync.roomChanged(at: now)
        if let title {
            aheadMemory.remember(ahead, for: title)
            if let data = aheadMemory.encoded() { UserDefaults.standard.set(data, forKey: Self.aheadKey) }
        }
    }
    /// The offset lined up for this title last time; another title, or live, starts at zero.
    private func restoreAhead(for title: WatchTitle?) {
        ahead = title.map { aheadMemory.ahead(for: $0) } ?? 0
        sync.ahead = ahead
    }

    /// The host's Play: everyone sees the countdown.
    func begin() {
        guard isHost, hasCopy else { return }
        playError = nil
        connection?.send(.start(position: from))
        from = 0
    }

    /// In a room that plays already: to where everyone is.
    func watch() {
        guard let room, hasCopy else { return }
        playError = nil
        // Nobody is there, so it stood still: pressing Play means playing.
        if !room.title.isLive, !room.play.playing, !someoneWatches, controls { tellPlay(playing: true, position: room.play.position, seek: false) }
        starting?.cancel()
        withAnimation(ContinuousMotion.settle) { countdown = 0 }
        starting = Task { await openPlayer() }
    }

    private func change(to title: WatchTitle) {
        restoreAhead(for: title)
        connection?.send(.title(title))
    }
    /// An episode picked in the lobby.
    func choose(_ episode: Episode) {
        guard var copy, let room else { return }
        copy.episode = episode
        self.copy = copy
        let title = room.title.at(episode, in: copy.video)
        if !title.isSame(as: room.title) { change(to: title) }
    }

    // MARK: The viewer's own copy

    /// A copy from a page the viewer opened, or from another source picked in the lobby.
    private func adopt(_ copy: WatchCopy) {
        guard let room else { return }
        var copy = copy
        if let episode = room.title.episode(in: copy.line) ?? room.title.episode(in: copy.video.episodes) { copy.episode = episode }
        search?.cancel(); sources?.stop()
        self.copy = copy
        playError = nil
        found(.ready)
    }

    func choose(_ candidate: SourceTitleMatch.Candidate) {
        guard let store, let title = room?.title else { return }
        search?.cancel()
        playError = nil
        withAnimation(ContinuousMotion.settle) { finding = .looking }
        tell(.finding)
        search = Task {
            guard let config = store.subscription, let copy = await open(candidate, title, config) else {
                guard !Task.isCancelled else { return }
                // The copy in hand still plays: only the other one couldn't be opened.
                if self.copy != nil { playError = L10n.text("Couldn’t open “%@”.", SourceLabel(candidate.site.name).text); found(.ready) }
                else { found(.missing) }
                return
            }
            if !Task.isCancelled { self.copy = copy; found(.ready) }
        }
    }

    private func found(_ result: Finding) {
        withAnimation(ContinuousMotion.settle) { finding = result }
        // Chosen on Discover without an episode: the room says which one it is as soon as the host's copy does.
        if result == .ready, let room, let copy, isHost, !room.started, room.title.episode == nil, room.title.episodeName == nil, copy.line.count > 1 {
            change(to: room.title.at(copy.episode, in: copy.video))
        }
        if result == .ready { share() }
        if store?.playing == nil || result != .ready { tell(result == .ready ? .ready : result == .looking ? .finding : .missing) }
    }

    /// Looks for the room's title in the viewer's sources, as Discover's title page does: the copy at hand, the best match,
    /// then the others until one has the episode.
    func find() {
        guard let title = room?.title, let store else { return }
        search?.cancel()
        playError = nil
        if title.isLive { return findStation(title) }
        if var copy, let episode = matchingEpisode(title, in: copy), wanted == nil || wanted?.name == title.name || wanted?.tmdb == title.tmdb {
            if (!isHost && episode.flag != copy.episode.flag) || !title.isSame(as: title.at(copy.episode, in: copy.video)) {
                copy.episode = episode
                self.copy = copy
            }
            return found(.ready)
        }
        copy = nil
        found(.looking)
        search = Task {
            for _ in 0..<40 where store.subscription == nil { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            guard let config = store.subscription else { return notFound(.noSources) }
            // On Bilibili the host says which one it is: no search by name, which finds other people's videos.
            if let id = room?.shared?.bilibili {
                if let site = config.sites.first(where: \.isBilibili), let copy = await openBilibili(id, site, title, config) {
                    guard !Task.isCancelled else { return }
                    self.copy = copy
                    return found(.ready)
                }
                guard !Task.isCancelled else { return }
                // A film or a show may be in another source of the viewer's; someone's video is nowhere else.
                if BilibiliAPI.isVideo(id) { return notFound(.missing) }
            }
            let series = title.kind == "tv" || (title.kind == nil && title.episode != nil)
            // A title TMDB doesn't know still needs an ID of its own: below zero, where TMDB has none.
            let id = title.tmdb ?? -Int(title.name.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value } >> 1) - 1
            let sources = DiscoverSources.of(TMDBCatalog.Item(id: id, mediaType: series ? .tv : .movie, name: title.name, originalName: title.original ?? title.name,
                                                              year: title.year, overview: "", poster: title.poster, backdrop: title.backdrop, rating: nil, genreIDs: []))
            self.sources = sources
            sources.start(store)
            defer { sources.stop() }
            var tried = Set<String>()
            while !Task.isCancelled {
                let best = SourceTitleMatch.pick(matches: sources.matches, chosen: sources.chosen, season: title.season, finished: sources.finished, pickedByViewer: false)
                let next = best.flatMap { tried.contains($0.id) ? nil : $0 } ?? (best != nil || sources.finished ? sources.matches.first { !tried.contains($0.id) } : nil)
                if let next {
                    tried.insert(next.id)
                    if let copy = await open(next, title, config) {
                        guard !Task.isCancelled else { return }
                        self.copy = copy
                        return found(.ready)
                    }
                } else if sources.finished {
                    return notFound(.missing)
                } else {
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
        }
    }

    /// A live channel by its name: in the list watched last, the favorites and the recent channels, then in each of the
    /// viewer's playlists, as opening them would.
    private func findStation(_ title: WatchTitle) {
        guard let store else { return }
        copy = nil
        if let station, title.isChannel(station.channel) { return found(.ready) }
        station = nil
        func pick(_ lineup: LiveLineup, _ source: LiveSource? = nil, _ guide: LiveGuide? = nil) -> Bool {
            guard let channel = lineup.channels.first(where: title.isChannel) else { return false }
            station = WatchStation(channel: channel, lineup: lineup, guide: guide, source: source)
            found(.ready)
            return true
        }
        if let address = title.room.flatMap(URL.init(string:)) {
            let channel = Channel(name: title.name, url: address)
            guard LiveCatalog.isRoom(address) else { return found(.missing) }
            _ = pick(LiveLineup(title: title.name, channels: [channel], isRooms: true))
            return
        }
        if let base = store.liveBase, pick(base.lineup, base.source, base.guide) { return }
        for shelf in Store.LiveShelf.allCases where pick(LiveLineup(title: shelf.title, channels: store.channels(on: shelf))) { return }
        found(.looking)
        search = Task {
            for _ in 0..<40 where store.subscription == nil { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            let playlists = store.liveSources.filter { !$0.isBuiltIn }
            guard !playlists.isEmpty else { return notFound(.noSources) }
            let lineup = await withTaskGroup(of: (LiveSource, [Channel])?.self) { group -> (LiveSource, [Channel])? in
                var waiting = playlists.makeIterator()
                func ask() {
                    guard let source = waiting.next() else { return }
                    group.addTask { (try? await HTTPClient().playlist(source)).map { (source, $0.channels) } }
                }
                for _ in 0..<3 { ask() }
                for await answer in group {
                    if let answer, answer.1.contains(where: title.isChannel) { group.cancelAll(); return answer }
                    ask()
                }
                return nil
            }
            guard !Task.isCancelled else { return }
            if let (source, channels) = lineup, pick(LiveLineup(title: source.name, channels: channels), source) { return }
            notFound(.missing)
        }
    }

    /// Only the viewer's own subscriptions may ask for their drive sign-ins. Xunlei lines
    /// can play without an account outside CatPawOpen, as in CloudDrive.canAutoPlay.
    private func choices(_ title: WatchTitle, in video: Video, lent: Bool = false) -> [Episode] {
        if isHost { return title.episode(in: video.episodes).map { [$0] } ?? [] }
        var accounts: CloudDriveAccounts?
        return title.guestEpisodes(in: video.episodes, lent: lent) { drive in
            if accounts == nil { accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts() }
            guard let accounts, let provider = CloudProvider(rawValue: drive.rawValue) else { return false }
            return provider.isSignedIn(accounts)
        }
    }

    private func matchingEpisode(_ title: WatchTitle, in copy: WatchCopy) -> Episode? {
        if isHost || copy.client.site.isBilibili {
            return title.episode(in: copy.line) ?? title.episode(in: copy.video.episodes)
        }
        let available = choices(title, in: copy.video, lent: copy.isLent)
        return available.first { $0.flag == copy.episode.flag } ?? available.first
    }

    private func open(_ candidate: SourceTitleMatch.Candidate, _ title: WatchTitle, _ config: Subscription) async -> WatchCopy? {
        let client = CatalogClient(site: candidate.site, origin: config.origin, jarURL: config.spiderURL)
        guard let video = try? await AgentToolKit.withTimeout(20, "Opening the title", { try await client.detail(candidate.video.id) }),
              let episode = choices(title, in: video).first else { return nil }
        return WatchCopy(client: client, video: video, episode: episode)
    }

    private func openBilibili(_ id: String, _ site: Site, _ title: WatchTitle, _ config: Subscription) async -> WatchCopy? {
        let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL).applying(config)
        do {
            let video = try await AgentToolKit.withTimeout(30, "Opening the title") { try await client.detail(id) }
            return title.episode(in: video.episodes).map { WatchCopy(client: client, video: video, episode: $0) }
        } catch { Diagnostics.shared.failure("watch", "the room's Bilibili title", error); return nil }
    }

    // MARK: The host's source, lent to the room

    /// Whether what this viewer plays is the host's.
    var usesLent: Bool { title?.isLive == true ? station?.isLent == true : copy?.isLent == true }
    /// Someone whose source this viewer could use here.
    var offers: WatchPerson? { room?.shared.flatMap { $0.lends ? $0.by : nil }.flatMap { $0 == you ? nil : person($0) } }
    /// A channel of the host's: it goes with the room, so nothing keeps it.
    func isLent(_ channel: Channel) -> Bool {
        guard let station, station.isLent, channel.historyContext == nil else { return false }
        return station.channel.id == channel.id || station.lineup.position(of: channel) != nil
    }

    /// Where this viewer's copy is, for the others. Nil for what can't be lent: a drive or a file of their own, a source
    /// of the app's, an address at home, or one lent to them.
    var lendable: WatchShared? {
        guard let store else { return nil }
        func entry(_ fits: (Subscription) -> Bool) -> String? {
            store.subscriptions.first { entry in entry.enabled && store.documents[entry.address].map(fits) == true }?.address
        }
        if title?.isLive == true {
            guard let station, !station.isLent else { return nil }
            let id = station.source?.id ?? station.channel.sourceID
            guard let source = station.source ?? store.liveSources.first(where: { $0.id == id }), !source.isBuiltIn,
                  let address = entry({ $0.lives.contains { $0.url == source.url } }) else { return nil }
            return WatchShared(address: address, list: source.url.absoluteString)
        }
        if let copy, !copy.isLent, copy.client.site.isBilibili {
            return WatchShared(bilibili: copy.video.id, lender: entry { $0.sites.contains(where: \.isBilibili) })
        }
        guard let copy, !copy.isLent, !copy.client.site.isBuiltIn, let address = entry({ $0.origin == copy.client.origin }) else { return nil }
        return WatchShared(address: address, site: copy.client.site.sourceKey, video: copy.video.id)
    }

    /// Someone has the host's source.
    var lends: Bool { room?.grants?.isEmpty == false }
    func lends(to person: WatchPerson) -> Bool { room?.grants?.contains(person.id) == true }
    /// The host can say yes to someone: the room asks who, and this source can be lent.
    var canLend: Bool { isHost && room?.canGrant == true && lendable?.lends == true }

    /// Yes to one person, after what it can cost was said.
    func lend(to person: WatchPerson) {
        guard canLend, let mine = lendable, self.person(person.id) != nil else { return }
        agreed = mine.address
        connection?.send(.grant(person.id, mine))
        say(L10n.text("%@ can use your source while you're here.", Self.name(person)))
    }
    func takeBack(from person: WatchPerson) {
        guard isHost else { return }
        connection?.send(.grant(person.id, nil))
    }
    func stopLending() {
        guard isHost, lends else { return }
        agreed = nil
        connection?.send(.share(nil))
        room?.grants = []; room?.shared = nil
        share()
    }

    /// The host's app says where the title is, once it has it and whenever that changes: to the people it lends to, and
    /// to everyone which Bilibili title it is, which lends nothing.
    private func share() {
        guard isHost, let room, hasCopy, !usesLent else { return }
        if lends {
            if let mine = lendable, mine.lends, mine.address == agreed {
                if !mine.isSame(as: room.shared) { connection?.send(.share(mine)) }
                return
            }
            say(L10n.text("Your source changed, so it isn't lent any more."))
            return stopLending()
        }
        if title?.isLive != true, let copy, !copy.isLent, copy.client.site.isBilibili, let page = WatchShared(bilibili: copy.video.id, lender: nil), !page.isSame(as: room.shared) {
            connection?.send(.share(page))
        }
    }

    /// The host hears once that someone doesn't have the title, and what can be done.
    private func sayMissing(_ person: WatchPerson) {
        guard isHost, person.id != you, room?.canGrant == true, hasCopy, !lends(to: person), !saidMissing.contains(person.id) else { return }
        if canLend {
            saidMissing.insert(person.id)
            say(L10n.text("%@ doesn't have this title. Choose their picture to lend your source.", Self.name(person)))
        } else if !saidUnshareable, room?.title.room == nil {
            saidUnshareable = true
            say(L10n.text("Your source can't be shared here. Friends need the title in their own sources."))
        }
    }

    private func heard(_ shared: WatchShared?, off: Bool) {
        let before = offers
        withAnimation(ContinuousMotion.settle) { room?.shared = shared }
        if let shared, shared.lends || !(usesLent || borrowing) {
            borrowFailed = false
            // Which Bilibili video it is, from the host: in place of a search by name, and of what that found.
            if let id = shared.bilibili, shared.by != you, !inPlayer, finding != .ready || (BilibiliAPI.isVideo(id) && copy?.video.id != id) {
                copy = nil
                return find()
            }
            // Another title in the source this viewer said yes to.
            if finding == .missing || finding == .noSources, lender == shared.by { borrow(asked: false) }
            return
        }
        // Told only where it is now: what was lent is taken back all the same.
        guard off || shared != nil else { return }
        lender = nil; loan = nil
        guard usesLent || borrowing else { return }
        search?.cancel(); starting?.cancel()
        borrowing = false; countdown = nil; copy = nil; station = nil
        if let before { say(L10n.text("%@ stopped sharing their source", Self.name(before))) }
        if inPlayer { store?.playing = nil }
        find()
    }

    /// Not in the viewer's own sources: the host's, if they said yes to it before.
    private func notFound(_ result: Finding) {
        if let lender, room?.shared?.lends == true, room?.shared?.by == lender { borrow(asked: false) } else { found(result) }
    }

    /// The host's source, for this room. `asked`: the viewer pressed the button.
    func borrow(asked: Bool = true) {
        guard let room, let shared = room.shared, shared.lends, let by = shared.by, by != you, let store else { return }
        lender = by
        let title = room.title
        let none: Finding = finding == .noSources ? .noSources : .missing
        search?.cancel(); sources?.stop()
        playError = nil
        borrowing = true; borrowFailed = false
        found(.looking)
        search = Task {
            var got = false
            do {
                let (config, isLent) = try await loan(shared, store)
                if title.isLive {
                    if let station = await openStation(title, shared, config, isLent), !Task.isCancelled { self.station = station; got = true }
                } else if let site = config.sites.first(where: { $0.sourceKey == shared.site }), !site.isBuiltIn || site.isBilibili && shared.bilibili != nil, let id = shared.video {
                    let client = CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL).applying(config)
                    let video = try await AgentToolKit.withTimeout(40, "Opening the title") { try await client.detail(id) }
                    guard !Task.isCancelled else { return }
                    if let episode = choices(title, in: video, lent: isLent).first {
                        copy = WatchCopy(client: client, video: video, episode: episode, isLent: isLent)
                        got = true
                    } else if title.episode(in: video.episodes) != nil {
                        playError = L10n.text("No playable lines here. Try your own source or ask the host to switch sources.")
                    }
                }
            } catch { Diagnostics.shared.failure("watch", "the host's source", error) }
            guard !Task.isCancelled else { return }
            borrowing = false; borrowFailed = !got
            found(got || hasCopy ? .ready : none)
            // They play already, and this viewer asked to be there.
            if got, asked, self.room?.started == true, !inPlayer { watch() }
        }
    }

    /// Leaves no copy of what was lent in the cache on disk.
    private static let unkept = HTTPClient(session: URLSession(configuration: .ephemeral))
    /// Read into memory for this room; the viewer's own copy when they have the subscription themselves.
    private func loan(_ shared: WatchShared, _ store: Store) async throws -> (Subscription, isLent: Bool) {
        if let loan, loan.address == shared.address { return (loan.config, loan.isLent) }
        let mine = store.subscriptions.filter(\.enabled)
        if mine.contains(where: { $0.address == shared.address }), let own = store.documents[shared.address] { return (own, false) }
        guard let url = WatchShared.url(shared.address) else { throw TVError.invalidURL }
        guard case .subscription(let config) = try await AgentToolKit.withTimeout(40, "Opening the subscription", { try await Self.unkept.subscriptionImport(url, radio: false) }) else { throw TVError.invalidURL }
        try Task.checkCancellation()
        let isLent = !mine.contains { store.documents[$0.address]?.origin == config.origin }
        if isLent { LentSubscriptions.shared.add(config.origin) }
        loan = (shared.address, config, isLent)
        return (config, isLent)
    }

    private func openStation(_ title: WatchTitle, _ shared: WatchShared, _ config: Subscription, _ isLent: Bool) async -> WatchStation? {
        let lists = config.lives.filter { !$0.isBuiltIn }
        // The one the host watches first.
        for source in lists.filter({ $0.url.absoluteString == shared.list }) + lists.filter({ $0.url.absoluteString != shared.list }) {
            guard !Task.isCancelled else { return nil }
            guard let channels = try? await AgentToolKit.withTimeout(40, "Opening the playlist", { try await Self.unkept.playlist(source).channels }),
                  let channel = channels.first(where: title.isChannel) else { continue }
            return WatchStation(channel: channel, lineup: LiveLineup(title: source.name, channels: channels), source: isLent ? nil : source, isLent: isLent)
        }
        return nil
    }

    // MARK: Playing

    /// The room starts: 3, 2, 1 in the lobby, which opens by itself, then the player.
    private func start() {
        guard let store, let play = room?.play else { return }
        starting?.cancel()
        guard hasCopy, !inPlayer else { return }
        show()
        starting = Task {
            // Everyone's own address is asked for while the numbers run.
            let ready = room?.title.isLive == true ? nil : Task { try await self.resolve() }
            // A little before the title begins, so every player has opened by then.
            let opens = play.at - 2500
            while !Task.isCancelled {
                let left = opens - now
                if left <= 0 { break }
                let number = Int((left / 1000).rounded(.up))
                if number <= 3, countdown != number { withAnimation(ContinuousMotion.reduced ? .easeInOut(duration: 0.15) : .spring(response: 0.45, dampingFraction: 0.72)) { countdown = number } }
                try? await Task.sleep(for: .milliseconds(max(15, left.truncatingRemainder(dividingBy: 1000))))
            }
            guard !Task.isCancelled else { ready?.cancel(); return }
            withAnimation(.easeIn(duration: ContinuousMotion.reduced ? 0.15 : 0.35)) { countdown = 0 }
            await openPlayer(ready)
        }
    }

    private func resolve() async throws -> Channel {
        guard let store, let copy, let room else { throw CancellationError() }
        let client = copy.isLent ? copy.client : store.subscription.map { copy.client.applying($0) } ?? copy.client
        let candidates: [Episode]
        if isHost || client.site.isBilibili {
            candidates = [copy.episode]
        } else {
            let available = choices(room.title, in: copy.video, lent: copy.isLent)
            candidates = available.filter { $0.flag == copy.episode.flag } + available.filter { $0.flag != copy.episode.flag }
        }
        // A plugin can report a missing or expired login only at playback. Share the original
        // timeout across attempts and commit the successful line only if it still belongs here.
        let (episode, resolved): (Episode, Channel) = try await AgentToolKit.withTimeout(40, "Opening the title") {
            var failure: Error = TVError.unsupported(L10n.text("No playable sources were found for this video."))
            for episode in candidates.prefix(PlaybackLineFallback.limit + 1) {
                try Task.checkCancellation()
                do { return (episode, try await client.playback(episode)) }
                catch {
                    if error is CancellationError { throw error }
                    failure = error
                }
            }
            throw failure
        }
        try Task.checkCancellation()
        guard self.room?.code == room.code, self.room?.title == room.title,
              self.copy?.client.site.key == copy.client.site.key, self.copy?.video.id == copy.video.id,
              self.copy?.episode == copy.episode else { throw CancellationError() }
        self.copy?.episode = episode
        let position = (self.room?.play.position(at: now) ?? 0) + ahead
        return store.catalogChannel(resolved, video: copy.video, episode: episode, client: client, resumePosition: position > 3 ? position : nil)
    }

    private func openPlayer(_ ready: Task<Channel, any Error>? = nil) async {
        do {
            if room?.title.isLive == true {
                try await Task.sleep(for: .seconds(0.35))
                guard let store, let station else { return }
                inPlayer = true
                store.watch(station.channel, in: station.lineup, guide: station.guide, source: station.source, lent: station.isLent)
                try? await Task.sleep(for: .seconds(1))
                countdown = nil
                return
            }
            let channel: Channel
            if let ready { channel = try await ready.value } else { channel = try await resolve() }
            // The dark comes first: the player opens out of it.
            try await Task.sleep(for: .seconds(0.35))
            guard room != nil, let store else { return }
            sync.reset(); sync.ahead = ahead; ended = false
            inPlayer = true
            store.playing = channel
            try? await Task.sleep(for: .seconds(1))
            countdown = nil
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { countdown = nil; return }
            withAnimation(ContinuousMotion.settle) { countdown = nil; playError = ErrorPresentation.reason(for: error) }
        }
    }

    /// The player's channel changed (`Store.playing`): another episode, another channel, or it closed.
    func playingChanged(_ channel: Channel?) {
        resetTracks(clearHints: false)
        guard room != nil else { inPlayer = false; return }
        // Before the room starts, its title on a watch page is only that page's video: leaving the page isn't leaving the
        // room's player, which opened the lobby over a page still closing (#11094).
        if let channel, (inPlayer || room?.started == true) && isRooms(channel) || (inPlayer && continues(channel)) {
            inPlayer = true
            playing(channel)
        } else if inPlayer {
            inPlayer = false
            playerClosed()
        }
    }

    /// Back in the room.
    private func playerClosed() {
        // The film is over: the next Play begins it again.
        if ended, controls { tellPlay(playing: false, position: 0, seek: false) }
        ended = false; sync.reset(); bufferingSince = nil; chatOpen = false
        tell(hasCopy ? .ready : .choosing)
        if store?.playing == nil { show() }
    }

    private func isRooms(_ channel: Channel) -> Bool {
        guard let room else { return false }
        if room.title.isLive { return channel.historyContext == nil && channel.replay == nil && (channel.id == station?.channel.id || room.title.isChannel(channel)) }
        guard let copy, let context = channel.historyContext else { return false }
        return context.videoName == copy.video.name || (context.sourceKey == copy.client.site.sourceKey && context.videoID == copy.video.id)
    }
    /// Picked in the room's own player: the next channel of the list, or another title there.
    private func continues(_ channel: Channel) -> Bool {
        room?.title.isLive == true && channel.historyContext == nil && channel.replay == nil
    }
    /// The room and this player belong together: faces, words and the shared clock.
    func covers(_ channel: Channel) -> Bool { room?.started == true && isRooms(channel) }

    /// A speed picked in the player's menus while the room plays (#11034): a room keeps everyone at one speed and its
    /// tick puts the pick back half a second later, so say why instead of letting it slip away without a word.
    func speedKept() {
        flash(L10n.text(controls ? "A Watch Together room plays at one speed for everyone" : "The host controls playback"))
    }

    private func playing(_ channel: Channel) {
        guard let room else { return }
        let title: WatchTitle
        if room.title.isLive {
            if let lineup = store?.openLineup(for: channel) { station = WatchStation(channel: channel, lineup: lineup, guide: store?.liveGuide, source: station?.source, isLent: station?.isLent == true) }
            title = WatchTitle(channel)
        } else {
            // The same title from another source, picked in the player.
            if let context = channel.historyContext, copy?.client.site.sourceKey != context.sourceKey || copy?.video.id != context.videoID,
               let catalog = store?.catalog(for: channel), let episode = context.episode(in: catalog.video.episodes) {
                copy = WatchCopy(client: catalog.client, video: catalog.video, episode: episode)
            }
            guard var copy, let episode = channel.historyContext?.episode(in: copy.video.episodes) else { return }
            // A guest's fallback can label the same episode differently. It is not a room change.
            if !isHost, episode == copy.episode, room.title.episode(in: copy.line) == episode { return }
            copy.episode = episode
            self.copy = copy
            title = room.title.at(episode, in: copy.video)
        }
        guard !title.isSame(as: room.title) else { return }
        sync.reset(); ended = false
        if controls {
            resetTracks()
            self.room?.title = title
            restoreAhead(for: title)
            self.room?.play = WatchPlay(playing: true, position: 0, at: now, by: you)
            connection?.send(.title(title))
        } else {
            flash(L10n.text("The host controls playback"))
            Task { follow(room.title) }
        }
    }

    /// The room went on to another episode, or another title.
    private func follow(_ title: WatchTitle) {
        guard let store else { return }
        if title.isLive {
            if inPlayer, let station, let channel = station.lineup.channels.first(where: title.isChannel) {
                self.station?.channel = channel
                if store.playing?.id != channel.id { store.watch(channel, in: station.lineup, guide: station.guide, source: station.source, lent: station.isLent) }
                return found(.ready)
            }
            // In another of the viewer's lists: the player goes over to it once found.
            find()
            if inPlayer { let search = search; Task { await search?.value; if inPlayer, let station, title.isChannel(station.channel), store.playing?.id != station.channel.id { store.watch(station.channel, in: station.lineup, guide: station.guide, source: station.source, lent: station.isLent) } } }
            return
        }
        if var copy, let playing = store.playing, isRooms(playing), let episode = matchingEpisode(title, in: copy) {
            guard playing.historyContext?.episode(in: copy.video.episodes)?.id != episode.id else { return found(.ready) }
            copy.episode = episode
            self.copy = copy
            store.selectEpisode(episode, from: playing)
            return
        }
        if wanted?.name != title.name { wanted = nil; if copy.map({ title.episode(in: $0.video.episodes) == nil || $0.video.name != title.name }) ?? true { copy = nil } }
        find()
    }

    /// Twice a second while the room's video plays (`WatchTogetherPlayer`).
    func tick(_ session: PlaybackSession, active: Bool) {
        // A player on its way out has nothing more to say.
        guard let room, room.started, inPlayer else { return }
        if room.title.isLive {
            // As it is broadcast: only who is there, and whether it comes through.
            let waits = !session.showsPicture || session.error != nil || session.loading || session.buffering
            bufferingSince = waits ? bufferingSince ?? Date() : nil
            if let bufferingSince { if Date().timeIntervalSince(bufferingSince) > 1.5 { tell(.buffering) } } else { tell(session.paused ? .paused : .watching) }
            return
        }
        if session.showsPicture, session.error == nil, !session.loading, !reconnecting {
            syncTracks(session, room)
        }
        let position = session.currentSeconds, duration = session.duration
        let showing = session.showsPicture && session.error == nil && !session.loading
        let player = WatchSync.Player(position: position, duration: duration, paused: session.paused, buffering: session.buffering, showing: showing, active: active)
        if duration > 60, position > duration - 2 { ended = true } else if showing { ended = false }
        for step in sync.step(player, room: room.play, at: now) {
            if case .speed = step {} else {
                // Reports of people out of step said nothing about why (#11980).
                Diagnostics.shared.record(.info, "watch", "sync \(step) at=\(Int(position)) room=\(Int(room.play.position(at: now))) playing=\(room.play.playing) buffering=\(session.buffering)")
            }
            switch step {
            case .play: if session.paused { session.togglePlayback() }
            case .pause: session.pausePlayback()
            case .seek(let seconds): session.seekPlayback(to: seconds)
            case .speed(let speed): session.followRoom(at: speed ?? 1)
            case .tell(let playing, let position, let seek):
                if controls { tellPlay(playing: playing, position: position, seek: seek) }
                else {
                    flash(L10n.text("The host controls playback"))
                    sync.roomChanged(at: now - 1)
                }
            }
        }
        // Everyone watches at one speed, whatever this title was last watched at.
        session.followRoom(at: session.roomSpeed ?? 1)
        if !showing || session.buffering { bufferingSince = bufferingSince ?? Date() } else { bufferingSince = nil }
        // A moment's wait is not news.
        if let bufferingSince { if Date().timeIntervalSince(bufferingSince) > 1.5 { tell(.buffering) } }
        else { tell(session.paused ? .paused : .watching) }
    }

    private func tellPlay(playing: Bool, position: Double, seek: Bool) {
        room?.play = WatchPlay(playing: playing, position: position, at: now, by: you)
        connection?.send(.play(playing: playing, position: position, seek: seek))
    }
    private func tell(_ status: WatchPerson.Status, always: Bool = false) {
        guard always || status != self.status else { return }
        self.status = status
        connection?.send(.status(status))
    }

    // MARK: Words

    static func episodeText(_ title: WatchTitle) -> String? {
        if title.isLive { return title.name }
        if let episode = title.episode { return title.season.map { L10n.text("Season %lld, Episode %lld", $0, episode) } ?? L10n.text("Episode %lld", episode) }
        return title.episodeName
    }
    private static var deviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? ""
        #else
        // "iPhone" since iOS 16: better than nothing at all.
        UIDevice.current.name
        #endif
    }

    #if DEBUG
    @ObservationIgnored private var launchedForQA = false
    /// `-qaWatchOpen "<name>|<movie or tv or live>|<backdrop>"` opens a room for that title (live: a platform's room in place of the backdrop); `-qaWatchJoin <code>` joins one;
    /// `-qaWatchStart <seconds>` presses Play that long after the copy is found. With `-qaWatchRooms` and `-qaWatchName`.
    func launchForQA(_ store: Store) async {
        // The page behind the lobby appears again when it closes, and its task runs again with it.
        guard !launchedForQA else { return }
        launchedForQA = true
        let flags = UserDefaults.standard
        if let code = flags.string(forKey: "qaWatchJoin") { join(code, store: store) }
        else if let text = flags.string(forKey: "qaWatchOpen") {
            let parts = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            var title = WatchTitle(name: parts[0], kind: parts.count > 1 ? parts[1] : nil, backdrop: parts.count > 2 ? URL(string: parts[2]) : nil)
            if title.kind == "tv" { title.season = 1; title.episode = 1 }
            if title.kind == "live", parts.count > 2, let url = URL(string: parts[2]), LiveCatalog.isRoomAddress(url) { title = WatchTitle(Channel(name: parts[0], url: url)) }
            open(title, copy: nil, store: store)
        } else if flags.string(forKey: "qaWatchRooms") == nil { return }
        while room == nil { try? await Task.sleep(for: .milliseconds(100)) }
        try? room?.code.write(to: URL.temporaryDirectory.appending(path: "qa-watch-code.txt"), atomically: true, encoding: .utf8)
        guard flags.object(forKey: "qaWatchStart") != nil else { return }
        while !hasCopy || room == nil { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .seconds(flags.double(forKey: "qaWatchStart")))
        if room?.started == true { watch() } else { begin() }
        // `-qaWatchChat 1`: the chat over the picture, once it plays.
        guard flags.bool(forKey: "qaWatchChat") else { return }
        while !inPlayer { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .seconds(4))
        chatOpen = true
    }
    #endif
}

// MARK: On a title's page

/// Two people, the sign of Watch Together everywhere.
let watchTogetherSymbol = "person.2.fill"

extension WatchTitle {
    /// A title Discover knows.
    init(_ item: TMDBCatalog.Item, details: TMDBMatch.Details?, season: Int? = nil) {
        self.init(name: details?.name ?? item.name, year: details?.year ?? item.year, tmdb: item.id > 0 ? item.id : nil, kind: item.mediaType == .tv ? "tv" : "movie",
                  original: item.originalName == item.name ? nil : item.originalName, poster: details?.poster ?? item.poster, backdrop: details?.backdrop ?? item.backdrop,
                  season: item.mediaType == .tv ? season ?? 1 : nil)
    }
    /// A title on a source's page, with what TMDB matched it to.
    init(_ video: Video, details: TMDBMatch.Details?) {
        // Someone's video on Bilibili: its title is its own, whatever season or year is written in it.
        if BilibiliAPI.isVideo(video.id) { self.init(name: video.name, kind: video.episodes.count > 1 ? "tv" : "movie"); return }
        let parsed = SeasonTitles.parse(video.name), series = details.map { $0.mediaType == .tv } ?? (video.episodes.count > 1)
        self.init(name: details?.name ?? (parsed.core.isEmpty ? video.name : parsed.core), year: details?.year ?? video.year.flatMap { Int($0.prefix(4)) }, tmdb: details?.id,
                  kind: details.map { $0.mediaType == .tv ? "tv" : "movie" }, original: details?.originalName, poster: details?.poster, backdrop: details?.backdrop,
                  season: series ? parsed.season ?? 1 : nil)
    }
}

extension WatchTogether {
    private func resetTracks(leaving: Bool = false, clearHints: Bool = true) {
        audioOverride.restore()
        subtitleOverride.restore()
        publishedTracks = nil
        if clearHints { room?.tracks = nil }
        if leaving { followsAudio = false; followsSubtitles = false }
    }

    private func syncTracks(_ session: PlaybackSession, _ room: WatchRoom) {
        guard isHost || followsSubtitles || followsAudio else { return }
        let audio = RoomTrackList(session, audio: true)
        let subtitles = RoomTrackList(session, audio: false)
        if isHost {
            let hints = WatchTracks(audio: audio?.hint, subtitles: subtitles?.hint)
            guard hints != publishedTracks else { return }
            publishedTracks = hints
            connection?.send(.tracks(room.title, hints))
        } else {
            if followsAudio { audioOverride.apply(room.tracks?.audio, to: audio) }
            if followsSubtitles { subtitleOverride.apply(room.tracks?.subtitles, to: subtitles) }
        }
    }
}

/// Only use the engine's transient selection API. The player's manual commands also save preferences.
@MainActor private struct RoomTrackList {
    let owner: ObjectIdentifier
    let options: [TrackLabel.Option]
    let selected: Int?
    let audio: Bool
    let pick: (Int?) -> Void

    var hint: String? {
        guard let selected else { return audio ? nil : "off" }
        return WatchTracks.hint(options[selected])
    }

    init?(_ session: PlaybackSession, audio: Bool) {
        self.audio = audio
        if !audio && session.externalSubtitles.selected != nil { return nil }
        if let mpv = session.mpv {
            let tracks = audio ? mpv.audioTracks : mpv.subtitleTracks
            guard !tracks.isEmpty else { return nil }
            owner = ObjectIdentifier(mpv)
            options = tracks.map(\.label)
            selected = tracks.firstIndex(where: \.selected)
            if let selected, tracks[selected].external { return nil }
            pick = { [weak mpv] index in
                guard let mpv else { return }
                let current = audio ? mpv.audioTracks : mpv.subtitleTracks
                guard current.map(\.id) == tracks.map(\.id), current.map(\.label) == tracks.map(\.label) else { return }
                let id = index.map { tracks[$0].id }
                if audio {
                    if let id { mpv.selectAudio(id) }
                } else { mpv.selectSubtitle(id) }
            }
        } else {
            let media = session.mediaTracks
            guard let group = audio ? media.audio : media.legible, !group.options.isEmpty else { return nil }
            owner = ObjectIdentifier(group.group)
            options = group.descriptions
            selected = media.selected(in: group).flatMap { group.options.firstIndex(of: $0) }
            pick = { [weak media] index in
                guard let media, (audio ? media.audio : media.legible)?.group === group.group else { return }
                media.select(index.map { group.options[$0] }, in: group)
            }
        }
        if audio && selected == nil { return nil }
    }
}

@MainActor private final class RoomTrackOverride {
    private var original: RoomTrackList?

    func restore() {
        if let original { original.pick(original.selected) }
        original = nil
    }

    func apply(_ hint: String?, to local: RoomTrackList?) {
        guard let local else { original = nil; return }
        if original?.owner != local.owner || original?.options != local.options { original = nil }
        guard let hint else { restore(); return }
        let index = WatchTracks.match(hint, in: local.options)
        guard index != nil || (!local.audio && hint == "off") else { restore(); return }
        guard local.selected != index else { return }
        if original == nil { original = local }
        local.pick(index)
    }
}
