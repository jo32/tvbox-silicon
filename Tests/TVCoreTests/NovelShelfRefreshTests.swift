import Foundation
import Testing
@testable import TVCore

private func refreshToc(_ titles: [String]) -> [NovelChapter] {
    titles.enumerated().map { NovelChapter(index: $0.offset, title: $0.element, url: "u\($0.offset)") }
}

/// Pull to refresh asks every book again, including books an automatic on-appear check already saw.
@MainActor @Test func novelShelfRefreshForcesEveryBookAndWaits() async {
    let books = (0..<5).map { NovelBook(sourceKey: "s", url: "u\($0)", name: "书\($0)") }
    let shelf = books.map { NovelLibrary.ShelfBook(book: $0, chapterCount: 2) }
    var asked: [String] = []
    let checks = NovelShelfChecks(fetch: { book in
        asked.append(book.url)
        return refreshToc(["一", "二", "三"])
    }) { _, _ in }
    checks.start(Array(shelf.prefix(2)))
    for book in books.prefix(2) { _ = await checks.result(for: book) }
    #expect(asked.count == 2)

    await checks.refresh(shelf)
    #expect(asked.sorted() == ["u0", "u1", "u2", "u3", "u4"])
}

/// Local books are never checked, and a failing source does not stop the rest of the shelf.
@MainActor @Test func novelShelfRefreshSkipsLocalBooksAndIsolatesFailures() async {
    let books = (0..<4).map { NovelBook(sourceKey: $0 == 3 ? NovelLibrary.localSourceKey : "s", url: "u\($0)", name: "书\($0)") }
    let shelf = books.map { NovelLibrary.ShelfBook(book: $0, chapterCount: 1) }
    var asked: [String] = [], received: [String] = []
    let checks = NovelShelfChecks(fetch: { book in
        asked.append(book.url)
        if book == books[1] { throw URLError(.timedOut) }
        return refreshToc(["一", "二"])
    }) { book, _ in received.append(book.url) }
    await checks.refresh(shelf)
    #expect(asked.sorted() == ["u0", "u1", "u2"])
    #expect(received.sorted() == ["u0", "u2"])
}

/// Repeated pulls and an automatic check during a refresh share in-flight work instead of duplicating requests.
@MainActor @Test func novelShelfRefreshSharesInFlightAndIgnoresAutomaticStart() async {
    let books = (0..<4).map { NovelBook(sourceKey: "s", url: "u\($0)", name: "书\($0)") }
    let shelf = books.map { NovelLibrary.ShelfBook(book: $0, chapterCount: 1) }
    var asked: [String] = []
    let checks = NovelShelfChecks(fetch: { book in
        asked.append(book.url)
        try? await Task.sleep(for: .milliseconds(10))
        return refreshToc(["一", "二"])
    }) { _, _ in }
    async let first = checks.refresh(shelf)
    try? await Task.sleep(for: .milliseconds(1))
    checks.start(shelf)
    async let second = checks.refresh(shelf)
    await first
    await second
    #expect(asked.sorted() == ["u0", "u1", "u2", "u3"])
}
