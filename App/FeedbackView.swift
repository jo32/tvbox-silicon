import SwiftUI
import TVCore
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Where people talk with the developer and each other, besides Send Feedback's public issues.
enum Support {
    static let telegram = URL(string: "https://t.me/+knKAmySfMycyMzg5")!
}

/// Settings › Send Feedback: a problem or an idea in the user's own words, posted as a public GitHub
/// issue (Feedback). Under the message go the subscriptions (domain only) and what was played lately
/// (Feedback.context), filled in when the page opens, for the viewer to edit or switch off. Once the issue
/// is up, the page shows its number and, off Apple TV, a link to it. Under it, Your Feedback lists what
/// was sent from this device with how each issue is doing and the developer's replies, asked from the
/// server each time the page opens or sends. Pictures and videos can go with the message (not on Apple
/// TV, which has none to pick), and the diagnostic log goes with it unless the viewer turns it off; they
/// are uploaded when it is sent (Feedback.Attachment), with the progress in the composer.
struct FeedbackView: View {
    @Environment(Store.self) private var store
    var body: some View {
        let draft = FeedbackDrafts.editor(for: store.profile)
        Group {
            if draft.isLoaded {
                FeedbackComposer(draft: draft, owner: store.importOrigin)
            } else {
                // One small file: gone before it is seen.
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).task { await draft.load() }
            }
        }
        .id("\(store.profile.id):\(store.importOrigin.generation)")
    }
}

/// One editor/file per profile, shared by windows. A removed profile's draft file goes with its existing profile folder.
@MainActor private enum FeedbackDrafts {
    private static var editors: [String: FeedbackDraft] = [:]
    static func editor(for profile: Profile) -> FeedbackDraft {
        #if DEBUG
        let qa = UserDefaults.standard.bool(forKey: "qaIsolatedData") || UserDefaults.standard.object(forKey: "qaFeedbackDraft") != nil
            || UserDefaults.standard.object(forKey: "qaFeedback") != nil
        #else
        let qa = false
        #endif
        let key = (qa ? "qa:" : "") + profile.id
        let valid = Set(Profiles.shared.all.map { (qa ? "qa:" : "") + $0.id })
        editors = editors.filter { valid.contains($0.key) }
        if let existing = editors[key] { return existing }
        #if os(tvOS)
        let base = URL.cachesDirectory
        #else
        let base = URL.applicationSupportDirectory
        #endif
        let folder = Profiles.shared.folder(for: profile) ?? base.appending(path: "com.tvbox.yingxia", directoryHint: .isDirectory)
        let file = qa ? nil : folder.appending(path: "FeedbackDraft", directoryHint: .isDirectory).appending(path: "draft.json")
        let include = UserDefaults.standard.object(forKey: Feedback.includeDetailsKey) as? Bool ?? true
        let value = FeedbackDraft(file: file, includeDetails: include)
        editors[key] = value
        return value
    }
}

private struct FeedbackComposer: View {
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    let draft: FeedbackDraft
    let owner: SubscriptionImportCheck.Origin
    @State private var viewID = UUID()
    @State private var openedDraft = false
    @AppStorage(Feedback.includeDetailsKey) private var defaultIncludeDetails = true
    @State private var sending = false
    @State private var sent: Feedback.Issue?
    /// The shown issue is one an identical message already opened, not a new one (#2322).
    @State private var alreadySent = false
    @State private var error: String?
    @State private var history: [Feedback.Sent] = []
    @State private var statuses: [Int: Feedback.Status] = [:]
    /// The issues being asked about right now.
    @State private var asking: Set<Int> = []
    /// Older issues (past `Feedback.checkedAtOpen`) asked about on this visit, when the viewer opened one (#7173).
    @State private var opened: Set<Int> = []
    @State private var checkFailed = false
    @State private var attachments: [Feedback.Attachment] = []
    /// How far the uploads have got while sending, 0...1.
    @State private var progress: Double?
    #if os(tvOS)
    /// The issue whose latest reply the section's footer shows.
    @State private var reading: Int?
    /// Add Details for `reading`, typed on the TV (text only: it has no pictures to pick).
    @State private var detailsDraft = ""
    @State private var addingDetails = false
    @State private var detailsNote: String?
    #endif

