import Foundation
import Testing
@testable import TVCore

private func file(_ id: String, folder: Bool = false) -> CloudFile {
    CloudFile(id: id, name: id, isFolder: folder)
}

/// A drive pages its raw hits, playable or not: a first raw page of nothing playable must not
/// answer an empty search while playable hits sit on the next page.
@Test func driveSearchPagesPastUnplayableHits() async throws {
    let size = CloudFilesSource.pageSize
    let raw: [[CloudFile]] = [
        (0..<size).map { file("skip\($0)") },
        [file("film.mkv"), file("folder", folder: true)],
    ]
    let total = raw.flatMap { $0 }.count
    let first = try await CloudFilesSource.playableSearchPage(1, plays: { $0.name.hasSuffix(".mkv") }) { page in
        (raw.indices.contains(page - 1) ? raw[page - 1] : [], total)
    }
    #expect(first.files.map(\.id) == ["film.mkv", "folder"])
    #expect(first.pages == 1)
}

/// Pages are of playable hits, and `pages` says a further page follows while unread hits remain
/// instead of counting raw pages the filter may empty.
@Test func driveSearchSecondPageIsPlayableHits() async throws {
    let size = CloudFilesSource.pageSize
    let playable = (0..<(2 * size + 1)).map { file("film\($0).mkv") }
    let raw = stride(from: 0, to: playable.count, by: size).map { Array(playable[$0..<min($0 + size, playable.count)]) }
    let second = try await CloudFilesSource.playableSearchPage(2, plays: { $0.name.hasSuffix(".mkv") }) { page in
        (raw.indices.contains(page - 1) ? raw[page - 1] : [], playable.count)
    }
    #expect(second.files.count == size)
    #expect(second.files.first?.id == "film\(size).mkv")
    #expect(second.pages == 3)
}
