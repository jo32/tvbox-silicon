import Foundation
import Testing
@testable import TVCore

private func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }

@Test func miguSearchKeepsBothIDs() throws {
    // Trimmed from a real answer (2026-10-14).
    let answer = try json(#"{"code":"000000","songResultData":{"resultList":[[{"songId":"3790007","copyrightId":"60054701923","contentId":"600902000006889366","name":"晴天","singerList":[{"id":"112","name":"周杰伦"}],"album":"叶惠美","duration":270,"img3":"/data/oss/resource/00/4t/9y/679feb.webp"}],[{"songId":"1","name":"no ids"}]]}}"#)
    let tracks = try MiguMusicCatalog.parse(answer)
    #expect(tracks.count == 1)
    let track = try #require(tracks.first)
    #expect(track.ids[.migu] == "600902000006889366_60054701923" && track.title == "晴天" && track.artists == ["周杰伦"])
    #expect(track.duration == 270 && track.album == "叶惠美")
    #expect(track.artwork?.absoluteString == "https://d.musicapp.migu.cn/data/oss/resource/00/4t/9y/679feb.webp")
    let ids = try #require(MiguMusicCatalog.ids("600902000006889366_60054701923"))
    #expect(ids.content == "600902000006889366" && ids.copyright == "60054701923")
    #expect(MiguMusicCatalog.ids("600902000006889366") == nil)
    #expect(throws: MusicProviderError.self) { try MiguMusicCatalog.parse(json(#"{"code":"100001"}"#)) }
}

@Test func kuwoSearch() throws {
    let answer = try json(#"{"abslist":[{"MUSICRID":"MUSIC_228908","NAME":"晴天","ARTIST":"周杰伦&amp;费玉清","ALBUM":"叶惠美","DURATION":"269","web_albumpic_short":"120/s3s94/93/211513640.jpg"},{"NAME":"no id"}]}"#)
    let tracks = try KuwoMusicCatalog.parse(answer)
    #expect(tracks.map(\.id) == ["kuwo:228908"])
    #expect(tracks[0].artists == ["周杰伦", "费玉清"] && tracks[0].duration == 269)
    #expect(tracks[0].artwork?.absoluteString == "https://img4.kuwo.cn/star/albumcover/500/s3s94/93/211513640.jpg")
    #expect(throws: MusicProviderError.self) { try KuwoMusicCatalog.parse(json(#"{"TOTAL":"0"}"#)) }

}
