import Foundation
import Testing
@testable import TVCore

@Test func telegramChannelReadsThroughTheEntryItsAddressNamed() {
    let endpoint = TelegramEndpoint.split(URL(string: "https://proxy.example/https://t.me/RMDJ33")!)!.endpoint
    #expect(endpoint.base.absoluteString == "https://proxy.example")
    #expect(TelegramSource.previewURL(channel: "RMDJ33", before: nil, endpoint: endpoint).absoluteString
        == "https://proxy.example/https://t.me/s/RMDJ33")
    #expect(TelegramSource.previewURL(channel: "RMDJ33", before: 1175, endpoint: endpoint).absoluteString
        == "https://proxy.example/https://t.me/s/RMDJ33?before=1175")
}
