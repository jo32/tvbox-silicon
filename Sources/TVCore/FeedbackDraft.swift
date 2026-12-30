import Foundation
import Observation

/// The one unsent text draft belonging to a profile on this device (#7572). The file carries only handwritten
/// message text, the chosen kind and privacy switches, never a generated context, diagnostic log or attachment.
/// An editor is shared by the profile's windows, so a late send may clear only the revision it actually sent.
@MainActor @Observable public final class FeedbackDraft {
    private struct Record: Codable, Equatable, Sendable {
        var revision = UUID()
        var message = ""
        var kind = Feedback.Kind.bug
        var includeDetails: Bool
        var attachLog = true
        /// The context was redacted or edited. If the editor is reopened without that context, leave it off.
        var detailsEdited = false
    }
    private var record: Record
    /// Nil for isolated QA, which keeps nothing.
    @ObservationIgnored private let disk: Disk?
    /// A corrupt or unreadable old draft is not overwritten.
    @ObservationIgnored private var readFailed = false
    @ObservationIgnored private var unsaved = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private static let saveInterval = Duration.seconds(1)
    /// The saved draft was read: the page shows the editor then.
    public private(set) var isLoaded: Bool
    @ObservationIgnored private var openViews: Set<UUID> = []
    @ObservationIgnored private var mediaViews: Set<UUID> = []
    private var submitting: Set<UUID> = []
    /// The composer still shows its ordinary live context. It is held in memory only while a page is open.
    public private(set) var context = ""
    public private(set) var storageFailed = false
    /// A non-empty draft was read back from disk and its text is still untouched (#1839): the page may
    /// offer to send it in one tap. A draft typed in this launch is never marked, and nothing is sent
    /// without that tap, so a restored draft is never posted silently.
    public private(set) var restoredUnsent = false
    /// The offer was answered in this launch. It is not saved: the next launch offers again, while
    /// reopening the page in this launch does not ask twice.
    private var sendPromptDismissed = false

    public init(file: URL?, includeDetails: Bool = true) {
        disk = file.map(Disk.init)
        isLoaded = file == nil
        record = Record(includeDetails: includeDetails)
    }

    /// Reads the saved draft, once, off the main thread.
    public func load() async {
        guard !isLoaded, let disk else { return }
        let saved: Record?, failed: Bool
        do { saved = try await disk.read(); failed = false } catch { saved = nil; failed = true }
        // Another window may have asked too, and be edited by now.
        guard !isLoaded else { return }
        if let saved {
            record = saved
            restoredUnsent = !saved.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if failed { readFailed = true; storageFailed = true }
        isLoaded = true
    }

    public var revision: UUID { record.revision }
    public var isSubmitting: Bool { submitting.contains(revision) }
    /// Two windows share a draft: the same revision should not start two submissions while the first waits.
    public func beginSubmission(_ revision: UUID) -> Bool {
        guard record.revision == revision else { return false }
        return submitting.insert(revision).inserted
    }
    public func endSubmission(_ revision: UUID) { submitting.remove(revision) }

    /// Whether the page should offer one-tap sending of the restored draft right now. Editing the
    /// text, answering the offer, or a send already running each take the offer away; a send the
    /// server refuses (its caps are only known from that refusal) leaves the draft for the next launch.
    public var shouldPromptToSend: Bool {
        restoredUnsent && !sendPromptDismissed && !isSubmitting
            && !record.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    public func dismissSendPrompt() { sendPromptDismissed = true }

    public var message: String {
        get { record.message }
        set {
            // Once the text is being edited it is an ordinary draft again, not one awaiting the offer.
            if newValue != record.message { restoredUnsent = false }
            change { $0.message = newValue }
        }
    }
    public var kind: Feedback.Kind { get { record.kind } set { change { $0.kind = newValue } } }
    public var includeDetails: Bool { record.includeDetails }
    public var attachLog: Bool { get { record.attachLog } set { change { $0.attachLog = newValue } } }

    public func open(_ id: UUID, freshContext: String, includeDetailsDefault: Bool) {
        guard !openViews.contains(id) else { return }
        if openViews.isEmpty {
            if record.message.isEmpty {
                record = Record(includeDetails: includeDetailsDefault)
            } else {
                // A reopened page can have a different set of attachments or new details. An older send must not
                // clear the newly presented draft, even if its handwritten message happens to be identical.
                touch()
                if record.detailsEdited { change { $0.includeDetails = false } }
            }
            context = freshContext
        }
        openViews.insert(id)
    }

    public func close(_ id: UUID) {
        openViews.remove(id)
        mediaViews.remove(id)
        if openViews.isEmpty { context = "" }
    }

    public func setContext(_ text: String, freshContext: String) {
        guard context != text else { return }
        context = text
        let old = revision
        change { $0.detailsEdited = text != freshContext }
        if revision == old { touch() } // the bool may not change, but the draft sent would
    }

    public func setIncludeDetails(_ value: Bool, freshContext: String) {
        if value, context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { context = freshContext }
        change {
            $0.includeDetails = value
            if value, context == freshContext { $0.detailsEdited = false }
        }
    }

    /// Keep only the fact that a view has media, never its data or file path. A send in a different window
    /// cannot erase the text belonging to those still-unsent pictures.
    public func markMedia(in id: UUID, hasMedia: Bool) {
        guard openViews.contains(id) else { return }
        if hasMedia { mediaViews.insert(id) } else { mediaViews.remove(id) }
    }
    public func attachmentsChanged(in id: UUID, hasMedia: Bool) {
        guard openViews.contains(id) else { return }
        markMedia(in: id, hasMedia: hasMedia)
        touch()
    }

    /// The receipt must be for the current snapshot. A failed write/deletion leaves the message in memory.
    @discardableResult public func clearSubmitted(revision: UUID, from id: UUID, freshContext: String?) async -> Bool {
        guard record.revision == revision, mediaViews.subtracting([id]).isEmpty else { return false }
        var next = record
        next.message = ""; next.detailsEdited = false; next.revision = UUID()
        if let disk {
            guard !readFailed else { return false }
            guard await disk.write(next) else { storageFailed = true; return false }
            storageFailed = false
            // Text typed meanwhile stays; its own save follows this one.
            guard record.revision == revision else { return false }
        }
        saveTask?.cancel(); saveTask = nil; unsaved = false
        restoredUnsent = false; sendPromptDismissed = false
        record = next
        context = openViews.isEmpty ? "" : (freshContext ?? context)
        return true
    }

    private func change(_ edit: (inout Record) -> Void) {
        var next = record
        edit(&next)
        guard next != record else { return }
        next.revision = UUID()
        record = next
        scheduleSave()
    }

    private func touch() { change { $0.revision = UUID() } }

    // MARK: Saving

    /// Saves within `saveInterval` of a change, however long the typing goes on: at each key, a write would run for
    /// every letter.
    private func scheduleSave() {
        unsaved = true
        guard saveTask == nil, disk != nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: Self.saveInterval)
            guard !Task.isCancelled else { return }
            await self?.save()
        }
    }