    static func note(details: Bool) -> String {
        details ? L10n.text("Your feedback becomes a public issue on Yingxia's GitHub page, with the app and system versions, the device model, the language and the included details. Please don't include accounts or passwords.")
            : L10n.text("Your feedback becomes a public issue on Yingxia's GitHub page, with the app and system versions, the device model and the language. Please don't include accounts or passwords.")
    }
    static var logNote: String {
        L10n.text("The diagnostic log goes to the developer only, not into the public issue. It helps find what went wrong.")
    }
    /// Said above the Send button: what goes along besides the message, and where to switch it off (#6010).
    /// Names only what is on (#8632); nil with both off.
    static func attachedNote(details: Bool, log: Bool) -> String? {
        switch (details, log) {
        case (true, true): L10n.text("Also sent with your feedback: the diagnostic log (only the developer sees it), and the subscription list and recently played shown under Included Details (they appear in the public issue). To leave them out, turn off Included Details and Attach Diagnostic Log before you send.")
        case (true, false): L10n.text("Also sent with your feedback: the subscription list and recently played shown under Included Details (they appear in the public issue). To leave them out, turn off Included Details before you send.")
        case (false, true): L10n.text("Also sent with your feedback: the diagnostic log, which only the developer sees. To leave it out, turn off Attach Diagnostic Log before you send.")
        case (false, false): nil
        }
    }
    static var mediaNote: String {
        L10n.text("Pictures and videos you add appear in the public issue, without where they were taken.")
    }
    static var contextNote: String {
        L10n.text("Your subscriptions and what you played lately help find the problem. Edit or remove anything you'd rather keep private.")
    }
    /// Saves the draft now, keeping an iPhone, iPad or Apple TV app that is being put away running until it is on disk.
    private func saveDraft() {
        #if os(macOS)
        Task { await draft.save() }
        #else
        let task = UIApplication.shared.beginBackgroundTask(withName: "Feedback draft")
        Task {
            await draft.save()
            UIApplication.shared.endBackgroundTask(task)
        }
        #endif
    }
    private var ownsDraft: Bool { store.importOrigin == owner }
    private var isSending: Bool { sending || draft.isSubmitting }
    private var kind: Feedback.Kind { draft.kind }
    private var message: String { draft.message }
    private var context: String { draft.context }
    private var includeDetails: Bool { draft.includeDetails }
    private var attachLog: Bool { draft.attachLog }
    private var kindBinding: Binding<Feedback.Kind> {
        Binding(get: { kind }, set: { if ownsDraft { draft.kind = $0 } })
    }
    private var messageBinding: Binding<String> {
        Binding(get: { message }, set: { if ownsDraft { draft.message = $0 } })
    }
    private var contextBinding: Binding<String> {
        Binding(get: { context }, set: { if ownsDraft { draft.setContext($0, freshContext: freshContext) } })
    }
    private var includeDetailsBinding: Binding<Bool> {
        Binding(get: { includeDetails }, set: { value in
            guard ownsDraft else { return }
            defaultIncludeDetails = value // The original preference changes only on explicit selection, not restoration.
            draft.setIncludeDetails(value, freshContext: freshContext)
        })
    }
    private var attachLogBinding: Binding<Bool> {
        Binding(get: { attachLog }, set: { if ownsDraft { draft.attachLog = $0 } })
    }
    private var attachmentsBinding: Binding<[Feedback.Attachment]> {
        Binding(get: { attachments }, set: { files in
            guard ownsDraft else { return }
            guard files != attachments else { return }
            attachments = files
            draft.attachmentsChanged(in: viewID, hasMedia: !files.isEmpty)
        })
    }
    private var displayedError: String? { error ?? (draft.storageFailed ? L10n.text("Unable to Complete") : nil) }
    private var freshContext: String {
        Feedback.context(subscriptions: store.subscriptions, errors: store.subscriptionErrors, history: store.visibleHistory)
    }
    private var empty: Bool { message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var thanks: String? {
        sent.map { issue in
            let line = alreadySent ? L10n.text("Already sent as issue #%@.", String(issue.number)) : L10n.text("Thanks! Your feedback is issue #%@.", String(issue.number))
            return MemberTag.Kind(tier: issue.tier).map { line + " " + $0.note } ?? line
        }
    }
    private var sendingTitle: String {
        progress.map { L10n.text("Uploading… %@", $0.formatted(.percent.precision(.fractionLength(0)))) } ?? L10n.text("Sending…")
    }
    /// The restored draft's first line, so the one-tap offer names what would be sent (#1839).
    private var draftPreview: String {
        let line = message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? message
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 120 ? String(trimmed.prefix(119)) + "…" : trimmed
    }

    #if DEBUG
    private static var qaDrafted = false
    #endif

    var body: some View {
        content
            .onAppear {
                guard ownsDraft else { return }
                draft.open(viewID, freshContext: freshContext, includeDetailsDefault: defaultIncludeDetails)
                draft.markMedia(in: viewID, hasMedia: !attachments.isEmpty)
                guard !openedDraft else { return }
                openedDraft = true
                // Copies left by a page that closed without sending.
                Feedback.discardStale()
            }
            .onDisappear { draft.close(viewID); saveDraft() }
            // The last letters typed, before the app is put away.
            .onChange(of: scenePhase) { _, phase in if phase != .active { saveDraft() } }
            #if os(macOS)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in draft.saveBeforeQuitting() }
            #endif
            .task(id: sent?.number) { await check() }
            // A draft restored from disk is offered once per launch, never sent on its own (#1839).
            // Sending runs the same send() as the Send button, with the draft's saved privacy
            // choices; the included details are filled in again from today, as the offer says.
            .alert(L10n.text("Unsent Feedback Draft"),
                   isPresented: Binding(get: { ownsDraft && draft.shouldPromptToSend },
                                        set: { if !$0 { draft.dismissSendPrompt() } })) {
                Button(L10n.text("Send")) { draft.dismissSendPrompt(); send() }
                Button(L10n.text("Not Now"), role: .cancel) { draft.dismissSendPrompt() }
            } message: {
                Text(L10n.text("“%@”\n\nSend it now? It becomes a public issue. The included-details and diagnostic-log choices saved with the draft still apply, and the included details are filled in again from your current subscriptions and recently played. If today's limit has been reached the send is refused and the draft is kept.", draftPreview))
            }
            #if DEBUG
            // `-qaFeedbackDraft <text>` fills in the message (typing on the TV's keyboard is slow), and
            // `-qaFeedbackSend 1` sends it, to the server named by `-qaFeedback <url>`; `-qaFeedbackAttach
            // <path>,<path>` adds those pictures or videos first. Once per launch: the page can appear more than once.
            .onAppear {
                guard ownsDraft, !Self.qaDrafted, let draft = UserDefaults.standard.string(forKey: "qaFeedbackDraft") else { return }
                Self.qaDrafted = true
                self.draft.message = draft
                let paths = UserDefaults.standard.string(forKey: "qaFeedbackAttach")?.split(separator: ",").map(String.init) ?? []
                Task {
                    for path in paths {
                        if let attachment = try? await Feedback.attachment(from: URL(fileURLWithPath: path)), ownsDraft {
                            attachments.append(attachment)
                            self.draft.attachmentsChanged(in: viewID, hasMedia: true)
                        }
                    }
                    if UserDefaults.standard.bool(forKey: "qaFeedbackSend") { send() }
                }
            }
            #endif
    }

    @ViewBuilder private var content: some View {
        #if os(tvOS)
        // The note goes under the rows: the hero's subtitle stops at three lines.
        TVSettingsSubpage(symbol: "bubble.left.and.text.bubble.right", title: L10n.text("Send Feedback")) {
            TVSettingsSection(title: L10n.text("Feedback"), footer: [displayedError ?? thanks, Self.attachedNote(details: includeDetails, log: attachLog), Self.note(details: includeDetails)].compactMap { $0 }.joined(separator: "\n\n")) {
                TVSettingsAction(title: L10n.text("Type"), value: kind.title) {
                    let kinds = Feedback.Kind.allCases
                    if ownsDraft { draft.kind = kinds[((kinds.firstIndex(of: kind) ?? 0) + 1) % kinds.count] }
                }
                TVSettingsField(title: L10n.text("Message"), text: messageBinding, prose: true)
                TVSettingsAction(title: isSending ? sendingTitle : L10n.text("Send"), busy: isSending, action: send)
                    .disabled(isSending || empty)
                SettingsLinkRow(symbol: "star.circle.fill", tint: Brand.amber, title: L10n.text("How Points Work")) { PointsGuideView(offersFeedback: false) }
            }
            // Typing a dozen lines with the remote is no way to edit them: the TV shows the details
            // and sends them or not.
            TVSettingsSection(title: L10n.text("Included Details"),
                              footer: [includeDetails ? context : "", Self.contextNote, Self.logNote].filter { !$0.isEmpty }.joined(separator: "\n\n")) {
                TVSettingsToggle(title: L10n.text("Include Details"), isOn: includeDetailsBinding)
                TVSettingsToggle(title: L10n.text("Attach Diagnostic Log"), isOn: attachLogBinding)
            }
            // One section per kind (#7173), each newest first. The chosen issue's section carries its reply and Add Details;
            // with none chosen, the last section says when replies couldn't be checked.
            let groups = Feedback.grouped(history)
            ForEach(groups) { group in
                let holdsReading = group.items.contains { $0.number == reading }
                let footed = holdsReading || (reading == nil && group.kind == groups.last?.kind)
                TVSettingsSection(title: "\(L10n.text("Your Feedback")) · \(group.kind.title) (\(group.items.count))",
                                  footer: footed ? [detailsNote, latestReply].compactMap { $0 }.joined(separator: "\n\n") : nil) {
                    ForEach(group.items) { item in
                        let status = statuses[item.number]
                        let unread = (status?.replies.count ?? 0) > item.seen
                        let tag = MemberTag.Kind(tier: status?.tier ?? item.tier)
                        let state = unread ? L10n.text("New Reply") : status?.progress.title
                        TVSettingsAction(title: "#\(item.number) \(item.title)",
                                         value: [tag?.title, state].compactMap { $0 }.joined(separator: " · "),
                                         busy: asking.contains(item.number) && status == nil) {
                            if reading != item.number { detailsDraft = ""; detailsNote = nil }
                            reading = item.number
                            read(item)
                        }
                    }
                    // Add Details to the chosen issue, when it is one this app can add to (#7234).
                    if holdsReading, let item = group.items.first(where: { $0.number == reading }), item.key != nil {
                        TVSettingsField(title: L10n.text("Reply"), text: $detailsDraft, prose: true,
                                        placeholder: L10n.text("What would you like to add?"))
                        TVSettingsAction(title: addingDetails ? L10n.text("Sending…") : L10n.text("Send"), value: "#\(item.number)", busy: addingDetails) {
                            addDetails(to: item)
                        }
                        .disabled(addingDetails || detailsDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        #else
        FeedbackPage(kind: kindBinding, message: messageBinding, context: contextBinding, includeDetails: includeDetailsBinding, freshContext: freshContext,
                     sending: isSending, sent: $sent, duplicate: alreadySent, error: displayedError, send: send, attachments: attachmentsBinding, attachLog: attachLogBinding,
                     progress: progress, history: history, statuses: statuses, checking: !asking.isEmpty, checkFailed: checkFailed, read: read, shown: shown,
                     refresh: { await check() })
        #endif
    }

    #if os(tvOS)
    /// The chosen issue's latest reply as plain text, cut short: a footer can't scroll.
    private var latestReply: String? {
        if checkFailed { return L10n.text("Couldn't check for replies. Please try again later.") }
        guard let reading, let status = statuses[reading] else { return nil }
        guard let reply = status.replies.last else { return L10n.text("No replies yet. They'll appear here.") }
        let text = String(Feedback.reply(reply.text).characters)
        return "\(L10n.text("Developer")) · \(reply.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.locale)))\n"
            + (text.count > 600 ? String(text.prefix(599)) + "…" : text)
    }
    #endif

    /// What was sent from here and how the newest are doing, with the older ones opened on this visit
    /// (`Feedback.toCheck`). A failure leaves what was shown before.
    private func check() async {
        history = Feedback.sent()
        await ask(about: Feedback.toCheck(history, opened: opened))
    }

    /// Asks how `numbers` are doing and adds the answers to what is shown. False when the server couldn't be asked.
    @discardableResult private func ask(about numbers: [Int]) async -> Bool {
        let pending = numbers.filter { !asking.contains($0) }
        guard !pending.isEmpty else { return true }
        asking.formUnion(pending)
        defer { asking.subtract(pending) }
        do {
            statuses.merge(try await Feedback.statuses(of: pending)) { _, new in new }
            checkFailed = false
            return true
        } catch {
            if !Task.isCancelled { checkFailed = true }
            return false
        }
    }

    #if os(tvOS)
    private func addDetails(to item: Feedback.Sent) {
        let text = detailsDraft
        addingDetails = true; detailsNote = nil
        Task {
            defer { addingDetails = false }
            do {
                try await Feedback.addDetails(text, to: item)
                detailsDraft = ""
                detailsNote = L10n.text("Added to issue #%@.", String(item.number))
                await check()
            } catch {
                detailsNote = error.localizedDescription
            }
        }
    }
    #endif

    /// The viewer opened an issue: its replies so far are read. One older than those asked about when the
    /// page opened is asked about now, with the next ones of its kind (#7173), then marked read.
    private func read(_ item: Feedback.Sent) {
        let numbers = Feedback.toCheck(opening: item.number, in: history, known: Set(statuses.keys).union(opened))
        guard numbers.isEmpty else {
            Task {
                // Remembered only once asked, so a failed try is tried again when the row is opened again.
                if await ask(about: numbers) { opened.formUnion(numbers) }
                markRead(item)
            }
            return
        }
        markRead(item)
    }

    /// A row came on screen: one not asked about yet is, with the next ones of its kind, so every row looked at shows how
    /// it is doing without being opened (#10315).
    private func shown(_ item: Feedback.Sent) {
        let numbers = Feedback.toCheck(opening: item.number, in: history, known: Set(statuses.keys).union(opened).union(asking))
        guard !numbers.isEmpty else { return }
        Task { if await ask(about: numbers) { opened.formUnion(numbers) } }
    }

    private func markRead(_ item: Feedback.Sent) {
        guard let count = statuses[item.number]?.replies.count, count != item.seen else { return }
        Feedback.markSeen(item.number, replies: count)
        history = Feedback.sent()
    }

    private func send() {
        guard ownsDraft, !isSending, !empty else { return }
        sending = true; error = nil; sent = nil; progress = nil; alreadySent = false
        // Capture everything the viewer approved before any await. A newer revision or another profile must not
        // change this message, its kind, attachments or privacy choices while the log is being prepared.
        let combined = Feedback.combined(message, context: includeDetails ? context : "")
        let revision = draft.revision, submittedKind = kind, submittedMedia = attachments, includeLog = attachLog
        if let existing = Feedback.duplicate(of: combined) {
            sent = Feedback.Issue(number: existing.number, url: existing.url, tier: existing.tier)
            alreadySent = true
            // The hash ignores kind, media and some text differences. An older receipt is not proof that
            // this exact draft was sent: keep the draft and any new attachments.
            sending = false
            return
        }
        guard draft.beginSubmission(revision) else { sending = false; return }
        let show: @MainActor (Double) -> Void = { progress = $0 }
        Task {
            defer { draft.endSubmission(revision); sending = false; progress = nil }
            let log = includeLog ? await Feedback.diagnosticLog() : nil
            guard ownsDraft, !Task.isCancelled else {
                if let log { Feedback.discard([log]) }
                return
            }
            let files = submittedMedia + (log.map { [$0] } ?? [])
            do {
                let submission = try await Feedback.submit(combined, kind: submittedKind, attachments: files) { value in
                    Task { @MainActor in show(value) }
                }
                if ownsDraft { sent = submission.issue; alreadySent = submission.alreadySent }
                if submission.alreadySent {
                    if let log { Feedback.discard([log]) } // no current media was submitted
                    return
                }
                // The server also cuts over-limit messages: preserving the full draft prevents losing unsent text.
                if submission.issue.number > 0, combined.utf16.count <= Feedback.limit {
                    await draft.clearSubmitted(revision: revision, from: viewID, freshContext: ownsDraft ? freshContext : nil)
                }
                Feedback.discard(files)
                let sentIDs = Set(submittedMedia.map(\.id))
                attachments.removeAll { sentIDs.contains($0.id) }
                if ownsDraft { draft.markMedia(in: viewID, hasMedia: !attachments.isEmpty) }
                await AccountStore.shared.refresh(force: true)
            } catch {
                // A failed or cancelled send does not touch the draft, and the user-selected files stay for a retry.
                if let log { Feedback.discard([log]) }
                if ownsDraft { self.error = error.localizedDescription }
            }
        }
    }
}

private extension Feedback.Status {
    /// How the issue is doing, as a word and its color.
    var progress: (title: String, tint: Color) {
        // The developer's label says more than open or closed: fixed (also before the update ships) or adopted.
        switch resolution {
        case "fixed": return (L10n.text("Fixed"), .green)
        case "adopted": return (L10n.text("Adopted"), .green)
        default: break
        }
        return switch state {
        case .closed: (L10n.text("Resolved"), .green)
        case .declined: (L10n.text("Closed"), .secondary)
        case .open: replies.isEmpty ? (L10n.text("Received"), Brand.indigo) : (L10n.text("Replied"), Brand.cyan)
        }
    }
}

#if !os(tvOS)
// MARK: Send Feedback on the Mac, iPhone and iPad
// A page of its own rather than a form: a short invitation, the three kinds as cards, a roomy editor
// with Send in its bottom bar (⌘↩), the included details in an editor of their own, and what goes
// with the message spelled out. Once the issue is
// up, a thank-you card links to it. iPhone keeps the layout with smaller type and cards without
// their blurbs, on the app's navy canvas.

private struct FeedbackPage: View {
    @Binding var kind: Feedback.Kind
    @Binding var message: String
    @Binding var context: String
    @Binding var includeDetails: Bool
    let freshContext: String
    let sending: Bool
    @Binding var sent: Feedback.Issue?
    /// The shown issue is one an identical message already opened, not a new one (#2322).
    let duplicate: Bool
    let error: String?
    let send: () -> Void
    @Binding var attachments: [Feedback.Attachment]
    @Binding var attachLog: Bool
    let progress: Double?
    let history: [Feedback.Sent]
    let statuses: [Int: Feedback.Status]
    let checking: Bool
    let checkFailed: Bool
    let read: (Feedback.Sent) -> Void
    let shown: (Feedback.Sent) -> Void
    /// Asks again how the issues are doing, after something was added to one.
    let refresh: () async -> Void
    /// Chosen files still being prepared.
    @State private var adding = 0
    @State private var attachError: String?
    /// The picture the viewer tapped in the strip, shown at full size (#468).
    @State private var previewing: Feedback.Attachment?
    #if os(iOS)
    @State private var picked: [PhotosPickerItem] = []
    #else
    @State private var importing = false
    #endif
    @FocusState private var editing: Bool
    @Environment(\.openURL) private var openURL
    @State private var accounts = AccountStore.shared
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    private var empty: Bool { message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private static let card = RoundedRectangle(cornerRadius: 14, style: .continuous)
    /// Cards and chips: a faint grey on the Mac, the settings rows' fill on iPhone and iPad.
    static var fill: Color {
        #if os(iOS)
        SettingsStyle.rowFill
        #else
        Color.primary.opacity(0.05)
        #endif
    }
    /// iPhone, or iPad in a narrow window.
    private var compact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(spacing: compact ? 22 : 28) {
                header
                pointsLink.padding(.top, compact ? -10 : -14)
                if let sent {
                    thanks(sent).transition(.scale(scale: 0.97).combined(with: .opacity))
                } else {
                    form.transition(.opacity)
                }
                if !history.isEmpty {
                    FeedbackHistory(history: history, statuses: statuses, checking: checking, failed: checkFailed, compact: compact, read: read, shown: shown,
                                    refresh: refresh)
                }
                // Signed in, what the account's other devices sent (#9435): this device keeps only its own above.
                if let others = accounts.account?.feedback.issues(besides: history.map(\.number)), !others.isEmpty {
                    FeedbackElsewhere(issues: others, compact: compact)
                }
            }
            .padding(.horizontal, compact ? Layout.gutter : 32).padding(.top, compact ? 20 : 32).padding(.bottom, 40)
            .frame(maxWidth: Layout.settingsWidth)
            .frame(maxWidth: .infinity)
            .animation(.smooth(duration: 0.35), value: sent)
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        .background { Backdrop() }
        #endif
        .screenTitle(L10n.text("Send Feedback"), width: Layout.settingsWidth)
        .task { await accounts.refresh() }
        .sheet(item: $previewing) { attachment in
            FeedbackAttachmentPreview(attachment: attachment)
        }
    }

    private var header: some View {
        let tile = RoundedRectangle(cornerRadius: compact ? 16 : 18, style: .continuous)
        return VStack(spacing: compact ? 6 : 8) {
            Image(systemName: "bubble.left.and.text.bubble.right.fill")
                .font(.system(size: compact ? 26 : 30, weight: .semibold)).foregroundStyle(.white)
                .frame(width: compact ? 60 : 68, height: compact ? 60 : 68)
                .background(LinearGradient(colors: [Brand.cyan, Brand.indigo], startPoint: .topLeading, endPoint: .bottomTrailing), in: tile)
                .overlay { tile.strokeBorder(.white.opacity(0.22), lineWidth: 0.5) }
                .shadow(color: Brand.indigo.opacity(0.45), radius: 18, y: 8)
                .padding(.bottom, 8)
            Text(L10n.text("Help Make Yingxia Better")).font(compact ? .title2.weight(.bold) : .title.weight(.bold))
            Text(L10n.text("Report a problem or share an idea. It goes straight to the developer."))
                .font(compact ? .body : .title3).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// What feedback earns, opening How Points Work.
    private var pointsLink: some View {
        let rules = AccountStore.shared.account?.points?.rules ?? .standard
        return RouteLink { PointsGuideView(offersFeedback: false) } label: {
            HStack(spacing: 6) {
                Image(systemName: "star.circle.fill").foregroundStyle(MemberCard.gold)
                Text(L10n.text("Earn points: +%lld a message, +%lld when fixed, +%lld when adopted", rules.sent, rules.fixed, rules.adopted))
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
            }
            .font(compact ? .footnote.weight(.medium) : .callout.weight(.medium))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Self.fill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: compact ? 16 : 20) {
            HStack(spacing: compact ? 10 : 12) {
                ForEach(Feedback.Kind.allCases, id: \.self) { option in
                    FeedbackKindCard(kind: option, selected: option == kind, compact: compact) { kind = option; editing = true }
                }
            }
            if let note = FeedbackComposer.attachedNote(details: includeDetails, log: attachLog) { attachedBanner(note) }
            composer
            included
            if let error = error ?? attachError {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.amber)
                    Text(error)
                }
                .font(.callout)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            details
        }
    }

    /// Above the composer, so it is read before Send: what is attached and how to turn it off (#6010).
    private func attachedBanner(_ note: String) -> some View {
        Label(note, systemImage: "info.circle.fill")
            .font(compact ? .footnote : .callout)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var composer: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                // TextEditor has no prompt: this sits where its first line starts.
                if message.isEmpty {
                    Text(kind.prompt).foregroundStyle(.tertiary).padding(.leading, 5)
                        #if os(iOS)
                        .padding(.top, 8)
                        #endif
                        .allowsHitTesting(false)
                }
                TextEditor(text: $message).steady()
                    .scrollContentBackground(.hidden)
                    .focused($editing)
            }
            #if os(macOS)
            .font(.system(size: 14))
            #endif
            .frame(minHeight: compact ? 150 : 200)
            .padding(compact ? 10 : 14)
            if !attachments.isEmpty || adding > 0 {
                attachmentStrip.padding(.horizontal, compact ? 10 : 14).padding(.bottom, compact ? 6 : 8)
            }
            Divider()
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    attachButton
                    pasteImageButton
                }
                // What is sent: the message and the included details. Not while sending: on a phone the
                // row has no room for it next to the progress and the button (#363).
                if !sending {
                    let count = Feedback.combined(message, context: includeDetails ? context : "").count
                    Text(verbatim: "\(count.formatted()) / \(Feedback.limit.formatted())")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(count > Feedback.limit ? AnyShapeStyle(Brand.amber) : AnyShapeStyle(.tertiary))
                }
                Spacer()
                if sending, let progress {
                    ProgressView(value: progress).frame(width: compact ? 56 : 110)
                    Text(progress.formatted(.percent.precision(.fractionLength(0))))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else if sending {
                    ProgressView().appControlSize(.small)
                }
                #if os(macOS)
                Text(verbatim: "⌘↩").font(.callout).foregroundStyle(.tertiary)
                #endif
                Button(action: send) {
                    Label(sending ? (progress == nil ? L10n.text("Sending…") : L10n.text("Uploading…")) : L10n.text("Send"),
                          systemImage: "paperplane.fill").lineLimit(1).fixedSize().padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent).tint(systemAccent).feedbackButton(compact ? .regular : .large)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(sending || empty || adding > 0)
            }
            .padding(.horizontal, compact ? 10 : 14).padding(.vertical, 10)
        }
        .background { Self.card.fill(Self.fill) }
        .overlay { Self.card.strokeBorder(editing ? systemAccent.opacity(0.8) : Color.primary.opacity(0.08), lineWidth: editing ? 1.5 : 1) }
        .animation(.easeOut(duration: 0.15), value: editing)
        #if os(macOS)
        // Not on iPhone: the keyboard would cover the page before it has been read.
        .onAppear { editing = true }
        #endif
    }

    private var tileSide: CGFloat { compact ? 64 : 76 }

    /// The pictures and videos going with the message, each with a button to take it out again.
    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(attachments) { attachment in
                    FeedbackAttachmentTile(attachment: attachment, side: tileSide, removable: !sending,
                                           preview: attachment.kind == .image ? { previewing = attachment } : nil) {
                        attachments.removeAll { $0.id == attachment.id }
                        Feedback.discard([attachment])
                    }
                }
                ForEach(0..<adding, id: \.self) { _ in
                    ProgressView().appControlSize(.small).frame(width: tileSide, height: tileSide)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            // Room for the remove buttons, which stick out of the tiles' corners.
            .padding(.top, 7).padding(.trailing, 7)
        }
    }

    private var attachLabel: some View {
        Label(L10n.text("Add Photos or Videos"), systemImage: "paperclip").labelStyle(.iconOnly).font(.body.weight(.medium))
    }

    private var pasteImageLabel: some View {
        Label(L10n.text("Paste Image"), systemImage: "doc.on.clipboard").labelStyle(.iconOnly).font(.body.weight(.medium))
    }

    /// Adds pictures and videos: from Photos on iPhone and iPad, from files on the Mac.
    @ViewBuilder private var attachButton: some View {
        let room = Feedback.attachmentLimit - attachments.count - adding
        #if os(iOS)
        PhotosPicker(selection: $picked, maxSelectionCount: max(room, 1), selectionBehavior: .ordered,
                     matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) { attachLabel }
            .buttonStyle(.borderless)
            .disabled(room <= 0 || sending)
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                picked = []
                add(items.map { item -> @Sendable () async throws -> URL? in { try await item.loadTransferable(type: PickedFile.self)?.url } })
            }
        #else
        Button { importing = true } label: { attachLabel }
            .buttonStyle(.borderless)
            .help(L10n.text("Add Photos or Videos"))
            .disabled(room <= 0 || sending)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .movie], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                add(urls.map { url -> @Sendable () async throws -> URL? in { url } })
            }
        #endif
    }

