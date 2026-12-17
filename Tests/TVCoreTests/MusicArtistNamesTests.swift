import Testing
@testable import TVCore

/// Go to Artist offers each singer of a duet (#7269), however the catalog joined their names.
struct MusicArtistNamesTests {
    @Test(arguments: [
        ("古巨基&周慧敏", ["古巨基", "周慧敏"]),
        ("古巨基 & 周慧敏", ["古巨基", "周慧敏"]),
        ("周杰伦/杨瑞代", ["周杰伦", "杨瑞代"]),
        ("古巨基、周慧敏", ["古巨基", "周慧敏"]),
        ("张学友，汤宝如", ["张学友", "汤宝如"]),
        ("张学友和汤宝如", ["张学友", "汤宝如"]),
        ("王力宏 & Selina", ["王力宏", "Selina"]),
        ("Hebe x 韦礼安", ["Hebe", "韦礼安"]),
        ("Drake feat. Rihanna", ["Drake", "Rihanna"]),
        ("Calvin Harris (feat. Rihanna)", ["Calvin Harris", "Rihanna"]),
        ("Lady Gaga / Bradley Cooper", ["Lady Gaga", "Bradley Cooper"]),
        // One act, not two people.
        ("Simon & Garfunkel", ["Simon & Garfunkel"]),
        ("Earth, Wind & Fire", ["Earth, Wind & Fire"]),
        ("AC/DC", ["AC/DC"]),
        ("王和平", ["王和平"]),
        ("和田光司", ["和田光司"]),
        ("周杰伦", ["周杰伦"]),
    ])
    func separatesJoinedNames(_ name: String, _ expected: [String]) {
        #expect(MusicArtistNames.separate([name]) == expected)
    }

    @Test func keepsCatalogListsAndDropsRepeats() {
        #expect(MusicArtistNames.separate(["古巨基", "周慧敏"]) == ["古巨基", "周慧敏"])
        #expect(MusicArtistNames.separate(["周杰伦/杨瑞代", "周杰伦"]) == ["周杰伦", "杨瑞代"])
    }

    @Test func ownLibrarySongsKeepTheirTags() {
        var song = MusicTrack(platform: .qq, songID: "1", title: "愛得太遲", artists: ["古巨基&周慧敏"])
        #expect(song.separateArtists == ["古巨基", "周慧敏"])
        song.ids = [.local: "file"]
        #expect(song.separateArtists == ["古巨基&周慧敏"])
    }
}
