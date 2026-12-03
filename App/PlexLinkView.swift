import SwiftUI
import TVCore

/// Signing in to Plex with a link code (#3658): the code to enter at plex.tv/link, then the account's servers to pick
/// from. On Apple TV, where typing a token with the remote is the hard way, a QR code opens plex.tv/link on a phone.
/// Shown in place of the server form's fields, not over them: a sheet or alert on a pushed tvOS page loops.
@MainActor @Observable final class PlexLinkModel {
    enum Phase: Equatable {
        case starting
        case code(PlexLink.PIN)
        case finding
        case servers([PlexLink.Server])
        case connecting(String)
        case failed(String, expired: Bool)
    }

    private(set) var phase: Phase = .starting
    private let link = PlexLink()
    private var task: Task<Void, Never>?

    /// Asks for a code and waits for it to be entered, then lists the account's servers.
    func start() {
        task?.cancel()
        phase = .starting
        task = Task { [weak self, link] in
            do {
                let pin = try await link.requestPIN()
                self?.phase = .code(pin)
                let token = try await link.waitForToken(pin)
                self?.phase = .finding
                let servers = try await link.servers(token: token)
                guard !servers.isEmpty else { throw PlexLink.Failure.noServers }
                self?.phase = .servers(servers)
            } catch {
                guard !Task.isCancelled else { return }
                Diagnostics.shared.failure("files", "plex link", error)
                self?.phase = .failed(error.localizedDescription, expired: error as? PlexLink.Failure == .expired)
            }
        }
    }

    func cancel() { task?.cancel(); task = nil }

    /// The server at the best address that answers, checked with its token; nil when it couldn't be reached.
    func connect(_ server: PlexLink.Server, id: String?) async -> AListServer? {
        let servers = phase
        phase = .connecting(server.name)
        do {
            let connection = try await link.connection(for: server)
            let saved = PlexLink.saved(server, at: connection, id: id)
            try await Plex.shared.check(saved)
            return saved
        } catch {
            Diagnostics.shared.failure("files", "plex link connect", error)
            phase = .failed(error.localizedDescription, expired: false)
            if case .servers = servers {
                // Back to the list after the message, so another server or address can be tried.
                try? await Task.sleep(for: .seconds(3))
                if case .failed = phase { phase = servers }
            }
            return nil
        }
    }
}

struct PlexLinkView: View {
    /// The entry being edited, whose place the server picked takes.
    let editing: String?
    let finished: (AListServer) -> Void
    @State private var model = PlexLinkModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            switch model.phase {
            case .starting: PlexLinkWaiting(text: L10n.text("Getting a code…"))
            case .code(let pin): PlexLinkCode(pin: pin)
            case .finding: PlexLinkWaiting(text: L10n.text("Finding your servers…"))
            case .servers(let servers): PlexServerList(servers: servers) { pick($0) }
            case .connecting(let name): PlexLinkWaiting(text: L10n.text("Connecting to %@…", name))
            case .failed(let message, let expired):
                StatusNotice(text: message)
                Button(L10n.text(expired ? "Get a New Code" : "Try Again")) { model.start() }
                    .controlButton(prominent: true)
                    .accessibilityIdentifier("plex.retry")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { model.start() }
        .onDisappear { model.cancel() }
        #if DEBUG
        // QA: `-qaPlexPick <n>` picks the nth server once they're listed, for a run without a remote.
        .onChange(of: model.phase) { _, phase in
            let pick = UserDefaults.standard.integer(forKey: "qaPlexPick")
            if case .servers(let servers) = phase, pick > 0, servers.indices.contains(pick - 1) { self.pick(servers[pick - 1]) }
        }
        #endif
    }

    private func pick(_ server: PlexLink.Server) {
        Task {
            if let saved = await model.connect(server, id: editing) { finished(saved) }
        }
    }
}

private struct PlexLinkWaiting: View {
    let text: String
    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(text).foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }
}

/// The code, large and spaced out, where to enter it, and the way there: a link on iPhone, iPad and Mac, a QR code on
/// Apple TV.
private struct PlexLinkCode: View {
    let pin: PlexLink.PIN
    @Environment(\.openURL) private var openURL

    var body: some View {
        #if os(tvOS)
        HStack(alignment: .center, spacing: 60) {
            details
            VStack(spacing: 14) {
                PlexLinkQR(side: 260)
                Text(L10n.text("Scan to open plex.tv/link.")).font(.caption).foregroundStyle(.secondary)
            }
        }
        #else
        details
        #endif
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("Go to plex.tv/link on a phone or computer and enter this code."))
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: pin.code)
                .font(.system(size: codeSize, weight: .bold, design: .monospaced))
                .tracking(codeSize / 4)
                .accessibilityIdentifier("plex.code")
            #if !os(tvOS)
            Button(L10n.text("Open plex.tv/link"), systemImage: "safari") { openURL(PlexLink.linkPage) }
            #endif
            PlexLinkWaiting(text: L10n.text("Waiting for the code to be entered…"))
        }
    }

    private var codeSize: CGFloat {
        #if os(tvOS)
        96
        #else
        44
        #endif
    }
}

#if os(tvOS)
private struct PlexLinkQR: View {
    let side: CGFloat
    var body: some View {
        Group {
            if let image = QRCode.image(PlexLink.linkPage.absoluteString, scale: 12) {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityHidden(true)
    }
}
#endif

/// The account's servers, its own first.
private struct PlexServerList: View {
    let servers: [PlexLink.Server]
    let pick: (PlexLink.Server) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Choose a Server")).font(.headline)
            ForEach(servers) { server in
                Button { pick(server) } label: {
                    FileRowLabel(symbol: "server.rack", tint: .orange, title: server.name,
                                 subtitle: server.owned ? "" : L10n.text("Shared with you"), chevron: true)
                }
                .glassRow()
                .accessibilityIdentifier("plex.server." + server.name)
            }
        }
    }
}