    private var pasteImageButton: some View {
        let room = Feedback.attachmentLimit - attachments.count - adding
        return Button(action: pasteImage) { pasteImageLabel }
            .buttonStyle(.borderless)
            .help(L10n.text("Paste Image"))
            .accessibilityLabel(L10n.text("Paste Image"))
            .disabled(room <= 0 || sending)
    }

    private func pasteImage() {
        let room = Feedback.attachmentLimit - attachments.count - adding
        guard room > 0 else {
            attachError = L10n.text("You can add up to %lld pictures or videos.", Feedback.attachmentLimit)
            return
        }
        guard let data = ClipboardImage.data() else {
            attachError = L10n.text("The clipboard doesn't contain an image.")
            return
        }
        do {
            let url = try ClipboardImage.write(data)
            add([{ url }])
        } catch {
            attachError = error.localizedDescription
        }
    }

    /// Prepares the chosen files one after another (Feedback.attachment), as many as there is room for.
    private func add(_ sources: [@Sendable () async throws -> URL?]) {
        let room = Feedback.attachmentLimit - attachments.count - adding
        attachError = sources.count > room ? L10n.text("You can add up to %lld pictures or videos.", Feedback.attachmentLimit) : nil
        let chosen = Array(sources.prefix(max(room, 0)))
        adding += chosen.count
        Task {
            for source in chosen {
                do {
                    guard let url = try await source() else { throw Feedback.Failure.unsupportedAttachment }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer {
                        if scoped { url.stopAccessingSecurityScopedResource() }
                        ClipboardImage.remove(url)
                        #if os(iOS)
                        PickedFile.remove(url)
                        #endif
                    }
                    attachments.append(try await Feedback.attachment(from: url))
                } catch {
                    attachError = error.localizedDescription
                }
                adding -= 1
            }
        }
    }

