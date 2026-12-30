import SwiftUI
import TVCore

/// Add from Another Device (#3719): typing a long subscription address with the Siri Remote is painful, so this page
/// serves a small web form on the local network (`LANDropServer`) while it is open. A phone scans the QR code (or opens
/// the address), pastes the link and sends it; this page shows what came and adds it only when the viewer says so.
/// The server stops when the page closes, when the app goes to the background, or after `LANDrop.lifetime`.
@MainActor @Observable final class LANAddSession {
    enum Phase: Equatable {
        case starting
        case listening(URL)
        case stopped(String)
    }

    /// A subscription address pasted in a browser, or a whole backup from Yingxia on another device (Copy from iPhone or iPad).
    let purpose: LANDrop.Purpose
    private(set) var phase = Phase.starting
    private(set) var deadline: Date?
    /// The address a phone sent, waiting for Add or Don't Add.
    private(set) var received: LANDrop.Submission?
    let conflictPresenter = UUID()
    private(set) var adding = false
    /// The backup another device sent, for Copy from iPhone or iPad; the server stops once one comes.
    private(set) var backup: BackupDocument?
    /// The sign-ins that came with it, opened with this screen's key (`SignInTransfer`), until Merge or Replace saves them.
    private(set) var signIns: [TransferSignIn] = []
    /// The sending device's copies of what this one would download again.
    private(set) var copies = TransferCopies()
    /// Sign-ins came but didn't open (a changed byte, or a code from before Start Again).
    private(set) var signInsUnreadable = false
    /// What became of the last address received.
    private(set) var outcome: String?
    @ObservationIgnored private var server: LANDropServer?
    @ObservationIgnored private var serverID = UUID()
    /// The one-time key the backup code carries for the phone to seal its sign-ins with: made with each code, and dropped
    /// once a backup came or the page stopped, so nothing sent later can be opened.
    @ObservationIgnored private var transferKey: Data?

    init(purpose: LANDrop.Purpose = .subscription) { self.purpose = purpose }

    var address: URL? { if case .listening(let url) = phase { url } else { nil } }
    /// What the QR code holds: the web page, or for a backup the link that opens Yingxia on the phone straight away.
    var code: URL? { purpose == .backup ? address.flatMap { BackupTransferLink(page: $0, key: transferKey) }?.url : address }
    var isStopped: Bool { if case .stopped = phase { true } else { false } }

    func start() {
        // A backup already came: the page is restoring it, and a page's `.task` may run again as its view changes.
        guard server == nil, backup == nil else { return }
        outcome = nil; deadline = nil
        guard let host = LANDrop.networkAddress() else {
            phase = .stopped(L10n.text("Connect this device to Wi-Fi or Ethernet first."))
            return
        }
        phase = .starting
        var code = LANDrop.newCode()
        #if DEBUG
        // `-qaLANCode 123456`: a known code, so QA can post to the page with curl.
        if let fixed = UserDefaults.standard.string(forKey: "qaLANCode"), fixed.count == 6, fixed.allSatisfy(\.isNumber) { code = fixed }
        #endif
        let id = UUID()
        serverID = id
        transferKey = purpose == .backup ? SignInTransfer.newKey() : nil
        let onStop: @Sendable (LANDropServer.Stop) -> Void = { [weak self] reason in
            Task { @MainActor in self?.stopped(reason, id: id) }
        }
        let server = switch purpose {
        case .subscription:
            LANDropServer(code: code, onSubmit: { [weak self] submission in Task { @MainActor in self?.receive(submission) } }, onStop: onStop)
        case .backup:
            LANDropServer(code: code, onBackup: { [weak self] backup, sealed in Task { @MainActor in self?.receive(backup, sealed: sealed, id: id) } },
                          onStop: onStop)
        case .songsFile:
            // Import Playlist drops files with its own session (MusicFileDropSession); this screen never does.
            preconditionFailure("Add from Another Device doesn't drop files")
        }
        self.server = server
        Task {
            do {
                let port = try await server.start()
                guard serverID == id, self.server != nil else { return }
                phase = .listening(URL(string: "http://\(host):\(port)/\(code)")!)
                deadline = .now.addingTimeInterval(server.lifetime)
                Diagnostics.shared.record(.info, "lan-drop", "listening port=\(port)")
            } catch {
                guard serverID == id else { return }
                self.server = nil
                phase = .stopped(L10n.text("Couldn't start: %@", error.localizedDescription))
            }
        }
    }

