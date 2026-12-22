import SwiftUI
import TVCore
import UniformTypeIdentifiers

// MARK: Settings › Backup & Restore (#3020, #3057, #2918, #3049, #2914)
// A backup file (exported, or on a WebDAV server such as 坚果云) moves the setup to another device or keeps it, for
// builds with no iCloud. Apple TV has no Files app, so it uses WebDAV only.

enum BackupNote {
    /// When the last backup was made, short enough for a row: the time today, else the day.
    static func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.month(.abbreviated).day())
    }
    static var contents: String {
        L10n.text("A backup holds your subscriptions and source lists, favorites, Continue Watching, followed shows, bookshelf and comics with where you stopped reading, profiles and source choices. Never accounts, passwords or cookies: sign in again after restoring.")
    }
    static var webDAV: String {
        L10n.text("Backups go to the Yingxia folder on the server, which keeps the newest 10. Automatic backup makes one a day when you open or leave the app.")
    }
    /// What a backup holds, as rows: symbol, name and how many, for the restore page and the page that sends one.
    static func rows(_ summary: BackupSummary) -> [(symbol: String, title: String, count: Int)] {
        [
            ("person.2.fill", L10n.text("Profiles"), summary.profiles),
            ("list.bullet.rectangle.fill", L10n.text("Subscriptions"), summary.subscriptions),
            ("heart.fill", L10n.text("Favorites"), summary.favorites),
            ("clock.fill", L10n.text("Continue Watching"), summary.history),
            ("bell.fill", L10n.text("Followed"), summary.followed),
            ("books.vertical.fill", L10n.text("Bookshelf"), summary.books),
            ("book.pages.fill", L10n.text("Comics"), summary.comics),
            ("puzzlepiece.extension.fill", L10n.text("Sources"), summary.sources),
            ("externaldrive.fill", L10n.text("Cloud Files Servers"), summary.servers),
        ].filter { $0.2 > 0 }
    }
    static var jianguoyun: String {
        L10n.text("For 坚果云, use the address https://dav.jianguoyun.com/dav/, your account's email, and an app password made on its website under Account › Security › Third-party Apps.")
    }
}

#if !os(tvOS)
private struct BackupImportRequest: Sendable {
    let id: UUID
    let url: URL
}
#endif