    /// The subscriptions and recent plays, sent after the message when enabled.
    private var included: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Label(L10n.text("Included Details"), systemImage: "list.bullet.rectangle.portrait")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if includeDetails, context != freshContext {
                    Button(L10n.text("Reset")) { context = freshContext }
                        .buttonStyle(.borderless).font(.subheadline)
                }
                Toggle(L10n.text("Included Details"), isOn: $includeDetails)
                    .labelsHidden()
                    #if os(macOS)
                    .toggleStyle(.switch).appControlSize(.small)
                    #endif
                    .settingsSwitch()
            }
            if includeDetails {
                TextEditor(text: $context).steady()
                    .font(.system(compact ? .footnote : .callout, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(height: compact ? 160 : 180)
                    .padding(compact ? 8 : 10)
                    .background { Self.card.fill(Self.fill) }
                    .overlay { Self.card.strokeBorder(Color.primary.opacity(0.08)) }
            }
            Text(FeedbackComposer.contextNote).font(compact ? .footnote : .callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(isOn: $attachLog) {
                Label(L10n.text("Attach Diagnostic Log"), systemImage: "doc.text.magnifyingglass")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            #if os(macOS)
            .toggleStyle(.switch).appControlSize(.small)
            #endif
            .settingsSwitch()
            .padding(.top, 6)
            Text(FeedbackComposer.logNote).font(compact ? .footnote : .callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
        .animation(.easeOut(duration: 0.2), value: includeDetails)
    }

    private var details: some View {
        let details = Feedback.details
        let language = Locale(identifier: details.language).localizedString(forIdentifier: details.language) ?? details.language
        let app = chip("app.badge.fill", "\(L10n.text("Yingxia")) \(details.app)"), system = chip(deviceSymbol, details.system)
        let model = chip("cpu", details.model), lang = chip("character.bubble", language)
        return VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("Sent with your message")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { app; system; model; lang }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { app; system }
                    HStack(spacing: 8) { model; lang }
                }
                VStack(alignment: .leading, spacing: 8) { app; system; model; lang }
            }
            Label(FeedbackComposer.note(details: includeDetails), systemImage: "globe").font(compact ? .footnote : .callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label(FeedbackComposer.mediaNote, systemImage: "photo.on.rectangle").font(compact ? .footnote : .callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Link(destination: Support.telegram) {
                Label(L10n.text("Prefer to chat? Join the Telegram group."), systemImage: "paperplane")
            }
            .font(compact ? .footnote : .callout)
        }
        .padding(.horizontal, 4)
    }

    private var deviceSymbol: String {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        #else
        "desktopcomputer"
        #endif
    }

    private func chip(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol)
            .font(compact ? .footnote : .callout).lineLimit(1).fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Self.fill, in: Capsule())
    }

    private func thanks(_ issue: Feedback.Issue) -> some View {
        let another = Button(L10n.text("Send Another")) { sent = nil; editing = true }
            .buttonStyle(.bordered).feedbackButton(.large)
        let open = Button { openURL(issue.url) } label: { Label(L10n.text("View on GitHub"), systemImage: "arrow.up.right") }
            .buttonStyle(.borderedProminent).tint(systemAccent).feedbackButton(.large)
        return VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: compact ? 48 : 56)).symbolRenderingMode(.palette).foregroundStyle(.white, .green)
                .shadow(color: .green.opacity(0.45), radius: 18, y: 6)
                .padding(.bottom, 4)
            Text(L10n.text("Thank You!")).font(.title2.weight(.bold))
            Text(L10n.text(duplicate ? "Already sent as issue #%@ on GitHub." : "Your feedback is now issue #%@ on GitHub.", String(issue.number))).font(compact ? .body : .title3).foregroundStyle(.secondary)
            if let tag = MemberTag.Kind(tier: issue.tier) {
                let note = Text(tag.note).font(.subheadline).foregroundStyle(.secondary)
                // One line when it fits; otherwise the tag over the words, so they don't wrap beside it.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { MemberTag(kind: tag); note.fixedSize() }
                    VStack(spacing: 6) { MemberTag(kind: tag); note }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { another; open }
                VStack(spacing: 10) { open; another }
            }
            .padding(.top, 10)
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, compact ? 32 : 40).padding(.horizontal, compact ? 16 : 24)
        .frame(maxWidth: .infinity)
        .background {
            Self.card.fill(Self.fill)
                .overlay { Self.card.fill(RadialGradient(colors: [Color.green.opacity(0.16), .clear], center: .top, startRadius: 0, endRadius: 260)) }
        }
        .overlay { Self.card.strokeBorder(Color.primary.opacity(0.08)) }
    }
}

