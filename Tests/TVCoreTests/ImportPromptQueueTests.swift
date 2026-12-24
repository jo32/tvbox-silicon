import Foundation
import Testing
@testable import TVCore

// #1682: the questions an import asks about clashing file names. Each is shown by the page that asked it, one at a
// time, and its continuation is resumed exactly once.

private enum Choice: Equatable, Sendable { case replace, keepBoth, cancel }

/// Lets the tasks started on the main actor reach `ask`.
@MainActor private func settle(_ queue: PromptQueue<String, Choice>, count: Int) async {
    for _ in 0..<1_000 where queue.count < count { await Task.yield() }
}

@MainActor @Test func promptsAreShownOneAtATimeAndOnlyByThePageThatAsked() async throws {
    let queue = PromptQueue<String, Choice>(fallback: .cancel)
    let sheet = UUID(), page = UUID()
    queue.appear(sheet); queue.appear(page)
    let first = Task { await queue.ask("first", presenter: sheet) }
    await settle(queue, count: 1)
    let second = Task { await queue.ask("second", presenter: page) }
    await settle(queue, count: 2)

    // Only the oldest question shows, and only on its own page.
    let shown = try #require(queue.current(for: sheet))
    #expect(shown.question == "first")
    #expect(queue.current(for: page) == nil)
    #expect(queue.current(for: UUID()) == nil)

    #expect(queue.answer(shown.id, with: .keepBoth))
    #expect(await first.value == .keepBoth)
    // The next question shows once the one before it is answered.
    #expect(queue.current(for: sheet) == nil)
    let next = try #require(queue.current(for: page))
    #expect(next.question == "second")
    #expect(queue.answer(next.id, with: .replace))
    #expect(await second.value == .replace)
    #expect(queue.count == 0)
}

@MainActor @Test func aPromptIsAnsweredOnceAndLaterAnswersChangeNothing() async throws {
    let queue = PromptQueue<String, Choice>(fallback: .cancel)
    let page = UUID()
    queue.appear(page)
    let first = Task { await queue.ask("first", presenter: page) }
    await settle(queue, count: 1)
    let second = Task { await queue.ask("second", presenter: page) }
    await settle(queue, count: 2)

    let shown = try #require(queue.current(for: page))
    #expect(shown.question == "first")
    #expect(queue.answer(shown.id, with: .replace))
    // A second answer to the same question (a button, then the alert's dismissal) is ignored: it must not resume the
    // continuation again, and it must not answer the question shown next.
    #expect(!queue.answer(shown.id, with: .cancel))
    #expect(await first.value == .replace)
    let next = try #require(queue.current(for: page))
    #expect(next.question == "second")
    #expect(next.id != shown.id)
    // An unknown id answers nothing either.
    #expect(!queue.answer(UUID(), with: .keepBoth))
    #expect(queue.answer(next.id, with: .cancel))
    #expect(await second.value == .cancel)
}

@MainActor @Test func aQuestionWaitingBehindAnotherIsNotShownUntilItsTurn() async throws {
    let queue = PromptQueue<String, Choice>(fallback: .cancel)
    let sheet = UUID(), page = UUID()
    queue.appear(sheet); queue.appear(page)
    let first = Task { await queue.ask("first", presenter: sheet) }
    await settle(queue, count: 1)
    let second = Task { await queue.ask("second", presenter: page) }
    await settle(queue, count: 2)
    // The second page has nothing to show (so no second alert) while the first question waits.
    #expect(queue.current(for: page) == nil)
    queue.dismiss(presenter: sheet)
    #expect(await first.value == .cancel)
    let behind = try #require(queue.current(for: page))
    #expect(behind.question == "second")
    queue.dismiss(presenter: page)
    #expect(await second.value == .cancel)
}

