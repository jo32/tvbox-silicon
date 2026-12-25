import Foundation
import Testing
@testable import TVCore

/// The app keeps the three drive streams used last, so tests that open streams there run one at a time: side by side they
/// pushed each other's out.
@Suite(.serialized) struct CloudMP4SourceTests {
    /// An MP4's first box, then a plausible `hev1` sample entry (retagged `hvc1` for AVPlayer only).
    private static func file() -> Data {
        var data = Data([0, 0, 0, 16]) + Data("ftypisom".utf8) + Data(repeating: 0, count: 4)
        data += Data([0, 0, 0, 100]) + Data("hev1".utf8) + Data([0, 0, 0, 0, 0, 0, 0, 1]) + Data(repeating: 0, count: 84)
        return data + Data(repeating: 9, count: 5000)
    }
    private static func stream(_ data: Data, _ name: String) -> URL {
        let url = RangeServer.add(name, data)
        return CloudStreams.register(.init(url: url, headers: [:], length: data.count, name: name), session: RangeServer.session) { nil }
    }

    @Test func aDrivesMP4IsReadThroughItsStreamAndLeftToThePlayerUntilAdopted() async throws {
        let data = Self.file(), name = "mp4source-\(UUID().uuidString).mp4", url = Self.stream(data, name)
        defer { CloudStreams.stop(url) }
        let source = try #require(await CloudStreams.mp4Source(for: url))
        #expect(try await source.read(at: 0, count: data.count) == data)
        // Declined: closing it leaves the stream, and what it holds, to AVPlayer.
        let asked = RangeServer.requests(name)
        await source.close()
        #expect(try await source.read(at: 0, count: data.count) == data)
        #expect(RangeServer.requests(name) == asked)
    }

    @Test func aStreamPlayedAsItIsRetagsItsPictureAgain() async throws {
        let data = Self.file(), name = "retag-\(UUID().uuidString).mp4"
        let link = RangeServer.add(name, data)
        let stream = CloudByteStream(source: .init(url: link, headers: [:], length: data.count, name: name), session: RangeServer.session) { nil }
        let retagged = CloudStreams.playableSampleEntries(data)
        #expect(try await stream.read(at: 0, count: data.count) == retagged)
        await stream.keepSampleEntries()
        #expect(try await stream.read(at: 0, count: data.count) == data)
        await stream.retagSampleEntries()
        #expect(try await stream.read(at: 0, count: data.count) == retagged)
    }

    @Test func onlyAnMP4IsTaken() async {
        let url = Self.stream(Data([0x1A, 0x45, 0xDF, 0xA3]) + Data(repeating: 1, count: 5000), "mkv-\(UUID().uuidString).mkv")
        defer { CloudStreams.stop(url) }
        let source = await CloudStreams.mp4Source(for: url)
        #expect(source == nil)
    }

    /// Three files opened after the one playing used to push it out, and opening it again failed (-1002).
    @Test func theStreamInUseOutlivesFilesOpenedAfterIt() throws {
        func open(_ name: String) -> URL {
            CloudStreams.register(.init(url: URL(string: "https://drive.example/\(name)")!, headers: [:], length: 1000, name: name)) { nil }
        }
        let playing = open("playing"), unused = open("unused")
        for index in 0..<4 {
            #expect(CloudStreams.length(for: playing) == 1000)
            _ = open("next\(index)")
        }
        #expect(CloudStreams.asset(for: playing) != nil)
        #expect(CloudStreams.asset(for: unused) == nil)
    }
}
