import SwiftUI
import TVCore

/// Watch Together: two people in different places watch the same title in Yingxia with playback kept in
/// step. A lightweight WebSocket relay stamps and broadcasts room state (play, pause, seek, speed,
/// episode); each device calibrates its clock against the relay and corrects drift locally. Only the
/// title, episode name, position and speed leave the device — never a source or stream address.
@MainActor @Observable final class WatchTogetherController {
    /// The relay, replaceable in the room sheet; the default is a community-run instance of the
    /// reference relay (Cloudflare Worker + Durable Object) until an official one exists.
    static let serverKey = "watchTogetherServer"
    static let defaultServer = "https://sync.lau4821.ccwu.cc"

    private(set) var roomCode: String?
    private(set) var connected = false
    private(set) var count = 0
    private(set) var notice: String?
    var server: String {
        get { UserDefaults.standard.string(forKey: Self.serverKey) ?? Self.defaultServer }
        set { UserDefaults.standard.set(newValue, forKey: Self.serverKey) }
    }

    @ObservationIgnored private weak var session: PlaybackSession?
    @ObservationIgnored private var title = ""
    @ObservationIgnored private var episode = ""
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var receiveTask: Task<Void, Never>?
    @ObservationIgnored private var pingTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var myID = ""
    /// Server time minus local time, from the lowest-RTT ping sample so far.
    @ObservationIgnored private var clockOffset: Double = 0
    @ObservationIgnored private var bestRTT: Double = .infinity
    /// The room's latest state, for drift correction between events.
    @ObservationIgnored private var remote: RemoteState?
    /// While a remote state is being applied (and briefly after), local changes are not broadcast,
    /// so applying a pause does not echo back as a new pause.
    @ObservationIgnored private var suppressUntil = Date.distantPast
    @ObservationIgnored private var lastPaused: Bool?
    @ObservationIgnored private var lastSpeed: Float?
    @ObservationIgnored private var lastSample: (position: Double, at: Date)?
    @ObservationIgnored private var wasBuffering = false
    @ObservationIgnored private var boosting = false
    @ObservationIgnored private var leaving = false

    private struct RemoteState {
        var playing: Bool
        var position: Double
        var rate: Double
        var serverTime: Double // milliseconds
        func expected(offset: Double) -> Double {
            guard playing else { return position }
            let now = Date().timeIntervalSince1970 * 1000 + offset
            return max(0, position + (now - serverTime) / 1000 * rate)
        }
    }

    /// The player on screen now: its session, and what it plays (names only, for the room).
    func attach(session: PlaybackSession, channel: Channel) {
        self.session = session
        let name = channel.historyContext?.videoName ?? channel.name
        let part = channel.historyContext?.episodeName ?? ""
        guard name != title || part != episode else { return }
        let changed = !title.isEmpty
        title = name
        episode = part
        // A new episode while in a room: tell the room, so the other side can follow.
        if changed, connected { send(action: "episode") }
    }

    static func makeRoomCode() -> String {
        let chars = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
        return String((0..<6).map { _ in chars.randomElement() ?? "A" })
    }

    func join(_ code: String) {
        let cleaned = code.uppercased().filter { $0.isLetter || $0.isNumber }
        guard cleaned.count >= 4 else { return }
        leave()
        leaving = false
        roomCode = cleaned
        connect()
    }

    func leave() {
        leaving = true
        reconnectTask?.cancel(); reconnectTask = nil
        receiveTask?.cancel(); receiveTask = nil
        pingTask?.cancel(); pingTask = nil
        pollTask?.cancel(); pollTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        roomCode = nil
        connected = false
        count = 0
        remote = nil
        bestRTT = .infinity
        clockOffset = 0
        endBoost()
    }

