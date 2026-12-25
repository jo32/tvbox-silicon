import Foundation
import Testing
@testable import TVCore

@MainActor struct FeedbackDraftTests {
    @Test func textAndPrivacyChoicesSurviveReopenWithoutContextOrMedia() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "FeedbackDraft/draft.json")
        let draft = FeedbackDraft(file: file), view = UUID()
        draft.open(view, freshContext: "private generated history", includeDetailsDefault: true)
        draft.kind = .idea
        // The draft itself has no server character limit.
        let message = String(repeating: "line 🌱\n", count: 1400)
        draft.message = message
        draft.setContext("redacted private details", freshContext: "private generated history")
        draft.attachLog = false
        draft.attachmentsChanged(in: view, hasMedia: true)
        draft.close(view)
        await draft.save()
        #expect(draft.context.isEmpty)
        #expect(!draft.storageFailed)
        let bytes = try Data(contentsOf: file)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(json.keys) == ["message", "kind", "includeDetails", "attachLog", "detailsEdited", "revision"])
        #expect(json["message"] as? String == message)
        #expect(!String(decoding: bytes, as: UTF8.self).contains("private"))
        #if !os(tvOS)
        #expect(try file.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #endif

        let reopened = FeedbackDraft(file: file)
        #expect(!reopened.isLoaded)
        await reopened.load()
        reopened.open(UUID(), freshContext: "new private history", includeDetailsDefault: true)
        #expect(reopened.message == message)
        #expect(reopened.kind == .idea)
        #expect(!reopened.includeDetails && !reopened.attachLog)
        // Editing or redacting the original context means it must not be silently included again.
        reopened.setIncludeDetails(true, freshContext: "new private history")
        #expect(reopened.includeDetails)
    }

    @Test func lateReceiptCannotEraseNewerOrOtherProfileDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = FeedbackDraft(file: root.appending(path: "a/draft.json"))
        let b = FeedbackDraft(file: root.appending(path: "b/draft.json"))
        let viewA = UUID(), viewB = UUID()
        a.open(viewA, freshContext: "", includeDetailsDefault: true)
        b.open(viewB, freshContext: "", includeDetailsDefault: true)
        a.message = "original"
        b.message = "separate profile"
        let sent = a.revision
        #expect(a.beginSubmission(sent))
        #expect(!a.beginSubmission(sent))
        a.message = "newer text"
        #expect(!a.isSubmitting)
        a.endSubmission(sent)
        #expect(await !a.clearSubmitted(revision: sent, from: viewA, freshContext: nil))
        await a.save(); await b.save()
        let savedA = FeedbackDraft(file: root.appending(path: "a/draft.json"))
        await savedA.load()
        #expect(savedA.message == "newer text")
        let anotherWindow = UUID()
        a.open(anotherWindow, freshContext: "", includeDetailsDefault: true)
        a.attachmentsChanged(in: anotherWindow, hasMedia: true)
        #expect(await !a.clearSubmitted(revision: a.revision, from: viewA, freshContext: nil))
        a.close(anotherWindow)
        #expect(await a.clearSubmitted(revision: a.revision, from: viewA, freshContext: nil))
        #expect(a.message.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "a/draft.json").path))
        let savedB = FeedbackDraft(file: root.appending(path: "b/draft.json"))
        await savedB.load()
        #expect(savedB.message == "separate profile")
    }

    @Test func aCorruptDraftIsNeverOverwrittenByAnotherAttempt() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "draft.json")
        let original = Data("unreadable old draft".utf8)
        try original.write(to: file)
        let draft = FeedbackDraft(file: file), view = UUID()
        await draft.load()
        draft.open(view, freshContext: "", includeDetailsDefault: true)
        draft.message = "new text stays in memory"
        await draft.save()
        draft.saveBeforeQuitting()
        #expect(draft.storageFailed)
        #expect(await !draft.clearSubmitted(revision: draft.revision, from: view, freshContext: nil))
        #expect(try Data(contentsOf: file) == original)
        #expect(draft.message == "new text stays in memory")
    }

    /// Typing never waits for the file, and quitting loses none of it.
    @Test func quittingSavesTheLastLetters() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "draft.json"), draft = FeedbackDraft(file: file)
        await draft.load()
        for length in 1...50 { draft.message = String(repeating: "a", count: length) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        draft.saveBeforeQuitting()
        let saved = FeedbackDraft(file: file)
        await saved.load()
        #expect(saved.message.count == 50)
        // Without quitting or leaving, a change is saved by itself.
        draft.message = "by itself"
        for _ in 0..<100 where try !String(decoding: Data(contentsOf: file), as: UTF8.self).contains("by itself") {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(try String(decoding: Data(contentsOf: file), as: UTF8.self).contains("by itself"))
    }

    @Test func reopeningAnEmptyFormPreservesExistingDefaultBehaviour() {
        let draft = FeedbackDraft(file: nil), first = UUID()
        draft.open(first, freshContext: "first", includeDetailsDefault: false)
        #expect(draft.kind == .bug && !draft.includeDetails && draft.attachLog)
        draft.kind = .other; draft.attachLog = false
        draft.close(first)
        draft.open(UUID(), freshContext: "second", includeDetailsDefault: true)
        #expect(draft.kind == .bug && draft.includeDetails && draft.attachLog)
    }

    @Test func duplicateReceiptIsDistinguishedWithoutSendingAnything() async throws {
        let suite = "feedback-draft-test-" + UUID().uuidString
        nonisolated(unsafe) let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let issue = Feedback.Issue(number: 1, url: try #require(URL(string: "https://example.com/1")))
        Feedback.remember(issue, message: "already sent", kind: .bug, defaults: defaults)
        let result = try await Feedback.submit("already sent", kind: .idea, defaults: defaults)
        #expect(result.alreadySent)
        #expect(result.issue.number == issue.number)
    }
}
