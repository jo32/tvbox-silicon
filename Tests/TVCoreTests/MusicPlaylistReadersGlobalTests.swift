import Foundation
import Testing
@testable import TVCore

/// Alternate page shape with a title-less item, a subtitle artist fallback,
/// and a zero duration. No requests are made; the serialized data is synthetic.
@Test func applePlaylistMetadataHandlesAlternateSectionsAndMissingFields() throws {
    let page = #"""
    <script id="serialized-server-data">{"data":{"sections":[
      {"itemKind":"containerDetailHeaderLockup","items":[{"title":"Sample List",
        "subtitleLinks":[{"title":"Sample Curator"}],"trackCount":4}]},
      {"itemKind":"trackLockup","items":[
        {"title":"First","artistName":"Sample A & Sample B","duration":1250},
        {"subtitleLinks":[{"title":"No Title"}]},
        {"title":"Second","subtitleLinks":[{"title":"Fallback Artist"}],
         "tertiaryLinks":[{"title":"Sample Album"}],"duration":0}
      ]},
      {"itemKind":"unrelated","items":[{"title":"Not a Track"}]}
    ]}}</script>
    """#
    let playlist = try #require(MusicPlaylistReader.appleMusicPage(page))
    #expect(playlist.service == .appleMusic)
    #expect(playlist.name == "Sample List")
    #expect(playlist.owner == "Sample Curator")
    #expect(playlist.total == 4)
    #expect(playlist.unread == 2)
    #expect(playlist.songs.map(\.title) == ["First", "Second"])
    #expect(playlist.songs.first?.artists == ["Sample A", "Sample B"])
    #expect(playlist.songs.first?.duration == 1.25)
    #expect(playlist.songs.last?.artists == ["Fallback Artist"])
    #expect(playlist.songs.last?.album == "Sample Album")
    #expect(playlist.songs.last?.duration == nil)
    #expect(playlist.songs.allSatisfy { $0.track == nil })
    #expect(MusicPlaylistReader.appleMusicPage("<script id=\"serialized-server-data\">{") == nil)
}

/// A page can carry a separate recommendation shelf. Keep only the actual
/// playlist's rows, and keep clean music metadata rather than treating it
/// as a video's filename.
@Test func youtubePlaylistMetadataExcludesRecommendationShelf() throws {
    let metadata = try #require(JSONValue.parse(#"""
    {
      "header":{"musicDetailHeaderRenderer":{
        "title":{"simpleText":"Sample List"},
        "secondSubtitle":{"runs":[{"text":"1,234 songs"}]},
        "straplineTextOne":{"simpleText":"Sample Owner"}
      }},
      "shelf":{"musicPlaylistShelfRenderer":{"contents":[
        {"musicResponsiveListItemRenderer":{
          "flexColumns":[
            {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[
              {"text":"First - Title","navigationEndpoint":{"watchEndpoint":{"watchEndpointMusicSupportedConfigs":{"watchEndpointMusicConfig":{"musicVideoType":"MUSIC_VIDEO_TYPE_ATV"}}}}}
            ]}}},
            {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[
              {"text":"Sample Artist","navigationEndpoint":{"browseEndpoint":{}}},
              {"text":" • "},{"text":"Extra Text"}
            ]}}},
            {"musicResponsiveListItemFlexColumnRenderer":{"text":{"simpleText":"Sample Album"}}}
          ],
          "fixedColumns":[{"musicResponsiveListItemFixedColumnRenderer":{"text":{"simpleText":"1:05"}}}]
        }},
        {"musicResponsiveListItemRenderer":{"flexColumns":[]}}
      ]}},
      "suggestions":{"musicResponsiveListItemRenderer":{
        "flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"simpleText":"Not In Playlist"}}}]
      }}
    }
    """#))
    let playlist = try #require(MusicPlaylistReader.youTubePage(metadata))
    #expect(playlist.service == .youtube)
    #expect(playlist.owner == "Sample Owner")
    #expect(playlist.total == 1234)
    #expect(playlist.songs.map(\.title) == ["First - Title"])
    let song = try #require(playlist.songs.first)
    #expect(song.artists == ["Sample Artist"])
    #expect(song.album == "Sample Album")
    #expect(song.duration == 65)
    #expect(song.track == nil)
}
