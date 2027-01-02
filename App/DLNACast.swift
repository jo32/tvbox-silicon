#if os(iOS) || os(macOS)
import AVFoundation
import SwiftUI
import TVCore
#if os(iOS)
import UIKit
#endif

/// Casting to a TV or box over DLNA (投屏, #749), from iPhone, iPad and Mac. AirPlay and Play On cover Apple devices;
/// this covers the TVs most homes have. The TV fetches the video itself: straight from the source when the address
/// needs nothing else, otherwise through `CastRelay` on this device. While the TV plays, the player here stays paused
/// and its panel drives the TV.
@MainActor @Observable final class CastController {
    static let shared = CastController()

    /// The renderers the last search found.
    private(set) var devices: [DLNADevice] = []
    private(set) var searching = false
    /// iOS without Apple's multicast entitlement: only TVs that answer a unicast search show up.
    private(set) var multicastBlocked = false
    @ObservationIgnored private var searchedAt: Date?
    @ObservationIgnored private var search: Task<Void, Never>?

    /// The TV playing what was sent, while a player here drives it.
    private(set) var device: DLNADevice?
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var paused = false
    /// The TV fetches through this device, which must stay awake with Yingxia open.
    private(set) var relayed = false
    private(set) var volume: Int?
    var failure: String?
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var cleanup: Task<Void, Never>?
    @ObservationIgnored private var loading: Task<Void, Error>?
    @ObservationIgnored private var controls: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var loadingTarget: DLNADevice?
    @ObservationIgnored private var operation = UUID()
    /// A seek just sent: the TV's old position isn't shown meanwhile, so the bar doesn't jump back.
    @ObservationIgnored private var heldUntil = Date.distantPast
    /// Where the TV reached, for the player that sent it to record (#10755): position, duration, whether the TV
    /// is paused, and whether the cast is ending (stopped, or the player closed over it). Called at most every
    /// ten seconds while it plays, on each pause and resume, and once at the end, so history and a media
    /// server hear a cast as they hear local playback instead of the place this device paused at.
    @ObservationIgnored private var onProgress: ((Double, Double, Bool, Bool) -> Void)?
    /// The TV played what it was sent to the end (`CastEnd`): the player sends the next episode (#11807).
    @ObservationIgnored private var onEnded: (() -> Void)?
    /// The next episode is on its way to this TV: the player that opens it casts it there instead of playing
    /// it here, and a local unpause meanwhile doesn't call the cast off. `after` is the ended episode's
    /// channel id, as the player's channel names it; `castAfter` is the id the session held for it, its live
    /// room or plugin address already resolved, which can differ — each is only compared with its own kind.
    /// `title` and `file` name what may follow: another episode of the same title, or that one file. Anything else
    /// the viewer opens meanwhile plays here.
    @ObservationIgnored var pendingNext: (device: DLNADevice, after: String, castAfter: String, title: String?, file: String?)?
    @ObservationIgnored private var reportedAt = Date.distantPast
    @ObservationIgnored private var reportedPaused: Bool?
    #if os(iOS)
    @ObservationIgnored private var idleBefore: Bool?
    #endif

    /// Looks for TVs when the player opens: a few packets, at most every ten minutes unless asked again.
    func refresh(force: Bool = false) {
        guard search == nil else { return }
        if !force, let searchedAt, Date().timeIntervalSince(searchedAt) < 600 { return }
        searching = true
        var unicast = false
        #if DEBUG
        // `-qaCastUnicast 1`: searches as an iPhone without the multicast entitlement does.
        unicast = UserDefaults.standard.bool(forKey: "qaCastUnicast")
        #endif
        search = Task { [weak self] in
            let result = await DLNADiscovery.search(seconds: 3, forceUnicast: unicast)
            guard let self else { return }
            // Yingxia on a Mac or Apple TV also takes DLNA casts (for Bilibili), and Play On already lists it with more.
            devices = result.devices.filter { device in !["映匣 · ", "Yingxia · "].contains { device.name.hasPrefix($0) } }
            multicastBlocked = result.multicastBlocked
            searchedAt = .now
            searching = false
            search = nil
        }
    }

