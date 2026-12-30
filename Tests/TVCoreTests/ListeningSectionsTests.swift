import Foundation
import Testing

// Podcasts and Audiobooks are sections of the phone's tab bar and More (#10091, #10033, #10058). The app's side can't run
// in a unit test, so these read its source.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

/// The line of `text` that starts the declaration `marker`.
private func line(_ marker: String, in text: String) throws -> Substring {
    try #require(text.split(separator: "\n").first { $0.contains(marker) }, "missing `\(marker)`")
}
