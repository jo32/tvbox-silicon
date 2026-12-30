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

    @Test func aRestoredDraftIsOfferedOncePerLaunchAndNeverOnItsOwn() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "FeedbackDraft/draft.json")
        // Typed in this launch: no offer, however often the page is opened.
        let typed = FeedbackDraft(file: file), view = UUID()
        await typed.load()
        typed.open(view, freshContext: "", includeDetailsDefault: true)
        typed.message = "quota was full yesterday"
        #expect(!typed.shouldPromptToSend)
        typed.close(view)
        await typed.save()

        // Read back on the next launch: offered until answered, and answering is not saved.
        let restored = FeedbackDraft(file: file)
        await restored.load()
        #expect(restored.shouldPromptToSend)
        restored.dismissSendPrompt()
        #expect(!restored.shouldPromptToSend)
        let nextLaunch = FeedbackDraft(file: file)
        await nextLaunch.load()
        #expect(nextLaunch.shouldPromptToSend)
        // Editing the text makes it an ordinary draft again.
        nextLaunch.message = "quota was full yesterday, with more detail"
        #expect(!nextLaunch.shouldPromptToSend)
        await nextLaunch.save()

        // A whitespace-only saved draft is not offered, and a sent draft stops being offered.
        let blank = FeedbackDraft(file: file)
        await blank.load()
        blank.message = "  \n"
        await blank.save()
        let reopenedBlank = FeedbackDraft(file: file)
        await reopenedBlank.load()
        #expect(!reopenedBlank.shouldPromptToSend)
        reopenedBlank.message = "send me"
        await reopenedBlank.save()
        let toSend = FeedbackDraft(file: file), sendView = UUID()
        await toSend.load()
        #expect(toSend.shouldPromptToSend)
        toSend.open(sendView, freshContext: "", includeDetailsDefault: true)
        #expect(await toSend.clearSubmitted(revision: toSend.revision, from: sendView, freshContext: nil))
        #expect(!toSend.shouldPromptToSend)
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

}