    /// Sends `channel` to the TV and starts it there, from `start` when the TV allows seeking.
    func cast(_ channel: Channel, title: String, from start: Double?, to target: DLNADevice,
              onProgress: @escaping (Double, Double, Bool, Bool) -> Void,
              onEnded: @escaping () -> Void = {}) async throws {
        let pending = enqueueStop().work
        let active = operation
        await pending.value
        // After the previous cast's end was reported to its own callback, which `end` cleared.
        self.onProgress = onProgress; self.onEnded = onEnded; reportedAt = .distantPast; reportedPaused = nil
        try Task.checkCancellation()
        guard operation == active else { throw CancellationError() }
        do {
            let stream = try await CastStream.resolve(channel)
            try Task.checkCancellation()
            guard operation == active else { throw CancellationError() }
            let address: URL
            if stream.direct {
                address = stream.url
            } else {
                address = try await CastRelay.shared.address(for: stream.url, headers: stream.headers, playlist: stream.playlist,
                                                             towards: target.location.host())
            }
            try Task.checkCancellation()
            guard operation == active else { throw CancellationError() }
            let mime = stream.playlist ? DLNA.mime(for: URL(string: "x.m3u8")!) : DLNA.mime(for: stream.url)
            Diagnostics.shared.record(.info, "cast", "send model=\(target.model) relayed=\(!stream.direct) playlist=\(stream.playlist) host=\(stream.url.host() ?? "-")")
            // SetAVTransportURI/Play can be accepted before their HTTP response arrives.
            loadingTarget = target
            let load = Task { try await DLNARenderer(target).load(address, title: title, mime: mime) }
            loading = load
            try await withTaskCancellationHandler { try await load.value } onCancel: { load.cancel() }
            try Task.checkCancellation()
            guard operation == active else { throw CancellationError() }
            loading = nil; loadingTarget = nil
            device = target; relayed = !stream.direct; position = start ?? 0; duration = 0; paused = false; failure = nil; volume = nil
            #if os(iOS)
            if relayed, idleBefore == nil { idleBefore = UIApplication.shared.isIdleTimerDisabled; UIApplication.shared.isIdleTimerDisabled = true }
            BackgroundRun.shared.needs(.cast, relayed)
            #endif
            follow(target, operation: active, resumeAt: start ?? 0)
        } catch {
            if operation == active { await stop() }
            throw error
        }
    }

    func togglePause() {
        guard let device else { return }
        let pausing = !paused
        paused = pausing
        act { pausing ? try await DLNARenderer(device).pause() : try await DLNARenderer(device).play() }
    }

    func skip(by seconds: Double) { seek(to: position + seconds) }

    func seek(to seconds: Double) {
        guard let device else { return }
        let target = max(0, duration > 0 ? min(seconds, duration - 1) : seconds)
        position = target
        heldUntil = Date().addingTimeInterval(3)
        act { try await DLNARenderer(device).seek(to: target) }
    }

    func changeVolume(by step: Int) {
        guard let device, let current = volume else { return }
        let next = min(100, max(0, current + step))
        volume = next
        act { try await DLNARenderer(device).setVolume(next) }
    }

    /// Stops the TV and gives back where it was, for the player here to carry on from.
    @discardableResult
    func stop() async -> Double? {
        let pending = enqueueStop()
        await pending.work.value
        return pending.reached
    }

    /// Queue cleanup independently of the canceled caller. A new load awaits this queue before it sends any SOAP.
    private func enqueueStop() -> (work: Task<Void, Never>, reached: Double?) {
        let target = device ?? loadingTarget, reached = device == nil ? nil : position
        let previous = cleanup, load = loading, polling = poll
        let commands = Array(controls.values)
        end()
        let work = Task { @MainActor in
            await previous?.value
            _ = await load?.result
            await polling?.value
            for command in commands { await command.value }
            await CastRelay.shared.stop()
            if let target { try? await DLNARenderer(target).stop() }
        }
        cleanup = work
        return (work, reached)
    }

    /// The player closed: the TV plays on by itself, and nothing here keeps asking it. A cast still being sent is
    /// called off, and the TV told to stop whatever it may already have accepted.
    func detach(advancing: Bool) {
        // Mid-advance to the next episode (#11807): the screen closing is the episode changing, not the
        // viewer leaving, and the pending cast to the same TV stands.
        // Closed for good, it ends with it: kept, the next video opened by hand went to the TV.
        if advancing, pendingNext != nil { return }
        pendingNext = nil
        if loadingTarget != nil { _ = enqueueStop() } else { end() }
    }

    private func end() {
        // The last place the TV reached, once: stopping, detaching over a playing TV, and a new cast
        // replacing this one all pass here. A cast still being sent never started, and reports nothing.
        if device != nil { onProgress?(position, duration, paused, true) }
        onProgress = nil; onEnded = nil; pendingNext = nil; reportedAt = .distantPast; reportedPaused = nil
        operation = UUID()
        loading?.cancel(); loading = nil; loadingTarget = nil
        for control in controls.values { control.cancel() }
        poll?.cancel(); poll = nil
        device = nil; relayed = false; failure = nil
        #if os(iOS)
        if let idleBefore { UIApplication.shared.isIdleTimerDisabled = idleBefore; self.idleBefore = nil }
        BackgroundRun.shared.needs(.cast, false)
        #endif
    }

