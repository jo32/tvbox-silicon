import Foundation
import Observation

/// Questions that an import stops to ask the viewer (#1682: a picked file named like one already added), each shown on
/// the page that started the import and one at a time.
///
/// - Scoped per presenter: a question belongs to the page (`presenter`) whose import asked it, and only that page shows
///   it. Every page that can pick a file attaches the alert, and a sheet's page and the page under it are both on
///   screen, so a shared question would be shown twice or on the wrong page.
/// - Serialized: only the oldest waiting question is shown, whichever page asked it. A later question, from the same
///   page or another one, waits until the one before it is answered.
/// - Resumed once: every question's continuation is resumed exactly once, by its answer, or with `fallback` when its
///   page goes away (`dismiss(presenter:)`). An answer that comes after that, or one for a question that is not shown
///   yet, changes nothing.
@MainActor @Observable public final class PromptQueue<Question: Sendable, Answer: Sendable> {
    /// A waiting question.
    public struct Prompt: Identifiable, Sendable {
        public let id: UUID
        /// The page that asked it.
        public let presenter: UUID
        public let question: Question
    }

    private struct Waiting {
        let prompt: Prompt
        let continuation: CheckedContinuation<Answer, Never>
    }

    /// The questions still waiting for an answer, oldest first.
    private var waiting: [Waiting] = []
    /// What a question that is dropped without an answer returns (for an import: Cancel, which writes nothing).
    private let fallback: Answer

    public init(fallback: Answer) { self.fallback = fallback }

    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var active: Set<UUID> = []

    public func appear(_ presenter: UUID) { active.insert(presenter) }

    /// A picker can finish after its sheet has gone away.
    public func start(_ presenter: UUID, operation: @escaping @MainActor () async -> Void) {
        guard active.contains(presenter), tasks[presenter] == nil else { return }
        tasks[presenter] = Task {
            guard !Task.isCancelled else { return }
            await operation()
            if !Task.isCancelled { tasks[presenter] = nil }
        }
    }

    public func dismissAll() {
        for presenter in active { dismiss(presenter: presenter) }
    }

    /// Asks `question` on the page `presenter` and waits for its answer, after the questions asked before it.
    public func ask(_ question: Question, presenter: UUID) async -> Answer {
        guard !Task.isCancelled, active.contains(presenter) else { return fallback }
        let prompt = Prompt(id: UUID(), presenter: presenter, question: question)
        return await withCheckedContinuation { continuation in
            waiting.append(Waiting(prompt: prompt, continuation: continuation))
        }
    }

    /// The question the page `presenter` shows now: the oldest waiting question, when that page asked it.
    public func current(for presenter: UUID) -> Prompt? {
        guard let first = waiting.first, first.prompt.presenter == presenter else { return nil }
        return first.prompt
    }

    /// How many questions are waiting.
    public var count: Int { waiting.count }

    /// Answers the shown question `id`. Returns false and changes nothing when `id` is not the question shown now: it
    /// was answered or dropped already, or it is still waiting behind another one.
    @discardableResult public func answer(_ id: UUID, with answer: Answer) -> Bool {
        guard let first = waiting.first, first.prompt.id == id else { return false }
        waiting.removeFirst()
        first.continuation.resume(returning: answer)
        return true
    }

    /// Drops every question the page `presenter` asked, shown or waiting, each answered with `fallback` (the page went
    /// away, so nothing can answer them any more).
    public func dismiss(presenter: UUID) {
        active.remove(presenter)
        tasks.removeValue(forKey: presenter)?.cancel()
        let dropped = waiting.filter { $0.prompt.presenter == presenter }
        guard !dropped.isEmpty else { return }
        waiting.removeAll { $0.prompt.presenter == presenter }
        for item in dropped { item.continuation.resume(returning: fallback) }
    }
}

/// What a file picker picked, given out once the picker has left the screen, so a question can be shown after it.
///
/// iOS closes the picker by itself and may report the files before or after that: files reported after the picker had
/// closed were dropped, and nothing was imported or shown (1.8.60).
public struct PickerHandoff<Value> {
    private var isClosed = false
    private var waiting: Value?

    public init() {}

    /// A new picker is shown; what an earlier one left behind is gone.
    public mutating func opened() { isClosed = false; waiting = nil }

    /// The picker reported `value`: returned to be used now when the picker has already closed, else kept until it does.
    public mutating func picked(_ value: Value) -> Value? {
        guard !isClosed else { return value }
        waiting = value
        return nil
    }

    /// The picker left the screen: returns what it had picked, if it has reported it.
    public mutating func closed() -> Value? {
        isClosed = true
        defer { waiting = nil }
        return waiting
    }
}

public enum ImportConflictChoice: Sendable { case replace, keepBoth, cancel }

extension ImportedFiles {
    /// Books and subscriptions share a picker. Do not release either for import until
    /// the viewer accepts all conflicts against the current contents of the folder.
    /// `own` and `others` are the subscription addresses of this profile and of the others: a file only another
    /// profile added is no clash (`settledNames`, #11015).
    @MainActor public static func resolve(_ files: [URL], allowBooks: Bool = true, own: [String] = [], others: [String] = [], ask: (Plan) async -> ImportConflictChoice)
        async -> (books: [URL], files: [URL], plan: Plan, choice: ImportConflictChoice)? {
        var books: [URL] = [], rest: [URL] = []
        for file in files {
            if allowBooks && isLocalBook(file) { books.append(file) } else { rest.append(file) }
        }
        let picked = rest.map(\.lastPathComponent)
        func current() -> Plan {
            let existing = Set(names())
            return plan(forNames: picked, existing: existing, settled: settledNames(for: rest, existing: existing, own: own, others: others))
        }
        var proposed = current()
        while proposed.hasConflicts {
            guard !Task.isCancelled else { return nil }
            let choice = await ask(proposed)
            guard choice != .cancel, !Task.isCancelled else { return nil }
            let updated = current()
            if updated == proposed { return (books, rest, proposed, choice) }
            proposed = updated
        }
        return (books, rest, proposed, .replace)
    }

    /// A picked file that is a local novel rather than a subscription: EPUB and PDF always, TXT unless
    /// its head reads as a live playlist (the parser's own sniff, on a prefix so a long novel is not
    /// decoded whole just to route it).
    private static func isLocalBook(_ file: URL) -> Bool {
        guard let format = NovelLocalBook.Format.from(name: file.lastPathComponent) else { return false }
        guard format == .txt else { return true }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return !Subscription.isLivePlaylist(Data(data.prefix(262_144)), origin: file)
    }
}