/// A picture or video going with the message: its thumbnail (a picture's opens at full size), a video's
/// size, and a button to remove it.
private struct FeedbackAttachmentTile: View {
    let attachment: Feedback.Attachment
    let side: CGFloat
    let removable: Bool
    /// Opens the picture at full size; nil for a video, which the strip doesn't enlarge (#468).
    let preview: (() -> Void)?
    let remove: () -> Void
    @State private var image: Image?
    private let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let image {
                    image.resizable().scaledToFill()
                } else {
                    Image(systemName: attachment.kind == .video ? "film" : "photo").font(.title2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.primary.opacity(0.06))
                }
            }
            .frame(width: side, height: side).clipShape(shape)
            if attachment.kind == .video {
                Label(ByteCountFormatter.string(fromByteCount: attachment.size, countStyle: .file), systemImage: "play.fill")
                    .font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(.white).lineLimit(1)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: Capsule()).padding(4)
            }
        }
        .contentShape(shape)
        .onTapGesture { preview?() }
        .overlay { shape.strokeBorder(Color.primary.opacity(0.1)).allowsHitTesting(false) }
        .overlay(alignment: .topTrailing) {
            if removable {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 18)).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.65))
                }
                .buttonStyle(.plain).offset(x: 6, y: -6).accessibilityLabel(L10n.text("Remove"))
            }
        }
        .accessibilityActions {
            if let preview { Button(L10n.text("Open"), action: preview) }
        }
        .task(id: attachment.id) {
            guard let data = attachment.thumbnail else { return }
            image = feedbackImage(from: data)
        }
    }
}