    private func act(_ action: @escaping @Sendable () async throws -> Void) {
        let active = operation, id = UUID()
        controls[id] = Task {
            defer { controls[id] = nil }
            guard operation == active, !Task.isCancelled else { return }
            do { try await action(); if operation == active { failure = nil } }
            catch { if operation == active { failure = error.localizedDescription } }
        }
    }

    /// Many TVs report PLAYING while the stream is still opening and refuse or drop a seek then.
    private static let resumeSeeks = 4

    /// Asks the TV where it is every 1.5 s while it plays what was sent; seeks to `resumeAt` once it has started.
    private func follow(_ target: DLNADevice, operation active: UUID, resumeAt: Double) {
        let renderer = DLNARenderer(target)
        poll = Task { [weak self] in
            var started = false, misses = 0, played = false, lastPosition = 0.0
            // The seek to where the viewer was, asked again while the TV still plays from the start.
            var seeks = 0, soughtAt = Date.distantPast
            let deadline = Date().addingTimeInterval(20)
            if let level = try? await renderer.volume(), self?.operation == active { self?.volume = level }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, let self, operation == active else { return }
                do {
                    let state = try await renderer.state()
                    guard operation == active, !Task.isCancelled else { return }
                    let (position, duration) = try await renderer.position()
                    guard operation == active, !Task.isCancelled else { return }
                    misses = 0
                    if state == "PLAYING" { played = true }
                    lastPosition = max(lastPosition, position)
                    // Played to the end: hand over to the next episode instead of leaving the TV stopped
                    // and the viewer to pick it and cast again by hand (#11807). The last place reported
                    // counts, as a TV that stops may already report 0.
                    if started, CastEnd.ended(state: state, position: lastPosition, duration: max(duration, self.duration), played: played) {
                        Diagnostics.shared.record(.info, "cast", "ended at \(Int(lastPosition))s of \(Int(max(duration, self.duration)))s; next episode")
                        let ended = self.onEnded
                        self.end()
                        ended?()
                        return
                    }
                    if Date() > heldUntil { self.position = position }
                    if duration > 0 { self.duration = duration }
                    if state == "PLAYING" || state == "PAUSED_PLAYBACK" { self.paused = state == "PAUSED_PLAYBACK" }
                    // Most TVs refuse a seek until they play; the place the viewer was at comes once they do.
                    if !started, state == "PLAYING" {
                        // There already, sent somewhere else from here meanwhile, or a TV that can't seek.
                        if resumeAt <= 5 || position >= resumeAt - 5 || seeks >= Self.resumeSeeks || (seeks > 0 && abs(self.position - resumeAt) > 60 && Date() < heldUntil) {
                            started = true
                        } else if Date().timeIntervalSince(soughtAt) > 4 {
                            seeks += 1; soughtAt = Date()
                            Diagnostics.shared.record(.info, "cast", "resume seek \(seeks) to=\(Int(resumeAt))s at=\(Int(position))s length=\(Int(duration))s")
                            self.heldUntil = Date().addingTimeInterval(3)
                            self.position = resumeAt
                            // A refusal isn't the viewer's to read about: it is asked again, or the TV can't seek.
                            do { try await renderer.seek(to: resumeAt) }
                            catch { Diagnostics.shared.record(.info, "cast", "resume seek refused: \(error.localizedDescription)") }
                        }
                    } else if !started, Date() > deadline { started = true }
                    // Where the TV is, for history and the server (#10755): only once the resume seek has
                    // settled, so the TV still opening at the start is not recorded over the viewer's place.
                    if started, self.paused != reportedPaused || Date().timeIntervalSince(reportedAt) >= 10 {
                        reportedAt = Date(); reportedPaused = self.paused
                        onProgress?(self.position, self.duration, self.paused, false)
                    }
                } catch {
                    guard operation == active, !Task.isCancelled else { return }
                    misses += 1
                    if misses == 4 { self.failure = error.localizedDescription }
                }
            }
        }
    }
}

/// What a TV is given for a channel: the stream behind a plugin's proxy or a drive link, and whether it needs the relay.
enum CastStream {
    struct Resolved {
        var url: URL
        var headers: [String: String]
        /// The TV can fetch it as it is: on the network, with no headers to send.
        var direct: Bool
        var playlist: Bool
    }