struct BackupSettingsView: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    private var center: BackupCenter { BackupCenter.shared }
    #if !os(tvOS)
    @State private var exportFile: BackupFile?
    @State private var exporting = false
    @State private var preparing = false
    @State private var importing = false
    @State private var importRequest: BackupImportRequest?
    @State private var fileMessage: String?
    #endif

    var body: some View {
        SettingsPage(title: L10n.text("Backup & Restore"), symbol: "externaldrive.badge.timemachine",
                     subtitle: L10n.text("Move your setup to another device, or keep a copy of it."), glassCards: true) {
            #if !os(tvOS)
            SettingsGroup(title: L10n.text("Backup File"), footer: fileMessage ?? BackupNote.contents) {
                Button { export() } label: {
                    BackupActionLabel(symbol: "square.and.arrow.up", tint: .blue, title: L10n.text("Export Backup…"), busy: preparing)
                }
                .formRowButton().tint(.primary).disabled(preparing)
                .accessibilityIdentifier("backup.export")
                Button { importing = true } label: {
                    BackupActionLabel(symbol: "square.and.arrow.down", tint: .green, title: L10n.text("Import Backup…"))
                }
                .formRowButton().tint(.primary)
                .accessibilityIdentifier("backup.import")
            }
            SettingsGroup(title: L10n.text("Subscription List"),
                          footer: L10n.text("Every subscription address as plain text, one per line, to share or to add on another device.")) {
                SettingsLinkRow(symbol: "list.bullet.rectangle.fill", tint: .indigo, title: L10n.text("Export Subscriptions")) { SubscriptionListExportView() }
                SettingsLinkRow(symbol: "text.badge.plus", tint: .teal, title: L10n.text("Import Subscription List")) { SubscriptionListImportView() }
            }
            #endif
            // Apple TV's way in: no Files app, often no iCloud, and a remote to type with (Copy from iPhone or iPad).
            SettingsGroup(title: L10n.text("Another Device"),
                          footer: L10n.text("Scan a code with an iPhone or iPad that has Yingxia to copy its setup here.")) {
                SettingsLinkRow(symbol: "qrcode", tint: .green, title: L10n.text("Copy from iPhone or iPad")) { BackupReceiveView() }
            }
            webDAVGroup
        }
        #if !os(tvOS)
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: .json,
                      defaultFilename: BackupFileName.export(date: Date())) { result in
            switch result {
            case .success: fileMessage = L10n.text("Backup exported.")
            case .failure(let error): fileMessage = L10n.text("Couldn't export: %@", error.localizedDescription)
            }
            exportFile = nil
        }
        // `.data` as well as `.json`: a file whose UTI doesn't conform to public.json is greyed out by the
        // picker, as a backup is under LiveContainer, where the UTI is unclear (#3608). The content is still
        // validated on open — `BackupDocument.decode` rejects anything that isn't a backup. The picker hands over a
        // copy, which LiveContainer needs too (see `copyingFileImporter`).
        .copyingFileImporter(isPresented: $importing, allowedContentTypes: [.json, .data]) { result in open(result) }
        .task { if QABackup.action == "export" { export() } }
        .task(id: importRequest?.id) {
            guard let request = importRequest else { return }
            await importBackup(request)
        }
        .onDisappear { importRequest = nil }
        #endif
    }

    @ViewBuilder private var webDAVGroup: some View {
        SettingsGroup(title: L10n.text("WebDAV"), footer: webDAVFooter) {
            if let server = center.server {
                SettingsLinkRow(symbol: "server.rack", tint: .blue, title: L10n.text("Server"), subtitle: server.title) { WebDAVBackupServerView() }
                #if os(tvOS)
                TVSettingsAction(title: L10n.text("Back Up Now"), value: backUpValue, busy: center.backingUp) { backUpNow() }
                    .disabled(center.backingUp)
                #else
                Button { backUpNow() } label: {
                    BackupActionLabel(symbol: "arrow.up.circle.fill", tint: .blue, title: L10n.text("Back Up Now"), value: backUpValue, busy: center.backingUp)
                }
                .formRowButton().tint(.primary).disabled(center.backingUp)
                .accessibilityIdentifier("backup.now")
                #endif
                SettingsLinkRow(symbol: "clock.arrow.circlepath", tint: .orange, title: L10n.text("Restore from Server")) { RemoteBackupsView() }
                #if os(tvOS)
                TVSettingsToggle(title: L10n.text("Automatic Backup"), detail: L10n.text("Once a day"), isOn: Bindable(center).automatic)
                #else
                Toggle(isOn: Bindable(center).automatic) {
                    FormLabel(symbol: "calendar.badge.clock", tint: .purple, title: L10n.text("Automatic Backup"), subtitle: L10n.text("Once a day"))
                }
                .settingsSwitch()
                #endif
            } else {
                SettingsLinkRow(symbol: "server.rack", tint: .blue, title: L10n.text("Set Up WebDAV"), subtitle: L10n.text("坚果云, a NAS, Nextcloud…")) {
                    WebDAVBackupServerView()
                }
            }
        }
        .onAppear { if QABackup.action == "now", center.server != nil { QABackup.action = nil; backUpNow() } }
    }

    private var webDAVFooter: String {
        guard center.server != nil else { return BackupNote.webDAV }
        if let error = center.lastError, !center.backingUp { return L10n.text("The last backup failed: %@", error) }
        return BackupNote.webDAV
    }

    private var backUpValue: String? {
        if center.backingUp { return L10n.text("Backing Up…") }
        return center.lastSuccess.map(BackupNote.when)
    }

    private func backUpNow() { Task { await center.backUp(store) } }

    #if !os(tvOS)
    private func export() {
        preparing = true; fileMessage = nil
        Task {
            defer { preparing = false }
            let document = await store.makeBackup(device: BackupCenter.deviceName)
            do {
                exportFile = BackupFile(data: try await Task.detached(priority: .userInitiated) { try document.encoded() }.value)
                exporting = true
            } catch {
                fileMessage = L10n.text("Couldn't export: %@", error.localizedDescription)
            }
        }
    }

    private func open(_ result: Result<[URL], Error>) {
        fileMessage = nil
        let url: URL
        switch result {
        case .success(let urls) where !urls.isEmpty: url = urls[0]
        case .success:
            fileMessage = L10n.text("Import failed: %@", L10n.text("No file was handed over."))
            return
        case .failure(let error as CocoaError) where error.code == .userCancelled: return
        case .failure(let error):
            Diagnostics.shared.failure("backup", "file picker", error)
            fileMessage = L10n.text("Import failed: %@", error.localizedDescription)
            return
        }
        importRequest = BackupImportRequest(id: UUID(), url: url)
    }

    @MainActor private func importBackup(_ request: BackupImportRequest) async {
        defer { if importRequest?.id == request.id { importRequest = nil } }

        let worker = Task.detached(priority: .userInitiated) { () throws -> BackupDocument in
            let scoped = request.url.startAccessingSecurityScopedResource()
            defer { if scoped { request.url.stopAccessingSecurityScopedResource() } }
            try Task.checkCancellation()
            let data = try Data(contentsOf: request.url, options: .mappedIfSafe)
            try Task.checkCancellation()
            let document = try BackupDocument.decode(data)
            try Task.checkCancellation()
            return document
        }
        do {
            let document = try await withTaskCancellationHandler(
                operation: { try await worker.value },
                onCancel: { worker.cancel() }
            )
            try Task.checkCancellation()
            guard importRequest?.id == request.id else { return }
            openRoute?(Route { AnyView(RestoreBackupView(source: .file(document))) })
        } catch is CancellationError {
            // Leaving the page or choosing another file cancels without showing an import error.
        } catch {
            guard !Task.isCancelled, importRequest?.id == request.id else { return }
            Diagnostics.shared.failure("backup", "import file", error)
            fileMessage = (error as? BackupError)?.localizedDescription ?? L10n.text("Couldn't read the file: %@", error.localizedDescription)
        }
    }
    #endif
}