@MainActor @Test func aPageThatGoesAwayAnswersItsQuestionsWithTheFallback() async throws {
    let queue = PromptQueue<String, Choice>(fallback: .cancel)
    let sheet = UUID(), page = UUID()
    queue.appear(sheet); queue.appear(page)
    let shown = Task { await queue.ask("shown", presenter: sheet) }
    await settle(queue, count: 1)
    let other = Task { await queue.ask("other", presenter: page) }
    await settle(queue, count: 2)
    let waiting = Task { await queue.ask("waiting", presenter: sheet) }
    await settle(queue, count: 3)

    let before = try #require(queue.current(for: sheet))
    // The sheet closes: both of its questions, shown and waiting, are answered Cancel, so neither import hangs.
    queue.dismiss(presenter: sheet)
    #expect(await shown.value == .cancel)
    #expect(await waiting.value == .cancel)
    #expect(queue.count == 1)
    // An answer that comes after is ignored.
    #expect(!queue.answer(before.id, with: .replace))
    // The other page's question is still there, and shows now.
    let next = try #require(queue.current(for: page))
    #expect(next.question == "other")
    #expect(queue.answer(next.id, with: .replace))
    #expect(await other.value == .replace)
    // Nothing left to drop.
    queue.dismiss(presenter: page)
    #expect(queue.count == 0)
}

@MainActor @Test func cancelledMixedPickSkipsBooksAndLatePrompts() async throws {
    let queue = PromptQueue<String, Choice>(fallback: .cancel)
    let page = UUID()
    queue.appear(page)
    let book = URL(fileURLWithPath: "/picked.epub")
    let config = URL(fileURLWithPath: "/duplicate.json")
    let pick = await ImportedFiles.resolve([book, config, config]) { plan in
        #expect(plan.items.count == 2)
        return .cancel
    }
    #expect(pick == nil)
    let accepted = await ImportedFiles.resolve([book, config, config]) { _ in .replace }
    #expect(accepted?.books == [book])
    #expect(accepted?.files == [config, config])
    queue.start(page) { _ = await queue.ask("duplicate.json", presenter: page) }
    await settle(queue, count: 1)
    queue.dismissAll()
    #expect(await queue.ask("late.json", presenter: page) == .cancel)
    #expect(queue.count == 0)
}

/// iOS reports the picked files before or after the picker closes; both must reach the import, once.
@Test func pickedFilesArriveWhicheverComesFirst() {
    var handoff = PickerHandoff<String>()
    handoff.opened()
    #expect(handoff.picked("a") == nil)
    #expect(handoff.closed() == "a")

    handoff.opened()
    #expect(handoff.closed() == nil)
    #expect(handoff.picked("b") == "b")

    // A cancelled picker leaves nothing for the next one.
    handoff.opened()
    #expect(handoff.closed() == nil)
    handoff.opened()
    #expect(handoff.picked("c") == nil)
    #expect(handoff.closed() == "c")
    #expect(handoff.closed() == nil)
}

@MainActor @Test func aDismissedImportCannotReleaseAnotherOperationForTheReopenedPresenter() async throws {
    let queue = PromptQueue<String, Choice>(fallback: .cancel)
    let page = UUID()
    defer { queue.dismissAll() }
    var firstAnswer: Choice?, secondAnswer: Choice?
    var unwantedStarts = 0
    queue.appear(page)
    queue.start(page) { firstAnswer = await queue.ask("first", presenter: page) }
    queue.start(page) { unwantedStarts += 1 }
    await settle(queue, count: 1)
    let first = try #require(queue.current(for: page))
    #expect(first.question == "first")
    #expect(unwantedStarts == 0)

    // Cancel the old operation, then reuse the same presenter while that task is resuming.
    queue.dismiss(presenter: page)
    queue.appear(page)
    queue.start(page) { secondAnswer = await queue.ask("second", presenter: page) }
    await settle(queue, count: 1)
    let second = try #require(queue.current(for: page))
    #expect(second.question == "second")
    for _ in 0..<1_000 where firstAnswer == nil { await Task.yield() }
    #expect(firstAnswer == .cancel)
    #expect(!queue.answer(first.id, with: .replace))

    // Its cancelled predecessor must not remove the reopened operation from the queue.
    queue.start(page) { unwantedStarts += 1 }
    #expect(queue.answer(second.id, with: .keepBoth))
    for _ in 0..<1_000 where secondAnswer == nil { await Task.yield() }
    #expect(secondAnswer == .keepBoth)
    #expect(unwantedStarts == 0)
    #expect(queue.count == 0)
}