    static func resolve(_ channel: Channel) async throws -> Resolved {
        var address = await CatPawOpen.recoverProxy(try await EmbeddedJarHost.shared.recoverProxy(channel.url))
        var headers = channel.headers
        var prepared = false
        if CloudFiles.isFile(address) { address = try await CloudFiles.prepare(address); prepared = true }
        // A Cloud Files drive (Emby, Plex, AList, ...) prepares to a `tvbox-cloud:` stream this app reads
        // itself; the file behind it is what a TV is given, with the headers its server wants (#10468), as a
        // download takes it. A source signed afresh for every request (飞牛影视) can't go through the relay's
        // fixed headers, so it stays on this device. A drive's HLS copy likewise wants its headers sent.
        if address.scheme == CloudStreams.scheme, let media = await CloudStreams.source(for: address) {
            if prepared { CloudStreams.stop(address) }
            guard media.freshHeaders == nil else {
                throw TVError.unsupported(L10n.text("This video plays only on this device and can't be sent to a TV."))
            }
            address = media.url; headers = media.headers
        } else if let playlistHeaders = CloudStreams.playlistHeaders(for: address) {
            headers = headers.merging(playlistHeaders) { $1 }
        }
        // A drive file the plugin only proxies goes from the drive itself, as it plays here (PlaybackSession.prepare).
        if let media = await EmbeddedJarHost.shared.directMedia(address) {
            address = media.url; headers = media.headers
        } else if let media = await CatPawOpen.proxiedMedia(address, headers: headers) {
            let source = await CatPawOpen.directMedia(media) ?? media
            address = source.url; headers = source.headers
        }
        guard address.scheme == "http" || address.scheme == "https" else {
            throw TVError.unsupported(L10n.text("This video plays only on this device and can't be sent to a TV."))
        }
        let playlist = await isPlaylist(address, headers: headers)
        return Resolved(url: address, headers: headers, direct: headers.isEmpty && PlayOn.isPortable(address), playlist: playlist)
    }

    /// Whether the address is an HLS playlist: by its name, or by its first bytes for a plugin's route that names none.
    private static func isPlaylist(_ url: URL, headers: [String: String]) async -> Bool {
        let name = url.pathExtension.lowercased()
        if name == "m3u8" || name == "m3u" { return true }
        if ["mp4", "mkv", "flv", "ts", "mov", "avi", "webm", "m4v"].contains(name) { return false }
        var request = URLRequest(url: url, timeoutInterval: 8)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        request.setValue("bytes=0-15", forHTTPHeaderField: "Range")
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return false }
        if (response.mimeType ?? "").lowercased().contains("mpegurl") { return true }
        return data.prefix(16).starts(with: Data("#EXTM3U".utf8))
    }
}

/// Over the paused picture while a TV plays the video: where it plays, and the TV's controls. On a watch page the
/// player is only as tall as a 16:9 picture is wide, and the full panel is taller than that: it stretched the
/// player's stack past its frame and pushed the controls' top row up into the status bar (#5770), so there it
/// drops the picture and the relay note and keeps the controls alone.
struct CastPanel: View {
    var compact = false
    let playHere: () -> Void
    @State private var scrub: Double?

    var body: some View {
        let cast = CastController.shared
        VStack(spacing: compact ? 8 : 14) {
            if !compact { Image(systemName: "tv").font(.system(size: 44, weight: .light)) }
            Text(L10n.text("Playing on %@", cast.device?.name ?? "")).font(.callout)
            if cast.duration > 0 {
                VStack(spacing: 4) {
                    Slider(value: Binding(get: { min(scrub ?? cast.position, cast.duration) }, set: { scrub = $0 }), in: 0...cast.duration) { editing in
                        if !editing, let scrub { cast.seek(to: scrub); self.scrub = nil }
                    }
                    HStack {
                        Text(Self.time(scrub ?? cast.position))
                        Spacer()
                        Text(Self.time(cast.duration))
                    }
                    .font(.caption.monospacedDigit())
                }
                .frame(maxWidth: 360)
            }
            HStack(spacing: 26) {
                button("gobackward.10", L10n.text("Back 10 Seconds")) { cast.skip(by: -10) }
                button(cast.paused ? "play.fill" : "pause.fill", cast.paused ? L10n.text("Play") : L10n.text("Pause")) { cast.togglePause() }
                button("goforward.10", L10n.text("Forward 10 Seconds")) { cast.skip(by: 10) }
                if cast.volume != nil {
                    button("speaker.wave.1.fill", L10n.text("Volume Down")) { cast.changeVolume(by: -5) }
                    button("speaker.wave.3.fill", L10n.text("Volume Up")) { cast.changeVolume(by: 5) }
                }
            }
            .font(.title2)
            if cast.relayed, !compact {
                Text(L10n.text("Keep Yingxia open while the TV plays this video.")).font(.caption).opacity(0.7)
            }
            if let failure = cast.failure {
                Text(failure).font(.caption).foregroundStyle(.orange).lineLimit(3)
            }
            Button(L10n.text("Play Here"), action: playHere)
                .controlButton()
                .accessibilityIdentifier("player.playHere")
        }
        .foregroundStyle(.white.opacity(0.85))
        .multilineTextAlignment(.center)
        .padding(compact ? 12 : 32)
        .accessibilityIdentifier("player.castPanel")
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 36, height: 36).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }

    static func time(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}
#endif
