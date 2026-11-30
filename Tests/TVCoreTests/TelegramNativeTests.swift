import Foundation
import Testing
@testable import TVCore

@Test func telegramNativePlaybackKeepsMessageIdentity() async throws {
    let messageID: Int64 = 12000000000001
    let url = TelegramMedia.address(channel: "examplechannel", messageID: messageID)
    #expect(TelegramMedia.isFile(url))
    #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == String(messageID))
    let origin = URL(string: "https://t.me/examplechannel")!
    let site = TelegramSource.subscription("examplechannel", origin: origin).sites[0]
    let choice = PlaybackChoice(id: 0, name: "Play", address: url.absoluteString)
    let plan = PlaybackPlan(choices: [choice], headers: [:], group: "Telegram", requiresWebDetection: false)
    let resolved = try await CatalogClient(site: site, origin: origin).resolvePlayback(plan, choice: choice)
    #expect(resolved.url == url)
}

/// A video saved from a signed-in session (`td:` id) has no web-preview copy. Without a sign-in it says why,
/// instead of opening the channel's latest post in its place.
@Test func aSavedNativeVideoWithoutSignInSaysWhy() async throws {
    let origin = URL(string: "https://t.me/examplechannel")!
    let site = TelegramSource.subscription("examplechannel", origin: origin).sites[0]
    do {
        _ = try await TelegramSource.request(site, params: ["ids": "td:42"], http: HTTPClient())
        Issue.record("a td: id must not fall through to the web preview")
    } catch TVError.unsupported(let message) {
        // Test builds carry no Telegram credentials.
        #expect(!TelegramAccount.isAvailable)
        #expect(message == L10n.text("Telegram sign-in is unavailable in this build."))
    }
}