    /// Stops listening; `reason` is shown with Start Again.
    func stop(_ reason: String = "") {
        server?.stop()
        server = nil
        serverID = UUID()
        transferKey = nil
        received = nil
        phase = .stopped(reason)
    }

    private func stopped(_ reason: LANDropServer.Stop, id: UUID) {
        guard id == serverID, server != nil else { return }
        server = nil
        transferKey = nil
        switch reason {
        case .closed: phase = .stopped("")
        case .expired: phase = .stopped(L10n.text("Stopped after %lld minutes.", Int(LANDrop.lifetime / 60)))
        case .wrongCodes: phase = .stopped(L10n.text("Stopped after too many wrong codes."))
        case .failed(let message): phase = .stopped(L10n.text("Couldn't start: %@", message))
        }
    }

    /// One backup is all a session takes: the server stops, and the page asks Merge or Replace.
    private func receive(_ backup: BackupDocument, sealed: String?, id: UUID) {
        guard id == serverID, server != nil else { return }
        if let sealed {
            if let key = transferKey, let link = address.flatMap({ BackupTransferLink(page: $0, key: key) }),
               let opened = try? SignInTransfer.openAll(sealed, key: key, link: link) {
                signIns = opened.signIns
                copies = opened.copies
            } else {
                signInsUnreadable = true
                Diagnostics.shared.record(.warning, "lan-drop", "sign-ins with the backup didn't open")
            }
        }
        transferKey = nil
        self.backup = backup
        stop()
    }

    private func receive(_ submission: LANDrop.Submission) {
        guard server != nil, !adding else { return }
        received = submission
        outcome = nil
    }

    /// Adds the received address as Add Subscription would, then tells the page how it went.
    func add(_ store: Store) async {
        guard let submission = received, !adding else { return }
        adding = true
        defer { adding = false }
        let id = serverID
        if let upload = submission.upload {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: directory) }
                let file = directory.appendingPathComponent(upload.filename, isDirectory: false)
                try await Task.detached { try upload.data.write(to: file, options: .atomic) }.value
                guard id == serverID else { return }
                let result = await store.importSubscriptionFiles([file], presenter: conflictPresenter, allowBooks: false)
                guard id == serverID else { return }
                if result == .cancelled {
                    received = nil
                    outcome = L10n.text("Not added.")
                    server?.update(.declined)
                    return
                }
            } catch {
                guard id == serverID else { return }
                received = nil
                let message = L10n.text("Import failed: %@", error.localizedDescription)
                outcome = message
                server?.update(.failed(message))
                return
            }
        } else {
            await store.importSubscription(address: submission.address, name: submission.name.isEmpty ? nil : submission.name)
            guard id == serverID else { return }
        }
        received = nil
        if let error = store.importError {
            outcome = error
            server?.update(.failed(error))
            return
        }
        var message = store.notice ?? L10n.text("Added.")
        if !submission.guide.isEmpty { message += "\n" + setGuide(submission, store) }
        outcome = message
        server?.update(.added(message))
    }

    func decline() {
        guard received != nil, !adding else { return }
        received = nil
        outcome = L10n.text("Not added.")
        server?.update(.declined)
    }

    /// A program guide goes with the live playlist the address added, when it added exactly one (an M3U or TXT
    /// playlist does); a subscription with several leaves the choice to Live TV.
    private func setGuide(_ submission: LANDrop.Submission, _ store: Store) -> String {
        guard let url = try? WebAddress.resolve(typed: submission.address),
              let lives = store.documents[url.absoluteString]?.lives, lives.count == 1 else {
            return L10n.text("The program guide wasn't set: this address has more than one live playlist, or none. Set it in Live TV.")
        }
        store.guideAddresses[lives[0].url.absoluteString] = submission.guide
        return L10n.text("Program guide set for its live playlist.")
    }

    /// The address as shown under the code: without the scheme.
    static func shown(_ url: URL) -> String {
        url.absoluteString.replacingOccurrences(of: "http://", with: "")
    }

    /// The footer: when it stops, or why it stopped.
    var note: String {
        switch phase {
        case .starting: L10n.text("Starting…")
        case .listening:
            L10n.text("Stops at %@, or when you leave this page. Nothing listens in the background.",
                      (deadline ?? .now).formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale)))
        case .stopped(let reason): reason
        }
    }
}