/// The picture the viewer tapped in the strip, at full size.
private struct FeedbackAttachmentPreview: View {
    let attachment: Feedback.Attachment
    @Environment(\.dismiss) private var dismiss
    @State private var image: Image?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black
                if let image {
                    image.resizable().scaledToFit()
                } else {
                    ProgressView().tint(.white)
                }
            }
            .ignoresSafeArea(edges: .bottom)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
            }
            .preferredColorScheme(.dark)
        }
        .discoverSheetSize(width: 1000, height: 680)
        .task(id: attachment.id) {
            guard let data = try? Data(contentsOf: attachment.file, options: .mappedIfSafe) else { return }
            image = feedbackImage(from: data)
        }
    }
}

/// The picture in `data`, on whichever platform this builds for.
private func feedbackImage(from data: Data) -> Image? {
    #if os(macOS)
    NSImage(data: data).map { Image(nsImage: $0) }
    #else
    UIImage(data: data).map { Image(uiImage: $0) }
    #endif
}

#if !os(tvOS)
/// An image on the pasteboard, copied out to a PNG for the attachment pipeline.
private enum ClipboardImage {
    static var folder: URL { FileManager.default.temporaryDirectory.appending(path: "FeedbackClipboard", directoryHint: .isDirectory) }

    static func data() -> Data? {
        #if os(iOS)
        UIPasteboard.general.image?.pngData()
        #else
        let pasteboard = NSPasteboard.general
        if let data = pasteboard.data(forType: .png) { return data }
        if let data = pasteboard.data(forType: .tiff),
           let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) { return png }
        guard let tiff = NSImage(pasteboard: pasteboard)?.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        #endif
    }

    static func write(_ data: Data) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: UUID().uuidString + ".png")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// The copy, once Feedback.attachment has made its own.
    static func remove(_ url: URL) {
        guard url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
#endif

#if os(iOS)
/// A picture or video from Photos, copied out before the picker deletes its own copy.
private struct PickedFile: Transferable {
    let url: URL
    static var folder: URL { FileManager.default.temporaryDirectory.appending(path: "FeedbackPicked", directoryHint: .isDirectory) }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try PickedFile(copying: $0.file) }
        FileRepresentation(importedContentType: .image) { try PickedFile(copying: $0.file) }
    }

    init(copying file: URL) throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        url = Self.folder.appending(path: UUID().uuidString + "." + file.pathExtension)
        try FileManager.default.copyItem(at: file, to: url)
    }

    /// The copy, once Feedback.attachment has made its own.
    static func remove(_ url: URL) {
        if url.path.hasPrefix(folder.path) { try? FileManager.default.removeItem(at: url) }
    }
}
#endif

/// Your Feedback: the issues sent from here, by kind (Problems, Suggestions, Other, #7173), each newest
/// first with how it is doing. A kind's header folds it away. Opening an issue shows the developer's
/// replies and marks them read; a dot marks an issue, or a folded kind, with replies not read yet.
private struct FeedbackHistory: View {
    let history: [Feedback.Sent]
    let statuses: [Int: Feedback.Status]
    let checking: Bool
    let failed: Bool
    let compact: Bool
    let read: (Feedback.Sent) -> Void
    let shown: (Feedback.Sent) -> Void
    let refresh: () async -> Void
    @State private var open: Int?
    /// The kinds folded away, for this visit only.
    @State private var folded: Set<Feedback.Kind> = []
    private static let card = RoundedRectangle(cornerRadius: 14, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(L10n.text("Your Feedback"), systemImage: "tray.full")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if checking { ProgressView().appControlSize(.small) }
            }
            .padding(.horizontal, 4)
            ForEach(Feedback.grouped(history)) { group in
                header(group)
                if !folded.contains(group.kind) {
                    // Lazy, so a row is asked about when it is scrolled to and not all hundred at once.
                    LazyVStack(spacing: 0) {
                        ForEach(group.items) { item in
                            if item.id != group.items.first?.id { Divider().padding(.leading, compact ? 12 : 14) }
                            row(item).onAppear { shown(item) }
                        }
                    }
                    #if os(iOS)
                    .background { SettingsStyle.glassPlate(radius: 14) }
                    #else
                    .background { Self.card.fill(FeedbackPage.fill) }
                    .overlay { Self.card.strokeBorder(Color.primary.opacity(0.08)) }
                    #endif
                }
            }
            if failed {
                Text(L10n.text("Couldn't check for replies. Please try again later."))
                    .font(compact ? .footnote : .callout).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
        .animation(.easeOut(duration: 0.2), value: open)
        .animation(.easeOut(duration: 0.2), value: folded)
    }

    /// A kind's name and how many were sent; a tap folds or unfolds it.
    private func header(_ group: Feedback.Group) -> some View {
        let isFolded = folded.contains(group.kind)
        return Button {
            if isFolded { folded.remove(group.kind) } else { folded.insert(group.kind) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: group.kind.symbol).foregroundStyle(group.kind.tint)
                Text(group.kind.title).font(.subheadline.weight(.semibold))
                Text(verbatim: "\(group.items.count)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                // Replies not read yet are hidden in a folded kind: the dot says so.
                if isFolded, group.unread(statuses) > 0 {
                    Circle().fill(systemAccent).frame(width: 8, height: 8).accessibilityLabel(L10n.text("New Reply"))
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isFolded ? 0 : 90))
            }
            .padding(.horizontal, 4).padding(.top, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ item: Feedback.Sent) -> some View {
        let status = statuses[item.number]
        let unread = (status?.replies.count ?? 0) > item.seen
        let expanded = open == item.number
        let tag = MemberTag.Kind(tier: status?.tier ?? item.tier)
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                open = expanded ? nil : item.number
                if !expanded { read(item) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: item.kind.symbol).foregroundStyle(item.kind.tint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(compact ? .subheadline.weight(.medium) : .body.weight(.medium))
                            .lineLimit(expanded ? nil : 1)
                        HStack(spacing: 6) {
                            Text(verbatim: "#\(item.number) · \(item.date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: L10n.locale)))")
                                .font(.caption).foregroundStyle(.secondary)
                            if let tag { MemberTag(kind: tag).accessibilityLabel(tag.note) }
                        }
                    }
                    Spacer(minLength: 8)
                    if unread {
                        Circle().fill(systemAccent).frame(width: 8, height: 8).accessibilityLabel(L10n.text("New Reply"))
                    }
                    if let progress = status?.progress {
                        Text(progress.title).font(.caption.weight(.semibold)).foregroundStyle(progress.tint).lineLimit(1).fixedSize()
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(progress.tint.opacity(0.14), in: Capsule())
                    }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                FeedbackThread(item: item, status: status, tag: tag, compact: compact, refresh: refresh)
                    .padding(.leading, compact ? 0 : 26)
            }
        }
        .padding(compact ? 12 : 14)
    }
}

