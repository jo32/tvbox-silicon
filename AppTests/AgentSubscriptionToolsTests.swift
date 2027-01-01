import TVCore
import XCTest
@testable import PlaybackHistoryQA

@MainActor final class AgentSubscriptionToolsTests: XCTestCase {
    func testSourcesListBriefDefaultsTo120Sources() async throws {
        let suite = "agent-sources-list." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let origin = try XCTUnwrap(URL(string: "https://example.com/sources.json"))
        let sites = (0..<120).map {
            #"{"key":"source\#($0)","name":"Source \#($0)","type":1,"api":"https://api.example/\#($0)"}"#
        }.joined(separator: ",")
        let config = try Subscription.parse(Data(#"{"sites":[\#(sites)]}"#.utf8), origin: origin)
        let store = Store(defaults: defaults)
        store.subscriptions = [SubscriptionEntry(address: origin.absoluteString)]
        store.landDeferredCopies([origin.absoluteString: config])

        let tool = try XCTUnwrap(AppAgentTools.all(store: store).first { $0.spec.name == "sources_list" })
        let result = try await tool.run(["brief": .bool(true)])
        guard case .object(let fields) = result, case .array(let sources)? = fields["sources"] else {
            return XCTFail("Expected a sources list")
        }
        XCTAssertEqual(sources.count, 120)
        XCTAssertEqual(fields["total"], .number(120))
        XCTAssertNil(fields["more"])
        XCTAssertNil(fields["next_offset"])
    }
}