    /// Saves what isn't saved yet, now: the page closes, or the app leaves the screen. Returns once it is on disk.
    public func save() async {
        guard let value = takeUnsaved(), let disk else { return }
        storageFailed = await !disk.write(value)
    }

    /// `save()` for an app about to quit, which waits for the file. The writing itself still runs off the main thread.
    public func saveBeforeQuitting() {
        guard let disk else { return }
        if let value = takeUnsaved() { disk.enqueue(value) }
        disk.finish()
    }

    private func takeUnsaved() -> Record? {
        saveTask?.cancel(); saveTask = nil
        guard unsaved, disk != nil, !readFailed else { return nil }
        unsaved = false
        return record
    }

    /// The draft's file, read and written on a queue of its own, in the order asked for.
    private final class Disk: Sendable {
        private let file: URL
        private let queue = DispatchQueue(label: "tvbox.feedback-draft", qos: .userInitiated)
        init(_ file: URL) { self.file = file }

        /// Nil when no draft is saved.
        func read() async throws -> Record? {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [file] in
                    continuation.resume(with: Result {
                        do { return try JSONDecoder().decode(Record.self, from: Data(contentsOf: file)) }
                        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
                    })
                }
            }
        }
        func write(_ value: Record) async -> Bool {
            await withCheckedContinuation { continuation in
                queue.async { [file] in continuation.resume(returning: Self.save(value, to: file)) }
            }
        }
        func enqueue(_ value: Record) { queue.async { [file] in _ = Self.save(value, to: file) } }
        func finish() { queue.sync {} }

        /// Write atomically, with the containing directory excluded from device backup first. There is no
        /// UserDefaults, app backup or iCloud key for this file.
        private static func save(_ value: Record, to file: URL) -> Bool {
            let manager = FileManager.default
            do {
                if value.message.isEmpty {
                    if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
                } else {
                    var folder = file.deletingLastPathComponent()
                    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                    #if !os(tvOS)
                    var attributes = URLResourceValues()
                    attributes.isExcludedFromBackup = true
                    try folder.setResourceValues(attributes)
                    #endif
                    try JSONEncoder().encode(value).write(to: file, options: .atomic)
                }
                return true
            } catch { return false }
        }
    }
}