struct LANAddView: View {
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var session = LANAddSession()

    var body: some View {
        page
            #if os(tvOS)
            // Asked in the page itself (`LANReceivedSection`): an alert on a pushed page hangs tvOS 27.
            .onAppear { store.importConflicts.appear(session.conflictPresenter) }
            .onDisappear { store.importConflicts.dismiss(presenter: session.conflictPresenter) }
            #else
            .importConflictDialog(presenter: session.conflictPresenter)
            #endif
            .task { session.start() }
            .onDisappear { session.stop() }
            // Never listens in the background; iOS and tvOS would take the socket back anyway.
            .onChange(of: scenePhase) { _, phase in
                if phase == .background, !session.isStopped { session.stop(L10n.text("Stopped while Yingxia was in the background.")) }
            }
            #if DEBUG
            // `-qaLANAnswer add|decline`: answers a received address after `-qaLANAnswerDelay` seconds (default 6), for QA
            // without a remote.
            .task(id: session.received) {
                guard session.received != nil, let answer = UserDefaults.standard.string(forKey: "qaLANAnswer") else { return }
                let delay = UserDefaults.standard.object(forKey: "qaLANAnswerDelay") == nil ? 6 : UserDefaults.standard.double(forKey: "qaLANAnswerDelay")
                try? await Task.sleep(for: .seconds(delay))
                if answer == "add" { await session.add(store) } else { session.decline() }
            }
            #endif
    }

