import Foundation
import Testing
@testable import TVCore

/// Post IDs are channel-scoped. Synthetic public-preview metadata includes a
/// related row from another channel with the same ID as the requested one.
@Test func telegramPreviewKeepsOnlyRequestedChannelMetadata() throws {
    let html = """
    <div class="tgme_widget_message" data-post="OtherFixture/42">
      <div class="tgme_widget_message_text">Unrelated Title</div>
      <time datetime="2025-02-01T00:00:00Z"></time>
    </div>
    <div class="tgme_widget_message" data-post="fixturechannel/42">
      <div class="tgme_widget_message_text">Requested Title</div>
      <time datetime="2025-02-02T00:00:00Z"></time>
    </div>
    <div class="tgme_widget_message" data-post="OtherFixture/99">
      <div class="tgme_widget_message_text">Another Unrelated Title</div>
    </div>
    <div class="tgme_widget_message" data-post="FixtureChannel/43">
      <div class="tgme_widget_message_text">Next Title</div>
    </div>
    """
    let posts = TelegramSource.posts(in: html, channel: "FixtureChannel")
    #expect(posts.map(\.id) == [42, 43])
    #expect(posts.map(\.title) == ["Requested Title", "Next Title"])
    #expect(posts.first?.date == "2025-02-02")

    let page = try TelegramSource.homeResponse(posts, page: 1)
    #expect(page["list"]?.array?.compactMap { $0["vod_name"]?.string } == ["Requested Title", "Next Title"])
}

/// An unrelated public row does not make an otherwise empty preview usable.
@Test func telegramPreviewWithOnlyAnotherChannelIsEmpty() {
    let html = """
    <div class="tgme_widget_message" data-post="OtherFixture/42">
      <div class="tgme_widget_message_text">Unrelated Title</div>
    </div>
    """
    let posts = TelegramSource.posts(in: html, channel: "FixtureChannel")
    #expect(posts.isEmpty)
    #expect(throws: TVError.self) { try TelegramSource.homeResponse(posts, page: 1) }
}
