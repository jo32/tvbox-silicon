import Foundation
import Testing
@testable import TVCore

private func release(_ version: String, build: Int? = nil, platforms: [String] = ["macos", "ios", "tvos"], features: [ReleaseFeed.Feature] = [
    .init(symbol: "sparkles", title: "New", detail: "Something new")
]) -> ReleaseFeed.Release {
    .init(version: version, build: build, links: Dictionary(uniqueKeysWithValues: platforms.map { ($0, URL(string: "https://example.com/\($0)")!) }), features: features)
}

@Test func versionsCompareNumerically() {
    #expect(AppVersion("1.0.1") > AppVersion("1.0"))
    #expect(AppVersion("1.10") > AppVersion("1.9.9"))
    #expect(AppVersion("1.1") == AppVersion("1.1.0"))
    #expect(AppVersion("2.0b3") > AppVersion("1.9"))
    #expect(!(AppVersion("1.0") < AppVersion("1.0.0")))
}

@Test func updatesListNewerReleasesForThisPlatformNewestFirst() {
    let feed = ReleaseFeed(releases: [release("1.0.1"), release("1.2", platforms: ["macos"]), release("1.1"), release("1.0")])
    #expect(feed.updates(after: "1.0.1", platform: "macos").map(\.version) == ["1.2", "1.1"])
    #expect(feed.updates(after: "1.0.1", platform: "tvos").map(\.version) == ["1.1"])
    #expect(feed.updates(after: "1.2", platform: "macos").isEmpty)
}

/// TestFlight builds are all 1.7.7; build numbers decide, and only up to the build testers can install.
@Test func testFlightUpdatesWaitForTheLiveBuild() {
    let releases = [release("1.7.8", build: 27), release("1.7.9", build: 28, platforms: ["ios"]), release("1.7.10", build: 29), release("1.7.11", build: 30)]
    let link = URL(string: "https://testflight.apple.com/join/x")!
    let feed = ReleaseFeed(releases: releases, testflight: ["ios": .init(build: 29, link: link), "tvos": .init(build: 27)])
    #expect(feed.testFlightUpdates(after: 27, platform: "ios").map(\.version) == ["1.7.10", "1.7.9"])
    #expect(feed.testFlightUpdates(after: 29, platform: "ios").isEmpty)
    #expect(feed.testFlightUpdates(after: 25, platform: "tvos").map(\.version) == ["1.7.8"])
    #expect(feed.testFlightUpdates(after: 27, platform: "tvos").isEmpty)
    #expect(feed.testFlightUpdates(after: 27, platform: "macos").isEmpty)
    #expect(ReleaseFeed(releases: releases).testFlightUpdates(after: 27, platform: "ios").isEmpty)
}

/// The feed the website publishes and the apps bundle.
@Test func publishedFeedIsValidAndTranslated() throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../website/public/releases.json")
    let feed = try JSONDecoder().decode(ReleaseFeed.self, from: Data(contentsOf: file))
    #expect(!feed.releases.isEmpty)
    #expect(Set(feed.releases.map { AppVersion($0.version) }).count == feed.releases.count)
    // TestFlight builds find their release by build number, so every release has one, newer releases higher.
    let builds = feed.releases.sorted { AppVersion($0.version) > AppVersion($1.version) }.map { $0.build ?? 0 }
    #expect(!builds.contains(0), "a release has no build")
    #expect(builds == builds.sorted(by: >) && Set(builds).count == builds.count, "builds don't rise with versions")
    let project = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../project.yml"), encoding: .utf8)
    let projectBuild = project.firstMatch(of: /CURRENT_PROJECT_VERSION: '(\d+)'/).flatMap { Int($0.1) }
    #expect(builds.first == projectBuild, "the newest release's build is not CURRENT_PROJECT_VERSION in project.yml")
    for (platform, testflight) in feed.testflight ?? [:] {
        #expect(["ios", "tvos"].contains(platform) && testflight.link != nil, "testflight.\(platform)")
        #expect(testflight.build <= builds.first ?? 0, "testflight.\(platform) is ahead of the newest release")
    }
    // A language added later is required from the release it arrived in; older notes fall back to English.
    let languageSince = ["ko": AppVersion("1.8.38")]
    for entry in feed.releases {
        #expect(!entry.links.isEmpty, "\(entry.version) has no links")
        #expect(Set(entry.links.keys).isSubset(of: ["macos", ReleaseFeed.intelMacKey, "ios", "tvos"]), "\(entry.version) has an unknown platform")
        for feature in entry.features {
            for language in L10n.supportedLanguages where languageSince[language].map({ AppVersion(entry.version) >= $0 }) ?? true {
                #expect(!(feature.title.values[language] ?? "").isEmpty, "\(entry.version) \(feature.symbol): no \(language) title")
                #expect(!(feature.detail.values[language] ?? "").isEmpty, "\(entry.version) \(feature.symbol): no \(language) detail")
            }
        }
    }
}

private extension ReleaseFeed {
    func release(_ version: String) -> Release { releases.first { AppVersion($0.version) == AppVersion(version) }! }
}
