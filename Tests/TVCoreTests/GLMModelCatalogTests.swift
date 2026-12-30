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

    @Test func glmCatalogCoversModelsTheServerOmits() {
        let catalog = APIKeyProvider.glm.catalogModels.map(\.id)
        for id in ["glm-4.7-flash", "glm-4.7-flashx", "glm-4.6v-flash", "glm-4.6v", "glm-5v-turbo",
                   "glm-4.5-airx", "glm-4.1v-thinking-flash", "glm-4-flash-250414", "glm-z1-flash"] {
            #expect(catalog.contains(id), "missing \(id)")
        }
        #expect(APIKeyProvider.glm.connection?.provider == .glm)
        #expect(APIKeyProvider.custom.catalogModels.isEmpty)
    }

    @Test func onlyGlmHasACatalog() {
        for provider in APIKeyProvider.allCases where provider != .glm {
            #expect(provider.catalogModels.isEmpty, "unexpected catalog for \(provider.rawValue)")
        }
    }

    @Test func glmCatalogHoldsOnlyUniqueChatModels() {
        let catalog = APIKeyProvider.glm.catalogModels
        let ids = catalog.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids.allSatisfy { $0.hasPrefix("glm-") && $0 == $0.lowercased() })
        let nonChat = ["embedding", "cogview", "cogvideo", "vidu", "image", "tts", "asr", "voice",
                       "realtime", "rerank", "ocr", "autoglm", "codegeex"]
        #expect(ids.allSatisfy { id in !nonChat.contains { id.contains($0) } })
        #expect(catalog.allSatisfy { $0.name == $0.id })
    }

    @Test func mergeKeepsServerOrderAndAppendsTheRest() throws {
        let catalog = APIKeyProvider.glm.catalogModels
        let merged = AgentHTTP.mergeModels(listed, catalog: catalog)
        #expect(Array(merged.prefix(listed.count)) == listed)
        #expect(Set(merged.map(\.id)).count == merged.count)
        #expect(merged.count > listed.count + 15)
        for id in ["glm-4.7-flash", "glm-4.6v-flash", "glm-5v-turbo"] {
            #expect(merged.contains { $0.id == id })
        }
        // Automatic still picks the first model the server returned.
        let connection = AgentConnection.apiKey(try #require(APIKeyProvider.glm.connection))
        #expect(connection.automaticModel(from: merged) == "glm-4.5")
    }

    @Test func mergeKeepsServerDisplayNames() {
        let server = [AgentModelInfo(id: "glm-4.7-flash", name: "GLM-4.7 Flash Free")]
        let catalog = [AgentModelInfo(id: "glm-4.7-flash", name: "glm-4.7-flash"),
                       AgentModelInfo(id: "glm-4.6v-flash", name: "glm-4.6v-flash")]
        #expect(AgentHTTP.mergeModels(server, catalog: catalog) == [
            AgentModelInfo(id: "glm-4.7-flash", name: "GLM-4.7 Flash Free"),
            AgentModelInfo(id: "glm-4.6v-flash", name: "glm-4.6v-flash"),
        ])
        #expect(AgentHTTP.mergeModels(listed, catalog: []) == listed)
    }
}
