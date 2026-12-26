import Foundation
import Testing
@testable import TVCore

/// #9956: a drive that refuses a picture's link says what to do about it; other failures keep their own words.
@Test func aRefusedLinkNamesTheDriveAndItsSignIn() async throws {
    for code in [401, 403] {
        do {
            _ = try await ComicFiles.naming(.baidu) { () -> Int in throw TVError.http(code) }
            Issue.record("HTTP \(code) passed")
        } catch {
            let text = error.localizedDescription
            #expect(text.contains(CloudFilesDrive.baidu.name) && text.contains("\(code)"))
        }
    }
    do {
        _ = try await ComicFiles.naming(.baidu) { () -> Int in throw TVError.http(404) }
        Issue.record("HTTP 404 passed")
    } catch TVError.http(let code) { #expect(code == 404) }
    #expect(try await ComicFiles.naming(.baidu) { 7 } == 7)
}