/// Only fetch a conversation when its account row is expanded.
struct AccountFeedbackThread: View {
    let item: Feedback.Sent
    @State private var status: Feedback.Status?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if failed {
                Text(L10n.text("Couldn't check for replies. Please try again later.")).foregroundStyle(.secondary)
            } else if status == nil {
                ProgressView().appControlSize(.small)
            }
            FeedbackThread(item: item, status: status, tag: nil, compact: true, refresh: refresh)
        }
        .task(id: item.number) { await refresh() }
    }

    private func refresh() async {
        let result = try? await Feedback.statuses(of: [item.number])[item.number]
        guard !Task.isCancelled else { return }
        failed = result == nil
        if let result {
            status = result
            Feedback.markSeen(item.number, replies: result.replies.count)
        }
    }
}

private struct FeedbackThread: View {
    let item: Feedback.Sent
    let status: Feedback.Status?
    let tag: MemberTag.Kind?
    let compact: Bool
    let refresh: () async -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let tag {
                Label(tag.note, systemImage: "bolt.fill").font(.footnote.weight(.medium)).foregroundStyle(tag.accent)
            }
            let messages = status?.conversation ?? []
            if messages.isEmpty && status != nil {
                Text(L10n.text("No replies yet. They'll appear here.")).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(messages.indices, id: \.self) { index in
                let message = messages[index]
                let author = message.fromSender ? L10n.text("You") : L10n.text("Developer")
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "\(author) · \(message.reply.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.locale)))")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(Feedback.reply(message.reply.text)).font(compact ? .callout : .body)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                .padding(compact ? 10 : 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(message.fromSender ? systemAccent.opacity(0.08) : Color.primary.opacity(0.04),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if item.key != nil {
                FeedbackDetailsComposer(item: item, compact: compact, refresh: refresh)
            }
            Button { openURL(item.url) } label: { Label(L10n.text("View on GitHub"), systemImage: "arrow.up.right") }
                .buttonStyle(.borderless).font(.callout)
        }
    }
}

/// Feedback the signed-in account sent from other devices (#9435), as Settings › Account › Your Feedback lists it: what it
/// was, when, and how it's doing. The replies are kept with the device that sent it, so a row opens the issue itself.
private struct FeedbackElsewhere: View {
    let issues: [Account.Feedback.Issue]
    let compact: Bool
    @State private var showsAll = false
    @Environment(\.openURL) private var openURL
    private static let card = RoundedRectangle(cornerRadius: 14, style: .continuous)
    private static let first = 10

    var body: some View {
        let shown = showsAll ? issues : Array(issues.prefix(Self.first))
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(L10n.text("Your Feedback") + " · " + L10n.text("Account"), systemImage: "person.crop.circle")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Text(verbatim: "\(issues.count)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(shown) { issue in
                    if issue.id != shown.first?.id { Divider().padding(.leading, compact ? 12 : 14) }
                    row(issue)
                }
            }
            #if os(iOS)
            .background { SettingsStyle.glassPlate(radius: 14) }
            #else
            .background { Self.card.fill(FeedbackPage.fill) }
            .overlay { Self.card.strokeBorder(Color.primary.opacity(0.08)) }
            #endif
            if shown.count < issues.count {
                Button(L10n.text("Show All")) { showsAll = true }
                    .buttonStyle(.borderless).font(.callout).padding(.horizontal, 4)
                    .accessibilityIdentifier("feedback.elsewhere.all")
            }
        }
        .accessibilityIdentifier("feedback.elsewhere")
    }

    private func row(_ issue: Account.Feedback.Issue) -> some View {
        let day = Date(timeIntervalSince1970: issue.sent).formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: L10n.locale))
        let tint = AccountView.statusTint(issue.status)
        return Button {
            if let url = URL(string: "https://github.com/jo32/tvbox-silicon/issues/\(issue.number)") { openURL(url) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: AccountView.statusSymbol(issue.status)).foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(issue.title.isEmpty ? L10n.text("Feedback #%lld", issue.number) : issue.title)
                        .font(compact ? .subheadline.weight(.medium) : .body.weight(.medium)).lineLimit(1)
                    Text(verbatim: issue.title.isEmpty ? day : "#\(issue.number) · \(day)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                StatusPill(text: AccountView.statusText(issue.status), tint: tint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(compact ? 12 : 14)
    }
}

