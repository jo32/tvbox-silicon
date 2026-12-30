import Foundation
import Testing
@testable import TVCore

// Edit Tab Bar › Icons (#5525): each section's picked icon, `sf:<symbol>` or `kubai:<artwork>`, saved as one JSON object.

// MARK: The app's side, read from its source (the views can't run in a unit test)

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}
