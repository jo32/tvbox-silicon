import Foundation
import Testing
@testable import TVCore

/// A TestFlight build's update opens its own app's page in TestFlight (#3950).
struct TestFlightAppTests {
    @Test func eachAppOpensItsOwnPage() {
        #expect(TestFlightApp.link(bundleID: "com.jo32.yingxia.ios").absoluteString == "itms-beta://beta.itunes.apple.com/v1/app/6825717102")
        #expect(TestFlightApp.link(bundleID: "com.jo32.yingxia.tv").absoluteString == "itms-beta://beta.itunes.apple.com/v1/app/6825717931")
        #expect(TestFlightApp.link(bundleID: "com.jo32.yingxia.ios.beta").absoluteString == "itms-beta://beta.itunes.apple.com/v1/app/6838344462")
        #expect(TestFlightApp.link(bundleID: "com.jo32.yingxia.ios.pro").absoluteString == "itms-beta://beta.itunes.apple.com/v1/app/6838347717")
    }

    @Test func anUnknownAppOpensTestFlight() {
        #expect(TestFlightApp.link(bundleID: "com.example.other").absoluteString == "itms-beta://")
        #expect(TestFlightApp.link(bundleID: nil).absoluteString == "itms-beta://")
    }
}
