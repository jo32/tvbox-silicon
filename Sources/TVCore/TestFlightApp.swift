import Foundation

/// Where a TestFlight build sends its tester for a new build (#3950): the TestFlight app's page of the very app that is
/// running. The public join link in the release feed is the original Yingxia's, which a tester of Yingxia Beta or Pro
/// isn't in, and which said "this beta isn't accepting any new testers" once that group was full.
public enum TestFlightApp {
    /// The App Store Connect Apple ID of each TestFlight app, by bundle ID.
    static let appleIDs = [
        "com.jo32.yingxia.ios": "6825717102",
        "com.jo32.yingxia.tv": "6825717931",
        "com.jo32.yingxia.ios.beta": "6838344462",
        "com.jo32.yingxia.ios.pro": "6838347717",
    ]

    /// The app's page in TestFlight, which installs its newest build; an app it doesn't know opens TestFlight itself.
    public static func link(bundleID: String?) -> URL {
        if let bundleID, let id = appleIDs[bundleID], let url = URL(string: "itms-beta://beta.itunes.apple.com/v1/app/" + id) { return url }
        return URL(string: "itms-beta://")!
    }
}
