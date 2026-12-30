import Foundation
import Testing
@testable import TVCore

/// Zhipu's `GET /api/paas/v4/models` lists only its mainline paid models (#10872). The preset catalog adds the
/// free Flash, reasoning and vision models from BigModel's model overview and pricing pages, without replacing the
/// server's own list or changing which model Automatic takes.
@Suite struct GLMModelCatalogTests {
    /// The model IDs the screenshot in #10872 got from `GET /models`.
    private var listed: [AgentModelInfo] {
        ["glm-4.5", "glm-4.5-air", "glm-4.6", "glm-4.7", "glm-5", "glm-5-turbo",
         "glm-5.1", "glm-5.2", "glm-5.3", "glm-5.3-flash", "glm-5.3-flashx",
         "glm-5.3-flashx-legal", "glm-5.4"].map { AgentModelInfo(id: $0, name: $0) }
    }

    @Test func mergeKeepsServerOrderAndAppendsTheRest() throws {
        let catalog = APIKeyProvider.glm.catalogModels
        let merged = AgentHTTP.mergeModels(listed, catalog: catalog)
        #expect(Array(merged.prefix(listed.count)) == listed)
        #expect(Set(merged.map(\.id)).count == merged.count)
        #expect(merged.count > listed.count + 10)
        for id in ["glm-4.7-flash", "glm-4.6v-flash", "glm-5v-turbo"] {
            #expect(merged.contains { $0.id == id })
        }
        // Automatic still picks the first model the server returned.
        let connection = AgentConnection.apiKey(try #require(APIKeyProvider.glm.connection))
        #expect(connection.automaticModel(from: merged) == "glm-4.5")
    }
}
