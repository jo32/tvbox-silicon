import Foundation
import Testing
@testable import TVCore

struct DownloadConnectionsTests {
    /// Feeds a download whose speed depends on its connections, a chunk's arrival each `every` seconds.
    private static func settle(most: Int = 10, speed: (Int) -> Double) -> [Int] {
        let start = Date(timeIntervalSince1970: 0)
        var connections = DownloadConnections(base: 4, most: most, every: 4, received: 0, now: start)
        var received = 0.0, seen = [connections.allowed]
        for step in 1...12 {
            received += speed(connections.allowed) * 4
            connections.arrived(received: Int64(received), now: start.addingTimeInterval(Double(step) * 4))
            if seen.last != connections.allowed { seen.append(connections.allowed) }
        }
        return seen
    }

    @Test func aDriveThatCapsEachConnectionGetsMoreOfThem() {
        #expect(Self.settle { Double($0) * 250_000 } == [4, 6, 8, 10])
    }

    @Test func moreConnectionsThatBringNothingAreGivenBack() {
        #expect(Self.settle { _ in 1_000_000 } == [4, 6, 4])
        #expect(Self.settle { Double(min($0, 6)) * 250_000 } == [4, 6, 8, 6])
        #expect(Self.settle(most: 4) { Double($0) * 250_000 } == [4])
    }

    @Test func aRefusalTakesOneConnectionAwayButNeverTheFirstFour() {
        let start = Date(timeIntervalSince1970: 0)
        var connections = DownloadConnections(base: 4, most: 10, every: 4, received: 0, now: start)
        connections.arrived(received: 4_000_000, now: start.addingTimeInterval(4))
        #expect(connections.allowed == 6)
        let refusals = [connections.refused(), connections.refused(), connections.refused()]
        #expect(refusals == [true, true, false])
        #expect(connections.allowed == 4)
        connections.arrived(received: 80_000_000, now: start.addingTimeInterval(8))
        #expect(connections.allowed == 4)
    }

    @Test func aDownloadGrowsPastFourAndFinishesWhenTheServerRefusesMore() async throws {
        let chunk = Int(Transfer.chunk), data = Data(repeating: 7, count: chunk * 14 + 9)
        let name = "grows-\(UUID().uuidString).mp4"
        let url = RangeServer.add(name, data, connections: 4)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let meter = DownloadMeter()
        let transfer = Transfer(folder: folder, meter: meter, session: RangeServer.session, resolve: { Channel(name: "Test", url: url) },
                                note: { _ in }, growth: .init(every: 0.03, length: 0))
        #expect(try await transfer.run() == "media.mp4")
        #expect(try Data(contentsOf: folder.appending(path: "media.mp4")) == data)
        // It asked for more than four at once, was refused, and went on without resolving the episode again.
        #expect(RangeServer.refusals(name) > 0)
        #expect(meter.received == Int64(data.count))
        #expect(meter.snapshot.parts == 15)
    }
}
