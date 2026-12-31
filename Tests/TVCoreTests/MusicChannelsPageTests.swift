import Foundation
import Testing
@testable import TVCore

// Sources › Music › Recommended Channels (owner 12-16): the subscription's channels moved there from Music Settings.
// The kinds are App code, which a unit test can't run, so their order is read from the source (as KubaiRowIconTests does).

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func source(_ path: String) throws -> String { try String(contentsOf: root.appending(path: path), encoding: .utf8) }