/// Add Details (#7234, #6980, #8800): more words, pictures and videos for an issue already sent, posted under it as a comment. Folded
/// into one button until asked for; the editor and its pictures stay in the row, with no sheet over the page.
private struct FeedbackDetailsComposer: View {
    let item: Feedback.Sent
    let compact: Bool
    let refresh: () async -> Void
    @State private var editing = false
    @State private var text = ""
    @State private var pictures: [Feedback.Attachment] = []
    @State private var adding = 0
    @State private var sending = false
    @State private var progress: Double?
    @State private var error: String?
    @State private var added = false
    /// The picture the viewer tapped in the strip, shown at full size, as in the first message (#10540).
    @State private var previewing: Feedback.Attachment?
    #if os(iOS)
    @State private var picked: [PhotosPickerItem] = []
    #else
    @State private var importing = false
    #endif
    @FocusState private var focused: Bool
    private static let card = RoundedRectangle(cornerRadius: 10, style: .continuous)
    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var room: Int { Feedback.attachmentLimit - pictures.count - adding }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if editing {
                editor
            } else {
                Button { editing = true; added = false; focused = true } label: {
                    Label(L10n.text("Reply"), menuIcon: "square.and.pencil")
                }
                .buttonStyle(.borderless).font(.callout)
                .accessibilityIdentifier("feedback.details.add")
                if added {
                    Label(L10n.text("Added to issue #%@.", String(item.number)), systemImage: "checkmark.circle.fill")
                        .font(.footnote).foregroundStyle(.green)
                }
            }
            if let error {
                Text(error).font(.footnote).foregroundStyle(Brand.rose).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { if !sending { Feedback.discard(pictures) } }
        .sheet(item: $previewing) { attachment in
            FeedbackAttachmentPreview(attachment: attachment)
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextEditor(text: $text).steady()
                .focused($focused)
                .font(compact ? .callout : .body)
                .scrollContentBackground(.hidden)
                .frame(height: compact ? 96 : 110)
                .padding(8)
                .background { Self.card.fill(Color.primary.opacity(0.05)) }
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(L10n.text("What would you like to add?")).font(compact ? .callout : .body).foregroundStyle(.tertiary)
                            .padding(.horizontal, 13).padding(.vertical, 16).allowsHitTesting(false)
                    }
                }
                .disabled(sending)
                .accessibilityIdentifier("feedback.details.text")
            if !pictures.isEmpty || adding > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(pictures) { picture in
                            FeedbackAttachmentTile(attachment: picture, side: 56, removable: !sending,
                                                   preview: picture.kind == .image ? { previewing = picture } : nil) {
                                Feedback.discard([picture])
                                pictures.removeAll { $0.id == picture.id }
                            }
                        }
                        ForEach(0..<adding, id: \.self) { _ in ProgressView().frame(width: 56, height: 56) }
                    }
                    .padding(.top, 6).padding(.trailing, 6)
                }
            }
            HStack(spacing: 12) {
                pictureButton
                Spacer(minLength: 8)
                Button(L10n.text("Cancel")) {
                    Feedback.discard(pictures)
                    pictures = []; text = ""; error = nil; editing = false
                }
                .buttonStyle(.borderless).disabled(sending)
                Button(action: send) {
                    if sending {
                        Text(progress.map { L10n.text("Uploading… %@", $0.formatted(.percent.precision(.fractionLength(0)))) } ?? L10n.text("Sending…"))
                    } else {
                        Text(L10n.text("Send"))
                    }
                }
                .buttonStyle(.borderedProminent).tint(systemAccent).appControlSize(.small)
                .disabled(sending || empty || adding > 0)
                .accessibilityIdentifier("feedback.details.send")
            }
            .font(.callout)
            Text(FeedbackComposer.mediaNote).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Pictures and videos (#8800), as a first message takes: from Photos on iPhone and iPad, from files on the Mac.
    /// Each picture is made at most 2000 px a side (`Feedback.attachment`).
    @ViewBuilder private var pictureButton: some View {
        let label = Label(L10n.text("Add Photos or Videos"), menuIcon: "photo")
        #if os(iOS)
        PhotosPicker(selection: $picked, maxSelectionCount: max(room, 1), selectionBehavior: .ordered, matching: .any(of: [.images, .videos]),
                     preferredItemEncoding: .current) { label }
            .buttonStyle(.borderless)
            .disabled(room <= 0 || sending)
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                picked = []
                add(items.map { item -> @Sendable () async throws -> URL? in { try await item.loadTransferable(type: PickedFile.self)?.url } })
            }
        #else
        Button { importing = true } label: { label }
            .buttonStyle(.borderless)
            .disabled(room <= 0 || sending)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .movie], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                add(urls.map { url -> @Sendable () async throws -> URL? in { url } })
            }
        #endif
    }

    private func add(_ sources: [@Sendable () async throws -> URL?]) {
        error = sources.count > room ? L10n.text("You can add up to %lld pictures or videos.", Feedback.attachmentLimit) : nil
        let chosen = Array(sources.prefix(max(room, 0)))
        adding += chosen.count
        Task {
            for source in chosen {
                do {
                    guard let url = try await source() else { throw Feedback.Failure.unsupportedAttachment }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer {
                        if scoped { url.stopAccessingSecurityScopedResource() }
                        #if os(iOS)
                        PickedFile.remove(url)
                        #endif
                    }
                    pictures.append(try await Feedback.attachment(from: url))
                } catch {
                    self.error = error.localizedDescription
                }
                adding -= 1
            }
        }
    }

    private func send() {
        guard !sending, !empty else { return }
        sending = true; error = nil; progress = nil
        let show: @MainActor (Double) -> Void = { progress = $0 }
        Task {
            defer { sending = false; progress = nil }
            do {
                try await Feedback.addDetails(text, to: item, pictures: pictures) { value in
                    Task { @MainActor in show(value) }
                }
                Feedback.discard(pictures)
                pictures = []; text = ""; editing = false; added = true
                await refresh()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private extension View {
    /// The page's buttons: capsules on iPhone and iPad, like the app's other buttons there.
    @ViewBuilder func feedbackButton(_ size: ControlSize) -> some View {
        #if os(iOS)
        appControlSize(size).buttonBorderShape(.capsule)
        #else
        appControlSize(size)
        #endif
    }
}

/// One kind of feedback as a card: its symbol, name and (with room) a line on what it is for.
private struct FeedbackKindCard: View {
    let kind: Feedback.Kind
    let selected: Bool
    var compact = false
    let action: () -> Void
    @State private var hovering = false
    private let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: compact ? 8 : 10) {
                HStack(alignment: .top) {
                    KubaiArt(artwork: kind.artwork, side: compact ? 30 : 32) {
                        Image(systemName: kind.symbol)
                            .font(.system(size: compact ? 14 : 15, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: compact ? 30 : 32, height: compact ? 30 : 32)
                            .background(kind.tint.gradient, in: RoundedRectangle(cornerRadius: compact ? 8 : 9, style: .continuous))
                    }
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(selected ? AnyShapeStyle(kind.tint) : AnyShapeStyle(.tertiary))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title).font(compact ? .subheadline.weight(.semibold) : .headline).lineLimit(1)
                    if !compact { Text(kind.blurb).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
            .padding(compact ? 12 : 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                #if os(iOS)
                SettingsStyle.glassPlate(radius: 14)
                    .overlay { shape.fill(selected ? kind.tint.opacity(0.14) : Color.primary.opacity(hovering ? 0.03 : 0)) }
                #else
                shape.fill(FeedbackPage.fill)
                    .overlay { shape.fill(selected ? kind.tint.opacity(0.14) : Color.primary.opacity(hovering ? 0.03 : 0)) }
                #endif
            }
            .overlay {
                #if os(iOS)
                shape.strokeBorder(selected ? kind.tint.opacity(0.85) : Color.primary.opacity(hovering ? 0.14 : 0), lineWidth: selected ? 1.5 : 1)
                #else
                shape.strokeBorder(selected ? kind.tint.opacity(0.85) : Color.primary.opacity(hovering ? 0.14 : 0.08), lineWidth: selected ? 1.5 : 1)
                #endif
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: selected)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private extension Feedback.Kind {
    var symbol: String {
        switch self {
        case .bug: "ladybug.fill"
        case .idea: "lightbulb.fill"
        case .other: "ellipsis.bubble.fill"
        }
    }
    /// The Kubai still for the kind's card, in its tint.
    var artwork: String {
        switch self {
        case .bug: "k-bug-rose"
        case .idea: "k-lightbulb-orange"
        case .other: "k-message-circle-indigo"
        }
    }
    var tint: Color {
        switch self {
        case .bug: Brand.rose
        case .idea: .orange
        case .other: Brand.indigo
        }
    }
    var blurb: String {
        switch self {
        case .bug: L10n.text("Something isn't working")
        case .idea: L10n.text("An idea or a wish")
        case .other: L10n.text("Anything else")
        }
    }
    /// The editor's prompt, asking for what helps most with this kind.
    var prompt: String {
        switch self {
        case .bug: L10n.text("What happened? What did you expect instead?")
        case .idea: L10n.text("What would make Yingxia better for you?")
        case .other: L10n.text("What's on your mind?")
        }
    }
}
#endif

#if os(tvOS)
/// Settings › Telegram Group: Apple TV can't open the invite, so it goes to a phone as a QR code.
struct TelegramGroupView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        TVSettingsSubpage(symbol: "paperplane", title: L10n.text("Telegram Group"), subtitle: L10n.text("Chat with the developer and other users")) {
            VStack(spacing: 24) {
                if let image = QRCode.image(Support.telegram.absoluteString) {
                    Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 320, height: 320).padding(24)
                        .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        // Nothing else here takes focus, and Back with nothing focused would leave the app.
                        .loadingFocus(takeFocus: true) { dismiss() }
                }
                Text(L10n.text("Scan with your iPhone to join the group.")).font(.system(size: 24)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
    }
}
#endif
