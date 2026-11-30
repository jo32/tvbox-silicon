import Foundation
import Testing
@testable import TVCore

@Test func telegramNativePlaybackKeepsMessageIdentity() async throws {
    let messageID: Int64 = 12000000000001
    let url = TelegramMedia.address(channel: "guomantg", messageID: messageID)
    #expect(TelegramMedia.isFile(url))
    #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == String(messageID))
    let origin = URL(string: "https://t.me/guomantg")!
    let site = TelegramSource.subscription("guomantg", origin: origin).sites[0]
    let choice = PlaybackChoice(id: 0, name: "Play", address: url.absoluteString)
    let plan = PlaybackPlan(choices: [choice], headers: [:], group: "Telegram", requiresWebDetection: false)
    let resolved = try await CatalogClient(site: site, origin: origin).resolvePlayback(plan, choice: choice)
    #expect(resolved.url == url)
}