    private func connect() {
        guard let roomCode, var components = URLComponents(string: server) else { return }
        components.scheme = components.scheme == "http" ? "ws" : "wss"
        components.path = "/ws"
        components.queryItems = [URLQueryItem(name: "room", value: roomCode)]
        guard let url = components.url else { return }
        let task = URLSession.shared.webSocketTask(with: url)
        socket = task
        task.resume()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard let self, self.socket === task else { return }
                    self.connected = true
                    switch message {
                    case .string(let text): self.handle(text)
                    case .data(let data): self.handle(String(decoding: data, as: UTF8.self))
                    @unknown default: break
                    }
                } catch {
                    guard let self, self.socket === task, !self.leaving else { return }
                    self.connected = false
                    self.scheduleReconnect()
                    return
                }
            }
        }
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.sendJSON(["type": "ping", "t": Date().timeIntervalSince1970 * 1000])
                try? await Task.sleep(for: .seconds(5))
            }
        }
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.poll()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled, !self.leaving, self.roomCode != nil else { return }
            self.connect()
        }
    }

    // MARK: - Sending

    private func sendJSON(_ object: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        socket.send(.string(text)) { _ in }
    }

    /// Broadcasts where this device is now. `playing` defaults to the session's own state.
    private func send(action: String, playing: Bool? = nil, position: Double? = nil) {
        guard connected, let session else { return }
        sendJSON([
            "type": "state", "action": action,
            "playing": playing ?? !session.paused,
            "position": position ?? max(0, session.currentSeconds),
            "rate": Double(session.chosenSpeed),
            "title": title, "episode": episode,
        ])
    }

    /// Asks the room to start together in three seconds, from where this device is.
    func countdownStart() {
        guard connected, let session else { return }
        sendJSON([
            "type": "countdown", "position": max(0, session.currentSeconds),
            "rate": Double(session.chosenSpeed), "title": title, "episode": episode,
        ])
    }

    // MARK: - Receiving

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return }
        switch type {
        case "pong":
            guard let sent = object["t"] as? Double, let serverTime = object["serverTime"] as? Double else { return }
            let now = Date().timeIntervalSince1970 * 1000
            let rtt = now - sent
            if rtt < bestRTT {
                bestRTT = rtt
                clockOffset = serverTime - (sent + now) / 2
            }
        case "presence":
            count = object["count"] as? Int ?? count
        case "init":
            myID = object["you"] as? String ?? ""
            count = object["count"] as? Int ?? count
            // Announce what plays here; the room's older state does not move this device.
            send(action: "set")
        case "state", "countdown":
            guard let state = object["state"] as? [String: Any] else { return }
            apply(state, countdownStartAt: type == "countdown" ? object["startAt"] as? Double : nil)
        default:
            break
        }
    }

    private func apply(_ state: [String: Any], countdownStartAt: Double?) {
        guard let session, (state["from"] as? String) != myID else { return }
        let theirTitle = state["title"] as? String ?? ""
        let theirEpisode = state["episode"] as? String ?? ""
        if !theirTitle.isEmpty, theirTitle != title || theirEpisode != episode {
            show(L10n.text("The other side is watching %@ %@. Open the same episode to sync.", theirTitle, theirEpisode))
            return
        }
        let playing = state["playing"] as? Bool ?? false
        let position = state["position"] as? Double ?? 0
        let rate = state["rate"] as? Double ?? 1
        let serverTime = state["serverTime"] as? Double ?? Date().timeIntervalSince1970 * 1000
        let action = state["action"] as? String ?? "state"
        remote = RemoteState(playing: playing, position: position, rate: rate, serverTime: serverTime)
        suppressUntil = Date().addingTimeInterval(1.5)
        endBoost()
        if abs(Double(session.chosenSpeed) - rate) > 0.01 { session.setSpeed(Float(rate)) }
        let expected = remote?.expected(offset: clockOffset) ?? position
        if action == "buffering" {
            if !session.paused { session.togglePlayback() }
            show(L10n.text("Waiting for the other side to buffer…"))
            return
        }
        if let countdownStartAt {
            session.seekPlayback(to: position)
            if !session.paused { session.togglePlayback() }
            let delay = max(0, (countdownStartAt - clockOffset) / 1000 - Date().timeIntervalSince1970)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, let session = self.session, session.paused else { return }
                self.suppressUntil = Date().addingTimeInterval(1.5)
                session.togglePlayback()
            }
            return
        }
        if abs(session.currentSeconds - expected) > 2 || action == "seek" || action == "episode" {
            session.seekPlayback(to: expected, tolerance: 0.1)
        }
        if playing == session.paused { session.togglePlayback() }
        if action == "pause" { show(L10n.text("The other side paused.")) }
        if action == "play" { show(L10n.text("The other side pressed play.")) }
    }

    // MARK: - Local changes and drift

    /// Twice a second: notice what the viewer did here and broadcast it; keep drift in check.
    private func poll() {
        guard connected, let session, !session.isLive else { return }
        let now = Date()
        defer {
            lastPaused = session.paused
            lastSpeed = session.chosenSpeed
            lastSample = (session.currentSeconds, now)
            wasBuffering = session.buffering
        }
        guard now >= suppressUntil else { return }
        if session.buffering, !wasBuffering, !session.paused {
            send(action: "buffering", playing: false)
            return
        }
        if !session.buffering, wasBuffering, !session.paused {
            send(action: "play", playing: true)
            return
        }
        if let lastPaused, lastPaused != session.paused {
            send(action: session.paused ? "pause" : "play")
            return
        }
        if let lastSpeed, lastSpeed != session.chosenSpeed {
            send(action: "rate")
            return
        }
        if let lastSample {
            let advanced = session.paused ? 0 : now.timeIntervalSince(lastSample.at) * Double(session.chosenSpeed)
            if abs(session.currentSeconds - (lastSample.position + advanced)) > 2.5 {
                send(action: "seek")
                return
            }
        }
        correctDrift(session)
    }

    /// Small drift is chased with a barely audible speed nudge; large drift seeks.
    private func correctDrift(_ session: PlaybackSession) {
        guard let remote, remote.playing, !session.paused, !session.buffering else { return }
        let drift = remote.expected(offset: clockOffset) - session.currentSeconds
        if abs(drift) > 2 {
            suppressUntil = Date().addingTimeInterval(1.5)
            endBoost()
            session.seekPlayback(to: remote.expected(offset: clockOffset), tolerance: 0.1)
        } else if abs(drift) > 0.5 {
            session.setBoost(session.chosenSpeed * (drift > 0 ? 1.05 : 0.95))
            boosting = true
        } else if boosting {
            endBoost()
        }
    }

    private func endBoost() {
        guard boosting else { return }
        boosting = false
        session?.setBoost(nil)
    }

    private func show(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.notice = nil }
        }
    }
}