    #if os(tvOS)
    private var page: some View {
        TVSettingsSubpage(title: L10n.text("Add from Another Device"),
                          subtitle: L10n.text("Scan the code with your phone's camera, or open the address in a browser on a device on the same network."),
                          hero: {
                              // While waiting there is no button on this page, and Back with nothing focused would
                              // leave the app on tvOS. Claim focus on the code itself and route Back to dismiss, as
                              // every other sign-in page does. It is on the hero, not the whole page, so the Add /
                              // Don't Add rows keep their own focus once an address arrives.
                              LANQRCode(address: session.address, side: 400)
                                  .loadingFocus(takeFocus: true) { dismiss() }
                          }) {
            if let received = session.received { LANReceivedSection(session: session, received: received) }
            TVSettingsSection(title: L10n.text("Address"), footer: session.note) {
                if let address = session.address {
                    LANFieldText(title: nil, value: LANAddSession.shown(address), large: true)
                }
                if let outcome = session.outcome { LANFieldText(title: nil, value: outcome, large: false) }
                if session.isStopped { TVSettingsAction(title: L10n.text("Start Again")) { session.start() } }
            }
        }
    }
    #else
    private var page: some View {
        ScrollView {
            VStack(spacing: 20) {
                LANQRCode(address: session.address, side: 220)
                if let address = session.address {
                    Text(LANAddSession.shown(address)).font(.title3.monospaced().weight(.semibold))
                        .textSelection(.enabled).multilineTextAlignment(.center)
                }
                Text(L10n.text("Scan the code with your phone's camera, or open the address in a browser on a device on the same network."))
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let received = session.received { LANReceivedSection(session: session, received: received) }
                if let outcome = session.outcome {
                    Text(outcome).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                }
                if !session.note.isEmpty {
                    Text(session.note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if session.isStopped {
                    Button(L10n.text("Start Again")) { session.start() }.buttonStyle(.bordered)
                }
            }
            .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .navigationTitle(L10n.text("Add from Another Device"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
    #endif
}

/// Copy from iPhone or iPad: an Apple TV has no Files app and often no iCloud (a sideloaded build), so setting it up meant
/// typing every subscription with the remote. This page shows a QR code that opens Yingxia on the phone, which sends its
/// backup over the local network (`BackupSendView`); the page then becomes the usual restore page, Merge or Replace, so
/// nothing changes here until the viewer chooses. The backup never holds accounts, passwords or cookies.
struct BackupReceiveView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var session = LANAddSession(purpose: .backup)

    var body: some View {
        Group {
            if let backup = session.backup {
                RestoreBackupView(source: .file(backup), signIns: session.signIns, copies: session.copies, signInsUnreadable: session.signInsUnreadable)
            } else { page }
        }
        .task { session.start() }
        .onDisappear { session.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, session.backup == nil, !session.isStopped {
                session.stop(L10n.text("Stopped while Yingxia was in the background."))
            }
        }
    }

    private static var instructions: String {
        L10n.text("Scan with the Camera on an iPhone or iPad that has Yingxia, then tap Send. Nothing changes until you choose Merge or Replace.")
    }

    #if os(tvOS)
    private var page: some View {
        TVSettingsSubpage(title: L10n.text("Copy from iPhone or iPad"), subtitle: Self.instructions, hero: {
            // Nothing to focus while waiting: the code takes focus and Back leaves the page, as on Add from Another Device.
            LANQRCode(address: session.code, side: 400)
                .loadingFocus(takeFocus: true) { dismiss() }
        }) {
            TVSettingsSection(title: L10n.text("Address"), footer: session.note) {
                if let address = session.address {
                    LANFieldText(title: nil, value: LANAddSession.shown(address), large: true)
                }
                if session.isStopped { TVSettingsAction(title: L10n.text("Start Again")) { session.start() } }
            }
        }
    }
    #else
    private var page: some View {
        ScrollView {
            VStack(spacing: 20) {
                LANQRCode(address: session.code, side: 220)
                if let address = session.address {
                    Text(LANAddSession.shown(address)).font(.title3.monospaced().weight(.semibold))
                        .textSelection(.enabled).multilineTextAlignment(.center)
                }
                Text(Self.instructions)
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if !session.note.isEmpty {
                    Text(session.note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if session.isStopped {
                    Button(L10n.text("Start Again")) { session.start() }.buttonStyle(.bordered)
                }
            }
            .padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .navigationTitle(L10n.text("Copy from iPhone or iPad"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
    #endif
}

/// The page's address as a QR code, on white so a phone's camera reads it in a dark room.
struct LANQRCode: View {
    let address: URL?
    let side: CGFloat
    var body: some View {
        Group {
            if let address, let image = QRCode.image(address.absoluteString, scale: 12) {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.quaternary)
                    .overlay { Image(systemName: "qrcode").font(.system(size: side / 3)).foregroundStyle(.tertiary) }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// A labelled value that wraps rather than truncates: an address is checked by reading all of it.
private struct LANFieldText: View {
    let title: String?
    let value: String
    var large = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title { Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            Text(value).font(large ? .title3.monospaced().weight(.semibold) : .body).lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(tvOS)
        .padding(.horizontal, 28).padding(.vertical, 6)
        #endif
    }
}

/// What a phone sent, with Add and Don't Add. Shown in the page itself rather than as an alert or sheet, which loop on
/// pushed tvOS pages.
private struct LANReceivedSection: View {
    @Environment(Store.self) private var store
    let session: LANAddSession
    let received: LANDrop.Submission

    var body: some View {
        #if os(tvOS)
        TVSettingsSection(title: L10n.text("Received from Another Device")) {
            fields
            if let prompt = store.importConflicts.current(for: session.conflictPresenter) {
                LANFieldText(title: nil, value: L10n.text("“%@” Is Already Added", prompt.question.names.first ?? ""))
                TVSettingsAction(title: L10n.text("Replace")) { store.importConflicts.answer(prompt.id, with: .replace) }
                if prompt.question.canKeepBoth {
                    TVSettingsAction(title: L10n.text("Keep Both")) { store.importConflicts.answer(prompt.id, with: .keepBoth) }
                }
                TVSettingsAction(title: L10n.text("Cancel")) { store.importConflicts.answer(prompt.id, with: .cancel) }
            } else {
                TVSettingsAction(title: session.adding ? L10n.text("Importing…") : L10n.text("Add"), busy: session.adding) {
                    Task { await session.add(store) }
                }
                .disabled(session.adding)
                TVSettingsAction(title: L10n.text("Don't Add")) { session.decline() }.disabled(session.adding)
            }
        }
        #else
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("Received from Another Device")).font(.headline)
            fields
            HStack(spacing: 12) {
                Button(L10n.text("Don't Add")) { session.decline() }.buttonStyle(.bordered)
                Button { Task { await session.add(store) } } label: {
                    HStack(spacing: 8) {
                        if session.adding { ProgressView().appControlSize(.small) }
                        Text(session.adding ? L10n.text("Importing…") : L10n.text("Add"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .prominentButton()
                .keyboardShortcut(.defaultAction)
            }
            .disabled(session.adding)
        }
        .padding(16)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        #endif
    }

    @ViewBuilder private var fields: some View {
        if let upload = received.upload {
            LANFieldText(title: L10n.text("File"), value: upload.filename)
        } else {
            LANFieldText(title: L10n.text("Subscription URL"), value: received.address)
        }
        if !received.name.isEmpty { LANFieldText(title: L10n.text("Name"), value: received.name) }
        if !received.guide.isEmpty { LANFieldText(title: L10n.text("Program Guide"), value: received.guide) }
    }
}

#if os(tvOS)
struct PhonePanelButton: View {
    let client: CatalogClient
    let videoID: String
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var scene
    @State private var showing = false
    @State private var address: URL?
    @State private var error: String?

    var body: some View {
        Button {
            address = nil
            error = nil
            showing = true
        } label: {
            Label(L10n.text("Open Config Center"), systemImage: "qrcode")
        }
        .controlButton(prominent: true)
        .accessibilityIdentifier("detail.configCenter")
        // Over the whole screen: on Apple TV a sheet from a pushed page never settles.
        .fullScreenCover(isPresented: $showing) {
            VStack(spacing: 36) {
                Text(L10n.text("Source Config Center")).font(.title)
                if let error {
                    Text(error)
                } else if let address {
                    LANQRCode(address: address, side: 400)
                    Text(L10n.text("Scan on the same trusted network. Enable sites and save on your phone, then choose Done to refresh. The code expires in 10 minutes."))
                        .multilineTextAlignment(.center).frame(maxWidth: 1100)
                } else {
                    ProgressView()
                }
                Button(L10n.text("Done")) { showing = false }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Backdrop() }
            .onChange(of: scene) { _, phase in if phase != .active { showing = false } }
            .task { await share() }
        }
    }

    private func share() async {
        guard let host = LANDrop.networkAddress() else {
            error = L10n.text("Connect this device to Wi-Fi or Ethernet first.")
            return
        }
        let id = UUID()
        var opened: URL?
        let session = await store.beginPanel(client)
        do {
            // Details can outlive the port the worker had before the app was suspended.
            let fresh = try await client.detail(videoID)
            guard let page = CatPawOpen.configCenter(of: fresh, site: client.site) else { throw URLError(.badURL) }
            try Task.checkCancellation()
            address = try await EmbeddedNodeHost.shared.openPanel(client: client, page: page, host: host, id: id)
            opened = page
            try await Task.sleep(for: .seconds(LANDrop.lifetime))
            showing = false
        } catch {
            if !Task.isCancelled { self.error = L10n.text("Couldn't start: %@", error.localizedDescription) }
        }
        // Dismissing the sheet cancels its task. Finish closing and reloading outside that cancellation.
        Task { [opened] in
            await EmbeddedNodeHost.shared.closePanel(id: id)
            if let opened { await store.refreshBundle(of: client, page: opened, session: session) }
        }
    }
}
#endif
