import Foundation
import Testing
@testable import TVCore

// The names are the kind from #1981: a drive line with TMDB's titles lined up.
private let file = "[5.4GB] 某剧.S01E01.2160p.WEB-DL.DV.HDR.60fps.H265.DDP5.1.mkv"

@Test func episodeTitleStyleSummaryKeepsTheTilesAsTheyWere() {
    let lines = EpisodeTitleStyle.lines(tmdbTitle: "封印破除，同命绑定", label: "第1集", source: file, style: .summary)
    #expect(lines == .init(primary: "封印破除，同命绑定", secondary: "第1集"))
    // No TMDB title: the label alone, nothing under it, as before.
    #expect(EpisodeTitleStyle.lines(tmdbTitle: nil, label: "第1集", source: file, style: .summary)
            == .init(primary: "第1集", secondary: nil))
    #expect(EpisodeTitleStyle.lines(tmdbTitle: "", label: "第1集", source: file, style: .summary)
            == .init(primary: "第1集", secondary: nil))
}

@Test func episodeTitleStyleFileNameLeadsWithTheSourcesName() {
    let lines = EpisodeTitleStyle.lines(tmdbTitle: "封印破除，同命绑定", label: "第1集", source: file, style: .fileName)
    #expect(lines == .init(primary: file, secondary: "封印破除，同命绑定"))
    // Without TMDB's title the short label goes under the name, so the number is still there.
    #expect(EpisodeTitleStyle.lines(tmdbTitle: nil, label: "第1集", source: file, style: .fileName)
            == .init(primary: file, secondary: "第1集"))
    // A name that is already the label isn't said twice.
    #expect(EpisodeTitleStyle.lines(tmdbTitle: nil, label: "第1集", source: "第1集", style: .fileName)
            == .init(primary: "第1集", secondary: nil))
    #expect(EpisodeTitleStyle.lines(tmdbTitle: "第1集", label: "第1集", source: "第1集", style: .fileName)
            == .init(primary: "第1集", secondary: nil))
}

@Test func episodeTitleStyleFallsBackToTheLabelWithoutAFileName() {
    for source in [nil, "", "   ", "\n"] as [String?] {
        #expect(EpisodeTitleStyle.lines(tmdbTitle: "标题", label: "第2集", source: source, style: .fileName)
                == .init(primary: "第2集", secondary: "标题"))
    }
}

@Test func episodeTitleStyleKeepsALongNameToOneBoundedLine() {
    #expect(EpisodeTitleStyle.fileName("  a\nb\r\nc  ") == "a b c")
    #expect(EpisodeTitleStyle.fileName(file) == file)
    let long = String(repeating: "片", count: 300) + ".2160p.DV.60fps.mkv"
    let shown = try! #require(EpisodeTitleStyle.fileName(long))
    #expect(shown.count == EpisodeTitleStyle.maxLength)
    #expect(shown.hasPrefix("片片片"))
    // The tail, where the quality words are, survives.
    #expect(shown.hasSuffix(".2160p.DV.60fps.mkv"))
    #expect(shown.contains("…"))
    let exact = String(repeating: "x", count: EpisodeTitleStyle.maxLength)
    #expect(EpisodeTitleStyle.fileName(exact) == exact)
}

@Test func episodeTitleStyleReadsBackWhatItStores() {
    #expect(EpisodeTitleStyle.normalized(nil) == .summary)
    #expect(EpisodeTitleStyle.normalized("") == .summary)
    #expect(EpisodeTitleStyle.normalized("later-style") == .summary)
    #expect(EpisodeTitleStyle.normalized("fileName") == .fileName)
    #expect(EpisodeTitleStyle.normalized(" fileName ") == .fileName)
    for style in EpisodeTitleStyle.allCases { #expect(EpisodeTitleStyle.normalized(style.rawValue) == style) }
    #expect(EpisodeTitleStyle.summary.toggled == .fileName)
    #expect(EpisodeTitleStyle.fileName.toggled == .compact)
    #expect(EpisodeTitleStyle.compact.toggled == .summary)
    // No dots, so `@AppStorage` redraws on iOS 17.
    #expect(!EpisodeTitleStyle.key.contains("."))
}

@Test func episodeCompactModeOpensLongListsAsChipsUntilTheViewerChooses() {
    // A 94-episode short drama opens compact before the viewer ever picks a style.
    #expect(EpisodeTitleStyle.showsCompact(style: .summary, chosen: false, count: 94))
    #expect(EpisodeTitleStyle.showsCompact(style: .summary, chosen: false, count: 61))
    #expect(!EpisodeTitleStyle.showsCompact(style: .summary, chosen: false, count: 60))
    #expect(!EpisodeTitleStyle.showsCompact(style: .summary, chosen: false, count: 37))
    // Once the viewer picks, their choice stands at any length.
    #expect(!EpisodeTitleStyle.showsCompact(style: .summary, chosen: true, count: 94))
    #expect(!EpisodeTitleStyle.showsCompact(style: .fileName, chosen: true, count: 94))
    // Compact itself is compact however short the list.
    #expect(EpisodeTitleStyle.showsCompact(style: .compact, chosen: true, count: 12))
    #expect(EpisodeTitleStyle.showsCompact(style: .compact, chosen: false, count: 12))
}
