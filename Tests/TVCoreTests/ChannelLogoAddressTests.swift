import Foundation
import Testing
@testable import TVCore

@Test func aLogoAddressNeedsAPlaceForTheName() {
    #expect(ChannelLogoAddress.template(" https://logos.example/{name}.png ") == "https://logos.example/{name}.png")
    for text in ["", "https://logos.example/cctv1.png", "logos.example/{name}.png", "file:///{name}.png"] {
        #expect(ChannelLogoAddress.template(text) == nil)
    }
}

@Test func aChannelsLogoIsLookedForUnderTheWaysItsNameIsWritten() {
    func paths(_ name: String) -> [String] {
        ChannelLogoAddress.addresses(for: name, typed: "https://logos.example/{name}.png").map { $0.lastPathComponent }
    }
    #expect(paths("CCTV-1 综合") == ["CCTV-1 综合.png", "CCTV1.png", "CCTV-1.png"])
    #expect(paths("湖南卫视 HD") == ["湖南卫视 HD.png", "湖南卫视.png"])
    #expect(paths("湖南卫视") == ["湖南卫视.png"])
    // A plus or a slash in the name stays part of the file's name.
    #expect(ChannelLogoAddress.addresses(for: "CCTV5+", typed: "https://logos.example/?n={name}").first?.absoluteString == "https://logos.example/?n=CCTV5%2B")
    #expect(ChannelLogoAddress.addresses(for: "A/B", typed: "https://logos.example/{name}.png").first?.absoluteString == "https://logos.example/A%2FB.png")
    // Nothing typed, nothing asked.
    #expect(ChannelLogoAddress.addresses(for: "CCTV1", typed: "").isEmpty)
}
