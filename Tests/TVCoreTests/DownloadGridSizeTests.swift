import Foundation
import Testing
@testable import TVCore

/// #9773: besides its wide cards, Offline Cache has Discover's Large / Medium / Small poster sizes. On an iPhone Large is two to a row,
/// Medium three and Small four, so each choice looks different.
@Test func downloadGridSizesFitDifferentCounts() {
    #expect(DownloadGridSize.large.minimumWidth(posterWidth: 116) == 130)
    #expect(DownloadGridSize.medium.minimumWidth(posterWidth: 116) == 96)
    #expect(DownloadGridSize.small.minimumWidth(posterWidth: 116) == 72)
    #expect(DownloadGridSize.large.spacing(standard: 13) == 13)
    #expect(DownloadGridSize.small.spacing(standard: 13) == 10)
    for phone in [375.0, 393, 402, 430] {
        #expect(DownloadGridSize.allCases.dropFirst().map { $0.columns(pageWidth: phone, gutter: 16, posterWidth: 116, spacing: 13) } == [2, 3, 4])
    }
    let mac = DownloadGridSize.allCases.dropFirst().map { $0.columns(pageWidth: 1240, gutter: 24, posterWidth: 156, spacing: 18) }
    #expect(mac[0] < mac[1] && mac[1] < mac[2])
    #expect(DownloadGridSize(rawValue: "huge") == nil)
    #expect(DownloadGridSize.key == "downloads.gridSize")
}

/// The choice is saved and read back; an unknown value is not a size.
@Test func downloadGridSizePersists() throws {
    let suite = "DownloadGridSizeTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(defaults.string(forKey: DownloadGridSize.key) == nil)
    defaults.set(DownloadGridSize.small.rawValue, forKey: DownloadGridSize.key)
    #expect(DownloadGridSize(rawValue: defaults.string(forKey: DownloadGridSize.key) ?? "") == .small)
    defaults.set("huge", forKey: DownloadGridSize.key)
    #expect(DownloadGridSize(rawValue: defaults.string(forKey: DownloadGridSize.key) ?? "") == nil)
}
