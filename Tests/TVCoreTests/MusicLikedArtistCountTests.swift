import Testing
@testable import TVCore

@Test func likedArtistCountDeduplicatesEquivalentNamesWithinEachTrack() {
    let tracks = [
        MusicTrack(platform: .local, songID: "first", title: "Placeholder A",
                   artists: [" Artist ", "ＡＲＴＩＳＴ", "artist", "Guest", "Guest", " "]),
        MusicTrack(platform: .local, songID: "second", title: "Placeholder B", artists: ["ARTIST"]),
        MusicTrack(platform: .local, songID: "third", title: "Placeholder C", artists: ["Other"]),
    ]
    let counts = MusicLikedArrangement.artists(in: tracks)
    #expect(counts.map(\.name) == ["Artist", "Guest", "Other"])
    #expect(counts.map(\.count) == [2, 1, 1])
    #expect(counts.map(\.id) == ["artist", "guest", "other"])
    let filtered = MusicLikedArrangement.groups(tracks, order: .added, artist: "artist")
    #expect(filtered.first?.tracks.map(\.id) == ["local:first", "local:second"])
}