#if !os(tvOS)
/// A Settings row that does something: icon, title, the latest result and a spinner while it runs.
struct BackupActionLabel: View {
    let symbol: String
    let tint: Color
    let title: String
    var value: String? = nil
    var busy = false
    var body: some View {
        HStack(spacing: 8) {
            FormLabel(symbol: symbol, tint: tint, title: title).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 0)
            if busy { ProgressView().appControlSize(.small) }
            else if let value { Text(value).lineLimit(1).foregroundStyle(.secondary) }
        }
        .contentShape(Rectangle())
    }
}

/// A backup's bytes for the file exporter.
struct BackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
#endif

// MARK: WebDAV server

struct WebDAVBackupServerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var username: String
    @State private var password: String
    @State private var checking = false
    @State private var error: String?
    @State private var confirmsRemoval = false

    init() {
        let center = BackupCenter.shared
        _address = State(initialValue: center.server?.address ?? "")
        _username = State(initialValue: center.server?.username ?? "")
        _password = State(initialValue: center.server == nil ? "" : center.password)
        #if DEBUG
        if center.server == nil, let draft = QABackup.draft {
            _address = State(initialValue: draft.address); _username = State(initialValue: draft.username)
            _password = State(initialValue: draft.password)
        }
        #endif
    }

    private var canSave: Bool { !checking && !address.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        SettingsPage(title: L10n.text("WebDAV Server"), symbol: "server.rack", subtitle: L10n.text("Where backups go."),
                     glassCards: true) {
            SettingsGroup(footer: BackupNote.jianguoyun) {
                #if os(tvOS)
                TVSettingsField(title: L10n.text("Address"), text: $address, emptyValue: WebDAVBackupServer.jianguoyun)
                TVSettingsField(title: L10n.text("User Name"), text: $username)
                TVSettingsField(title: L10n.text("Password"), text: $password, secret: true)
                #else
                TextField(L10n.text("Address"), text: $address, prompt: Text(verbatim: WebDAVBackupServer.jianguoyun))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL).textInputAutocapitalization(.never)
                    #endif
                    .accessibilityIdentifier("backup.address")
                TextField(L10n.text("User Name"), text: $username)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField(L10n.text("Password"), text: $password)
                #endif
                SettingsActionRow(symbol: "cloud.fill", title: L10n.text("Use 坚果云 (Jianguoyun)")) { address = WebDAVBackupServer.jianguoyun }
            }
            SettingsGroup(footer: error) {
                #if os(tvOS)
                TVSettingsAction(title: L10n.text("Save"), value: checking ? L10n.text("Checking…") : nil, busy: checking) { save() }
                    .disabled(!canSave)
                #else
                Button { save() } label: {
                    FormActionLabel(symbol: "checkmark.circle.fill", tint: .green, title: L10n.text("Save"), busy: checking)
                }
                .formRowButton().disabled(!canSave)
                .accessibilityIdentifier("backup.save")
                #endif
            }
            if BackupCenter.shared.server != nil {
                SettingsGroup(footer: confirmsRemoval ? L10n.text("Backups already on the server stay there.") : nil) {
                    // Two presses rather than an alert: an alert on a pushed Apple TV page can hang (#272).
                    SettingsActionRow(symbol: "trash", title: confirmsRemoval ? L10n.text("Remove Server? Press Again") : L10n.text("Remove Server"), destructive: true) {
                        if confirmsRemoval { BackupCenter.shared.removeServer(); dismiss() } else { confirmsRemoval = true }
                    }
                }
            }
        }
        .task { if QABackup.action == "save" { QABackup.action = nil; save() } }
    }

    private func save() {
        checking = true; error = nil
        let server = WebDAVBackupServer(address: address, username: username)
        Task {
            defer { checking = false }
            do {
                try await BackupCenter.shared.save(server, password: password)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

// MARK: Restoring

/// The backups on the server, newest first; one opens the page that restores it.
struct RemoteBackupsView: View {
    @State private var backups: [RemoteBackup]?
    @State private var error: String?

    var body: some View {
        SettingsPage(title: L10n.text("Restore from Server"), symbol: "clock.arrow.circlepath",
                     subtitle: BackupCenter.shared.server?.title, glassCards: true) {
            if let backups, !backups.isEmpty {
                SettingsGroup(footer: L10n.text("The newest 10 are kept.")) {
                    ForEach(backups) { backup in
                        SettingsLinkRow(symbol: "doc.zipper", tint: .orange, title: backup.date.formatted(date: .abbreviated, time: .shortened),
                                        subtitle: Self.detail(backup)) {
                            RestoreBackupView(source: .remote(backup))
                        }
                    }
                }
            } else {
                SettingsGroup(footer: error) {
                    #if os(tvOS)
                    TVSettingsAction(title: backups == nil && error == nil ? L10n.text("Loading…") : L10n.text("Reload"),
                                     value: backups?.isEmpty == true ? L10n.text("No backups yet") : nil, busy: backups == nil && error == nil) {
                        Task { await load() }
                    }
                    #else
                    HStack {
                        Text(backups == nil && error == nil ? L10n.text("Loading…") : backups?.isEmpty == true ? L10n.text("No backups yet")
                             : L10n.text("Couldn't list the backups")).foregroundStyle(.secondary)
                        Spacer()
                        if backups == nil && error == nil { ProgressView().appControlSize(.small) }
                    }
                    if error != nil || backups?.isEmpty == true {
                        Button { Task { await load() } } label: { FormActionLabel(symbol: "arrow.clockwise", title: L10n.text("Reload")) }.formRowButton()
                    }
                    #endif
                }
            }
        }
        .task { await load() }
    }

    private static func detail(_ backup: RemoteBackup) -> String {
        let size = ByteCountFormatter.string(fromByteCount: backup.size, countStyle: .file)
        // The device as the file name spells it, with spaces back.
        let device = backup.device.replacingOccurrences(of: "-", with: " ")
        return device.isEmpty ? size : device + " · " + size
    }

    private func load() async {
        backups = nil; error = nil
        do { backups = try await BackupCenter.shared.list() } catch { self.error = error.localizedDescription }
    }
}

/// One backup: what it holds, then Merge (the default) or Replace, and what came back.
struct RestoreBackupView: View {
    enum Source {
        case file(BackupDocument)
        case remote(RemoteBackup)
    }
    @Environment(Store.self) private var store
    let source: Source
    @State private var document: BackupDocument?
    @State private var error: String?
    @State private var restoring: BackupMode?
    @State private var report: BackupReport?
    @State private var confirmsReplace = false
    /// Sign-ins that came with a backup from Copy from iPhone or iPad, saved once by Merge or Replace.
    @State private var signIns: [TransferSignIn]
    private let signInCount: Int
    private let signInsUnreadable: Bool

    init(source: Source, signIns: [TransferSignIn] = [], signInsUnreadable: Bool = false) {
        self.source = source
        if case .file(let document) = source { _document = State(initialValue: document) }
        _signIns = State(initialValue: signIns)
        signInCount = signIns.count
        self.signInsUnreadable = signInsUnreadable
    }

    var body: some View {
        SettingsPage(title: L10n.text("Restore Backup"), symbol: "arrow.counterclockwise.circle", subtitle: subtitle,
                     glassCards: true) {
            if let document {
                #if os(tvOS)
                // The choice first: the remote reaches it without passing every count.
                restoreGroup
                SettingsGroup(title: L10n.text("In This Backup")) { contents(document.summary) }
                #else
                SettingsGroup(title: L10n.text("In This Backup")) { contents(document.summary) }
                restoreGroup
                #endif
            } else {
                SettingsGroup(footer: error) {
                    #if os(tvOS)
                    TVSettingsAction(title: error == nil ? L10n.text("Downloading…") : L10n.text("Try Again"), busy: error == nil) { Task { await load() } }
                    #else
                    HStack {
                        Text(error == nil ? L10n.text("Downloading…") : L10n.text("Couldn't download the backup")).foregroundStyle(.secondary)
                        Spacer()
                        if error == nil { ProgressView().appControlSize(.small) }
                    }
                    if error != nil {
                        Button { Task { await load() } } label: { FormActionLabel(symbol: "arrow.clockwise", title: L10n.text("Try Again")) }.formRowButton()
                    }
                    #endif
                }
            }
        }
        .task { if document == nil { await load() } }
        .task(id: document == nil) {
            if document != nil, QABackup.action == "replace-ask" { QABackup.action = nil; confirmsReplace = true }
            guard document != nil, let action = QABackup.action, let mode = BackupMode(rawValue: action) else { return }
            QABackup.action = nil
            await restore(mode)
        }
    }

    private var subtitle: String? {
        guard let document else { return nil }
        let date = document.created.formatted(date: .abbreviated, time: .shortened)
        return document.device.isEmpty ? date : L10n.text("%1$@ on %2$@", date, document.device)
    }

    private var restoreGroup: some View {
        SettingsGroup(footer: (report.map(Self.describe) ?? restoreNote)
                      + (signInsUnreadable ? "\n" + L10n.text("The sign-ins sent with this setup couldn't be read. Sign in again on this device.") : "")) {
            restoreRow(.merge, title: L10n.text("Merge with This Device"))
            restoreRow(.replace, title: confirmsReplace ? L10n.text("Replace? Press Again") : L10n.text("Replace This Device's Data…"))
        }
    }

    private var restoreNote: String {
        L10n.text("Merge adds what the backup has to what is here; for something on both, the newer one stays. Replace makes your subscriptions, favorites, Continue Watching and sources exactly the backup's.")
    }

    @ViewBuilder private func contents(_ summary: BackupSummary) -> some View {
        ForEach(BackupNote.rows(summary), id: \.title) { row in
            #if os(tvOS)
            Button {} label: { TVSettingsRowLabel(title: row.1, value: String(row.2)) }.buttonStyle(TVReadingRowStyle())
            #else
            SettingsRow(symbol: row.0, tint: .gray, title: row.1) { Text(String(row.2)).foregroundStyle(.secondary) }
            #endif
        }
        if signInCount > 0 {
            #if os(tvOS)
            Button {} label: { TVSettingsRowLabel(title: L10n.text("Sign-Ins"), value: String(signInCount)) }.buttonStyle(TVReadingRowStyle())
            #else
            SettingsRow(symbol: "key.fill", tint: .gray, title: L10n.text("Sign-Ins")) { Text(String(signInCount)).foregroundStyle(.secondary) }
            #endif
        }
    }

    @ViewBuilder private func restoreRow(_ mode: BackupMode, title: String) -> some View {
        let busy = restoring == mode
        #if os(tvOS)
        TVSettingsAction(title: title, value: busy ? L10n.text("Restoring…") : nil, busy: busy, destructive: mode == .replace) { tapped(mode) }
            .disabled(restoring != nil)
        #else
        Button(role: mode == .replace ? .destructive : nil) { tapped(mode) } label: {
            FormActionLabel(symbol: mode == .replace ? "arrow.triangle.2.circlepath" : "arrow.triangle.merge", tint: mode == .replace ? .red : .blue,
                            title: title, destructive: mode == .replace, busy: busy)
        }
        .formRowButton().disabled(restoring != nil)
        .accessibilityIdentifier("backup." + mode.rawValue)
        #endif
    }

    /// Replace takes a second press, the confirmation on every platform: Apple TV can't show an alert on a pushed page.
    private func tapped(_ mode: BackupMode) {
        if mode == .replace, !confirmsReplace { confirmsReplace = true; return }
        confirmsReplace = false
        Task { await restore(mode) }
    }

    private func restore(_ mode: BackupMode) async {
        guard let document, restoring == nil else { return }
        restoring = mode; report = nil
        var result = await store.restoreBackup(document, mode: mode)
        if !signIns.isEmpty {
            // Once: the key that opened them is gone, and the servers they hold passwords for are back by now.
            let outcome = SignInTransfer.apply(signIns, mode: mode)
            signIns = []
            result.signIns = outcome.added
            result.servers = max(0, result.servers - outcome.serverPasswords)
        }
        report = result
        restoring = nil
    }

    private func load() async {
        guard case .remote(let backup) = source else { return }
        error = nil
        do { document = try await BackupCenter.shared.download(backup) } catch { self.error = error.localizedDescription }
    }

    static func describe(_ report: BackupReport) -> String {
        var text = L10n.text("Restored %1$lld subscriptions, %2$lld favorites, %3$lld Continue Watching items and %4$lld sources.",
                             report.subscriptions, report.favorites, report.history, report.sources)
        if report.books + report.comics > 0 {
            text += " " + L10n.text("Bookshelf: %1$lld, comics: %2$lld, with where you stopped reading.", report.books, report.comics)
        }
        if report.servers > 0 { text += " " + L10n.text("Enter the passwords of the %lld Cloud Files servers added.", report.servers) }
        if let signIns = report.signIns { text += " " + L10n.text("Added %lld sign-ins.", signIns) }
        if !report.failed.isEmpty { text += "\n" + L10n.text("Couldn't restore: %@", report.failed.joined(separator: ", ")) }
        return text
    }
}

// MARK: Subscription lists (#3020)

#if !os(tvOS)
/// Every subscription address as text, to copy or share.
struct SubscriptionListExportView: View {
    @Environment(Store.self) private var store
    @State private var copied = false

    var body: some View {
        let items = store.subscriptionListItems
        let text = SubscriptionList.text(items)
        SettingsPage(title: L10n.text("Export Subscriptions"), glassCards: true) {
            SettingsGroup(footer: items.isEmpty ? L10n.text("No subscriptions with a web address yet. Subscriptions imported from files aren't listed.")
                          : L10n.text("%lld addresses. Subscriptions imported from files aren't listed.", items.count)) {
                Text(items.isEmpty ? "—" : text)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("backup.subscriptionText")
            }
            if !items.isEmpty {
                SettingsGroup {
                    Button {
                        #if os(macOS)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        #else
                        UIPasteboard.general.string = text
                        #endif
                        copied = true
                    } label: {
                        BackupActionLabel(symbol: "doc.on.doc", tint: .blue, title: L10n.text("Copy"), value: copied ? L10n.text("Copied") : nil)
                    }
                    .formRowButton().tint(.primary)
                    // A preview of its own: given bare addresses, the share sheet fetched them to show the first one,
                    // and a slow or unreachable host left it on Loading (#3666).
                    ShareLink(item: text, preview: SharePreview(L10n.text("Export Subscriptions"))) {
                        BackupActionLabel(symbol: "square.and.arrow.up", tint: .green, title: L10n.text("Share…"))
                    }
                    .tint(.primary)
                }
            }
        }
    }
}

/// Adds the subscriptions of a pasted or opened list, one by one, skipping the ones already here.
struct SubscriptionListImportView: View {
    @Environment(Store.self) private var store
    @State private var text = ""
    @State private var items: [SubscriptionList.Item] = []
    @State private var importRequest: BackupImportRequest?
    @State private var choosesFile = false
    @State private var progress: (current: Int, total: Int)?
    @State private var result: String?

    var body: some View {
        SettingsPage(title: L10n.text("Import Subscription List"), glassCards: true) {
            SettingsGroup(footer: L10n.text("Paste addresses, one per line; a name before an address, as in name,address, names it.")) {
                TextEditor(text: Binding(get: { text }, set: setText))
                    .font(.system(.footnote, design: .monospaced))
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .frame(minHeight: 160)
                    .accessibilityIdentifier("backup.listText")
                Button { choosesFile = true } label: {
                    BackupActionLabel(symbol: "doc.text", tint: .blue, title: L10n.text("Choose a Text File…"))
                }
                .formRowButton().tint(.primary)
            }
            SettingsGroup(footer: result) {
                Button { add(items) } label: {
                    HStack {
                        FormLabel(symbol: "plus.circle.fill", tint: .green,
                                  title: items.isEmpty ? L10n.text("Add Subscriptions") : L10n.text("Add Subscriptions (%lld)", items.count))
                        Spacer()
                        if let progress { Text("\(progress.current) / \(progress.total)").foregroundStyle(.secondary); ProgressView().appControlSize(.small) }
                    }
                    .contentShape(Rectangle())
                }
                // The old draft must not be submitted while its replacement is being read.
                .formRowButton().disabled(items.isEmpty || importRequest != nil || progress != nil || store.importing)
                .accessibilityIdentifier("backup.addList")
            }
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.plainText, .text]) { result in
            guard case .success(let url) = result else { return }
            importRequest = BackupImportRequest(id: UUID(), url: url)
        }
        .task(id: importRequest?.id) {
            guard let request = importRequest else { return }
            let worker = Task.detached(priority: .userInitiated) { () throws -> (String, [SubscriptionList.Item])? in
                let scoped = request.url.startAccessingSecurityScopedResource()
                defer { if scoped { request.url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: request.url)
                defer { try? handle.close() }

                let maximumBytes = 1 << 20
                var data = Data()
                while data.count < maximumBytes {
                    try Task.checkCancellation()
                    let count = min(64 * 1024, maximumBytes - data.count)
                    guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { break }
                    data.append(chunk)
                }
                try Task.checkCancellation()
                guard data.count < maximumBytes, let draft = String(data: data, encoding: .utf8) else { return nil }
                let parsed = try await SubscriptionList.parseDraft(draft)
                return (draft, parsed)
            }
            defer {
                if importRequest?.id == request.id { importRequest = nil }
            }
            do {
                let read = try await withTaskCancellationHandler(
                    operation: { try await worker.value },
                    onCancel: { worker.cancel() }
                )
                try Task.checkCancellation()
                guard importRequest?.id == request.id, let (draft, parsed) = read else { return }
                text = draft
                items = parsed
            } catch is CancellationError {
                // Leaving the page or choosing another file cancels without changing the text.
            } catch {
                // Keep the existing behavior: an unreadable or non-UTF-8 file leaves the draft alone.
            }
        }
        .task {
            if let list = QABackup.listText { setText(list) }
            if QABackup.action == "add-list" { QABackup.action = nil; add(items) }
        }
        .onDisappear { importRequest = nil }
    }

    // Edits update the count immediately. A progress update must not parse the same list again.
    private func setText(_ value: String) {
        guard text != value else { return }
        importRequest = nil
        text = value
        items = SubscriptionList.parse(value)
    }

    private func add(_ batch: [SubscriptionList.Item]) {
        guard !batch.isEmpty, progress == nil else { return }
        result = nil; progress = (1, batch.count)
        Task {
            let outcome = await store.importSubscriptionList(batch) { progress = ($0 + 1, batch.count) }
            progress = nil
            var text = L10n.text("Added: %1$lld. Already here: %2$lld.", outcome.added, batch.count - outcome.added - outcome.failed.count)
            if !outcome.failed.isEmpty { text += "\n" + L10n.text("Couldn't add: %@", outcome.failed.joined(separator: ", ")) }
            result = text
        }
    }
}
#endif

/// QA's launch flags for these pages (debug builds): `-qaPage backup|backup-webdav|backup-restore|backup-receive|backup-send:<page>|backup-file:<path>|
/// subscriptions-export|subscriptions-import`, `-qaBackupAction now|save|merge|replace|export|add-list|send`, and
/// `-qaBackupWebDAV <address> -qaBackupUser <name> -qaBackupPassword <password>` to set up a server without typing.
enum QABackup {
    @MainActor static var action: String? = {
        #if DEBUG
        UserDefaults.standard.string(forKey: "qaBackupAction")
        #else
        nil
        #endif
    }()

    static var listText: String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: "qaBackupList").map { $0.replacingOccurrences(of: "\\n", with: "\n") }
        #else
        nil
        #endif
    }

    #if DEBUG
    /// The server QA's flags name, typed into the form instead when `-qaBackupAction save` saves it there.
    static var draft: (address: String, username: String, password: String)? {
        let defaults = UserDefaults.standard
        guard let address = defaults.string(forKey: "qaBackupWebDAV") else { return nil }
        return (address, defaults.string(forKey: "qaBackupUser") ?? "", defaults.string(forKey: "qaBackupPassword") ?? "")
    }

    @MainActor static func prepare() async {
        let defaults = UserDefaults.standard
        guard action != "save", let address = defaults.string(forKey: "qaBackupWebDAV") else { return }
        let server = WebDAVBackupServer(address: address, username: defaults.string(forKey: "qaBackupUser") ?? "")
        do { try await BackupCenter.shared.save(server, password: defaults.string(forKey: "qaBackupPassword") ?? "") }
        catch { Diagnostics.shared.failure("backup", "qa server", error) }
    }

    @MainActor @ViewBuilder static func page(_ page: String) -> some View {
        switch page {
        case "backup-webdav": WebDAVBackupServerView()
        case "backup-restore": RemoteBackupsView()
        // `-qaPage backup-receive [-qaLANCode 123456]`: Copy from iPhone or iPad, with a known code to post a backup to.
        case "backup-receive": BackupReceiveView()
        #if !os(tvOS)
        case "subscriptions-export": SubscriptionListExportView()
        case "subscriptions-import": SubscriptionListImportView()
        // `-qaPage backup-send:http://127.0.0.1:<port>/<code> [-qaBackupAction send]`: the sheet a Copy from iPhone or iPad
        // code opens, without the system's "Open in Yingxia?" question that a simulator's openurl asks.
        case let page where page.hasPrefix("backup-send:"):
            // A whole `yingxia://transfer?to=…#key=…` link works too, to send sign-ins.
            if let url = URL(string: String(page.dropFirst("backup-send:".count))),
               let link = BackupTransferLink(url) ?? BackupTransferLink(page: url) {
                BackupSendView(link: link)
            }
        #endif
        default:
            if page.hasPrefix("backup-file:"), let data = FileManager.default.contents(atPath: String(page.dropFirst("backup-file:".count))),
               let document = try? BackupDocument.decode(data) {
                RestoreBackupView(source: .file(document))
            } else {
                BackupSettingsView()
            }
        }
    }
    #endif
}

// MARK: Copy from iPhone or iPad, the sending side

#if !os(tvOS)
/// Opened by the QR code on another device's Copy from iPhone or iPad page (`yingxia://transfer`): where the backup goes
/// and what it holds, sent only when the viewer taps Send. The other device then asks Merge or Replace.
struct BackupSendView: View {
    let link: BackupTransferLink
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var document: BackupDocument?
    @State private var sending = false
    @State private var sent = false
    @State private var failure: String?
    /// What goes (owner 12-18): every part with something in it, all picked at first.
    @State private var picked = Set(BackupPart.allCases)
    /// This device's sign-ins, sealed for the other screen when they go.
    @State private var signIns: [TransferSignIn] = []
    @State private var sendsSignIns = true
    /// Sign-ins unticked under Also Send Sign-Ins, by id.
    @State private var leftOut: Set<String> = []

    /// Only a screen whose code has a key (this version on) can take sign-ins and leave parts alone; an older one
    /// would clear what a backup leaves out on Replace, so it gets the whole backup as before.
    private var canPick: Bool { link.key != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 40)).foregroundStyle(Brand.accent)
                        .frame(maxWidth: .infinity)
                    Text(L10n.text("Send Your Setup?"))
                        .font(.title3.weight(.bold)).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 8) {
                        // Its own key: "To" is the end of a date range (截止).
                        row(L10n.text("Send To"), link.host)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentPanel(cornerRadius: 16)
                    contents
                    if canPick, !signIns.isEmpty { signInPanel }
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(Brand.amber)
                    }
                    if sent {
                        Label(L10n.text("Sent. Choose Merge or Replace on the other device to finish."), systemImage: "checkmark.circle.fill")
                            .font(.callout).foregroundStyle(.green)
                    } else {
                        Text(note).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(24)
            }
            .background { Backdrop() }
            .navigationTitle(L10n.text("Send to Another Device"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if !sent {
                    ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if sent { Button(L10n.text("Done")) { dismiss() }.fontWeight(.semibold) }
                    else if sending { ProgressView() }
                    else { Button(L10n.text("Send"), action: send).fontWeight(.semibold).disabled(document == nil || nothingPicked) }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
        .task {
            if document == nil {
                signIns = SignInTransfer.collect(sourceAccounts: SourceSignIn.all.map { ($0.id, $0.name) })
                document = await store.makeBackup(device: BackupCenter.deviceName)
            }
            if QABackup.action == "send" { QABackup.action = nil; send() }
        }
    }

    /// What the backup holds: a row to pick for each part, or for an older screen the plain counts.
    @ViewBuilder private var contents: some View {
        VStack(alignment: .leading, spacing: canPick ? 4 : 8) {
            if let document {
                if canPick {
                    Text(L10n.text("What to Send")).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(Self.visibleParts(document), id: \.self) { part in partRow(part, count: document.count(part)) }
                } else {
                    ForEach(BackupNote.rows(document.summary), id: \.title) { row($0.title, String($0.count)) }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentPanel(cornerRadius: 16)
    }

    private var signInPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $sendsSignIns) {
                FormLabel(symbol: "key.fill", tint: .orange, title: L10n.text("Also Send Sign-Ins"))
            }
            .accessibilityIdentifier("backup.send.signIns")
            if sendsSignIns {
                ForEach(signIns) { item in
                    let on = !leftOut.contains(item.id)
                    Button {
                        if on { leftOut.insert(item.id) } else { leftOut.remove(item.id) }
                    } label: {
                        HStack {
                            Text(item.name).lineLimit(1)
                            Spacer(minLength: 8)
                            tick(on)
                        }
                        .font(.callout)
                        .padding(.leading, 40).padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentPanel(cornerRadius: 16)
    }

    private func partRow(_ part: BackupPart, count: Int) -> some View {
        let on = picked.contains(part)
        return Button {
            if on { picked.remove(part) } else { picked.insert(part) }
        } label: {
            HStack(spacing: 8) {
                FormLabel(symbol: Self.symbol(part), tint: .gray, title: Self.title(part)).lineLimit(1)
                Spacer(minLength: 8)
                Text(String(count)).foregroundStyle(.secondary)
                tick(on)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("backup.send." + part.rawValue)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func tick(_ on: Bool) -> some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle")
            .font(.title3).foregroundStyle(on ? Brand.accent : Color.secondary)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).fontWeight(.semibold).lineLimit(1)
        }
        .font(.callout)
    }

    private var note: String {
        if canPick, sendsSignIns, !signInsToSend.isEmpty {
            return L10n.text("Sign-ins go sealed with a one-time key from the code you scanned, so only that screen can read them. They never go into backup files, iCloud or WebDAV.")
        }
        if !canPick, !signIns.isEmpty {
            return BackupNote.contents + "\n" + L10n.text("Update Yingxia on the other device to pick what to send and to send sign-ins.")
        }
        return BackupNote.contents
    }

    /// The parts with something in them; Profiles only when there is more than the main one.
    static func visibleParts(_ document: BackupDocument) -> [BackupPart] {
        BackupPart.allCases.filter { document.count($0) > ($0 == .profiles ? 1 : 0) }
    }

    private var signInsToSend: [TransferSignIn] {
        sendsSignIns ? signIns.filter { !leftOut.contains($0.id) } : []
    }

    private var nothingPicked: Bool {
        guard canPick, let document else { return false }
        return !Self.visibleParts(document).contains(where: picked.contains) && signInsToSend.isEmpty
    }

    /// The backup to send: whole when every listed part is picked (as before), else only the picked ones, so the other
    /// device leaves the rest alone.
    private func outgoing(_ document: BackupDocument) -> BackupDocument {
        guard canPick else { return document }
        let visible = Self.visibleParts(document)
        if visible.allSatisfy(picked.contains) { return document }
        return document.only(Set(visible.filter(picked.contains)))
    }

    static func symbol(_ part: BackupPart) -> String {
        switch part {
        case .profiles: "person.2.fill"
        case .subscriptions: "list.bullet.rectangle.fill"
        case .favorites: "heart.fill"
        case .history: "clock.fill"
        case .followed: "bell.fill"
        case .sourceSettings: "slider.horizontal.3"
        case .settings: "gearshape"
        case .books: "books.vertical.fill"
        case .comics: "book.pages.fill"
        case .musicSources: "music.note"
        case .bookSources: "text.book.closed.fill"
        case .comicSources: "book.closed.fill"
        case .liveSources: "dot.radiowaves.left.and.right"
        case .subtitleSources: "captions.bubble.fill"
        case .danmakuServers: "text.bubble.fill"
        case .servers: "externaldrive.fill"
        }
    }

    static func title(_ part: BackupPart) -> String {
        switch part {
        case .profiles: L10n.text("Profiles")
        case .subscriptions: L10n.text("Subscriptions")
        case .favorites: L10n.text("Favorites")
        case .history: L10n.text("Continue Watching")
        case .followed: L10n.text("Followed")
        case .sourceSettings: L10n.text("Video Source Settings")
        case .settings: L10n.text("Settings")
        case .books: L10n.text("Bookshelf")
        case .comics: L10n.text("Comics")
        case .musicSources: L10n.text("Music Sources")
        case .bookSources: L10n.text("Book Sources")
        case .comicSources: L10n.text("Comic Sources")
        case .liveSources: L10n.text("Live Plugins")
        case .subtitleSources: L10n.text("Subtitle Sources")
        case .danmakuServers: L10n.text("Danmaku Servers")
        case .servers: L10n.text("Cloud Files Servers")
        }
    }

    private func send() {
        guard let document, !sending, !nothingPicked else { return }
        sending = true; failure = nil
        let outgoing = outgoing(document), signIns = canPick ? signInsToSend : [], link = link
        Task {
            defer { sending = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try SignInTransfer.body(outgoing, signIns: signIns, link: link)
                }.value
                try await BackupTransfer.send(data, to: link)
                sent = true
            } catch {
                Diagnostics.shared.failure("backup", "send to another device", error)
                failure = error.localizedDescription
            }
        }
    }
}

/// Posts a backup to the page a `BackupTransferLink` names, and says in the viewer's words why it didn't go.
enum BackupTransfer {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func send(_ data: Data, to link: BackupTransferLink) async throws {
        var request = URLRequest(url: link.upload, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let response: URLResponse
        do {
            (_, response) = try await URLSession.shared.upload(for: request, from: data)
        } catch let error as URLError where error.code != .cancelled {
            #if os(iOS)
            throw Failure(errorDescription: L10n.text("Couldn't reach the other device: %@ Check that both are on the same Wi-Fi network, and that Yingxia may use the local network (Settings › Privacy & Security › Local Network).", error.localizedDescription))
            #else
            throw Failure(errorDescription: L10n.text("Couldn't reach the other device: %@ Check that both are on the same Wi-Fi network.", error.localizedDescription))
            #endif
        }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return
        case 409: throw Failure(errorDescription: L10n.text("The other device already has a setup to restore. Open Copy from iPhone or iPad there again to send another."))
        case 403, 404: throw Failure(errorDescription: L10n.text("That code has stopped working. Scan the code on the other device again."))
        case 413: throw Failure(errorDescription: L10n.text("This setup is too large to send this way. Use a backup file or WebDAV instead."))
        case let status: throw Failure(errorDescription: L10n.text("The other device turned it down (HTTP %lld).", status))
        }
    }
}
#endif