/// The player's Watch Together button and room sheet, over the picture with the other chrome.
struct WatchTogetherOverlay: View {
    let channel: Channel
    let session: PlaybackSession
    var chromeVisible: Bool
    @State private var controller = WatchTogetherController()
    @State private var showsRoom = false

    var body: some View {
        ZStack {
            if chromeVisible || controller.roomCode != nil {
                Button { showsRoom = true } label: {
                    Label(controller.roomCode.map { "\($0) · \(controller.count)" } ?? L10n.text("Watch Together"),
                          systemImage: "person.2.wave.2")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.black.opacity(0.55), in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding()
                .accessibilityIdentifier("player.watchTogether")
            }
            if let notice = controller.notice {
                Text(notice)
                    .font(.callout)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black.opacity(0.65), in: Capsule())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 90)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { controller.attach(session: session, channel: channel) }
        .onChange(of: channel.id) { _, _ in controller.attach(session: session, channel: channel) }
        .sheet(isPresented: $showsRoom) { WatchTogetherRoomView(controller: controller) }
    }
}

private struct WatchTogetherRoomView: View {
    @Bindable var controller: WatchTogetherController
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var server = ""

    var body: some View {
        NavigationStack {
            Form {
                if let room = controller.roomCode {
                    Section {
                        LabeledContent(L10n.text("Room Code"), value: room)
                        LabeledContent(L10n.text("People in Room"), value: "\(controller.count)")
                        LabeledContent(L10n.text("Connection"),
                                       value: controller.connected ? L10n.text("Connected") : L10n.text("Reconnecting…"))
                        Button(L10n.text("Start Together in 3 Seconds")) { controller.countdownStart() }
                            .disabled(!controller.connected)
                        Button(L10n.text("Leave Room"), role: .destructive) { controller.leave() }
                    } footer: {
                        Text(L10n.text("Share the room code with the other person. Play, pause, seeks, speed and episode changes sync both ways. Only the title, episode and position are shared — never your sources."))
                    }
                } else {
                    Section {
                        Button(L10n.text("Create a Room")) { controller.join(WatchTogetherController.makeRoomCode()) }
                        HStack {
                            TextField(L10n.text("Room Code"), text: $code)
                                #if !os(macOS)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                #endif
                            Button(L10n.text("Join")) { controller.join(code) }
                                .disabled(code.trimmingCharacters(in: .whitespaces).count < 4)
                        }
                    } footer: {
                        Text(L10n.text("Watch the same title and episode together from different places, with playback kept in step."))
                    }
                }
                Section(L10n.text("Sync Server")) {
                    TextField(WatchTogetherController.defaultServer, text: $server)
                        #if !os(macOS)
                        .autocorrectionDisabled()
                        #endif
                        .onSubmit { controller.server = server }
                    Button(L10n.text("Use This Server")) { controller.server = server }
                }
            }
            .navigationTitle(L10n.text("Watch Together"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { dismiss() }
                }
            }
            .onAppear { server = controller.server }
        }
    }
}
