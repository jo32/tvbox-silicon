import Foundation
import Testing
@testable import TVCore

struct SpeechRecognitionAvailabilityTests {
    @Test func listenerWithIncompleteModelFolderReportsTheRelevantError() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "speech-availability-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // The factory must reject an incomplete folder before attempting to load a model.
        do {
            _ = try SpeechRecognition.listener(folder: folder, language: .automatic)
            Issue.record("Listener unexpectedly accepted an empty model folder")
        } catch SpeechSubtitleError.missingModel {
            #expect(SpeechRecognition.isAvailable)
        } catch SpeechSubtitleError.unavailable {
            #expect(!SpeechRecognition.isAvailable)
        } catch {
            Issue.record("Unexpected factory error: \(error)")
        }

        // A token file alone still isn't an installed model.
        try Data("fixture".utf8).write(to: folder.appending(path: "tokens.txt"))
        do {
            _ = try SpeechRecognition.listener(folder: folder, language: .english)
            Issue.record("Listener unexpectedly accepted a token-only model folder")
        } catch SpeechSubtitleError.missingModel {
            #expect(SpeechRecognition.isAvailable)
        } catch SpeechSubtitleError.unavailable {
            #expect(!SpeechRecognition.isAvailable)
        } catch {
            Issue.record("Unexpected factory error: \(error)")
        }
    }
}
