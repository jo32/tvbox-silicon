import Foundation
import Testing

/// Switching Audiobooks off in Settings › Appearance & Tab Bar › Hide or Show Sections must also take Music's
/// Audiobooks tile out of My Library (#10600). The app side can't run in a unit test, so these read its source.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}
