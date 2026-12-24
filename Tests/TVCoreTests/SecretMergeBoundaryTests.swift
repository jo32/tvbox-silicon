import Foundation
import Security
import Testing
@testable import TVCore

/// All documents are synthetic fixture values; no vault, Keychain or sync account is accessed.
@Suite struct SecretMergeBoundaryTests {
    private func object(_ data: Data?) throws -> [String: JSONValue] {
        let kept = try #require(data)
        return try JSONDecoder().decode([String: JSONValue].self, from: kept)
    }

    @Test func unionFillsEmptyFieldsButKeepsExplicitFalseAndZero() throws {
        let remote = Data(#"{"emptyText":"","emptyArray":[],"emptyObject":{},"emptyNull":null,"flag":false,"count":0,"kept":"remote"}"#.utf8)
        let local = Data(#"{"emptyText":"text","emptyArray":["array"],"emptyObject":{"fixture":"object"},"emptyNull":"null replacement","flag":true,"count":7,"kept":"local","unusedEmpty":"","new":"new field"}"#.utf8)
        let merged = try object(SecretMerge.union(remote, local))
        #expect(merged["emptyText"] == .string("text"))
        #expect(merged["emptyArray"] == .array([.string("array")]))
        #expect(merged["emptyObject"] == .object(["fixture": .string("object")]))
        #expect(merged["emptyNull"] == .string("null replacement"))
        #expect(merged["flag"] == .bool(false))
        #expect(merged["count"] == .number(0))
        #expect(merged["kept"] == .string("remote"))
        #expect(merged["unusedEmpty"] == nil)
        #expect(merged["new"] == .string("new field"))
    }

    @Test func rebasePreservesForeignEditsToUnchangedNestedFields() throws {
        let base = Data(#"{"changed":{"value":"one"},"unchanged":{"value":"two"},"removed":"three"}"#.utf8)
        let ours = Data(#"{"changed":{"value":"local"},"unchanged":{"value":"two"},"added":"local field"}"#.utf8)
        let current = Data(#"{"changed":{"value":"one","extra":"foreign"},"unchanged":{"value":"foreign"},"removed":"three","new":"foreign field"}"#.utf8)
        let merged = try object(SecretMerge.rebase(ours, from: base, onto: current))
        // A change replaces its own object as a unit; a field the writer did not edit stays exactly as the other device saved it.
        #expect(merged["changed"] == .object(["value": .string("local")]))
        #expect(merged["unchanged"] == .object(["value": .string("foreign")]))
        #expect(merged["removed"] == nil)
        #expect(merged["added"] == .string("local field"))
        #expect(merged["new"] == .string("foreign field"))
    }

    @Test func anUnavailableMemoryStoreIsNotAnEmptyStore() throws {
        let memory = MemorySecretStore()
        let fixture = Data([1, 2, 3])
        try memory.set(fixture, "first")
        try memory.set(Data(), "second")
        #expect(try memory.data("missing") == nil)
        #expect(try memory.data("second") == Data())

        memory.failure = errSecInteractionNotAllowed
        #expect(throws: SecretStoreError.self) { try memory.data("missing") }
        #expect(throws: SecretStoreError.self) { try memory.accounts() }
        #expect(throws: SecretStoreError.self) { try memory.set(Data([4]), "first") }
        #expect(throws: SecretStoreError.self) { try memory.set(nil, "second") }
        memory.failure = nil

        #expect(try memory.accounts() == ["first", "second"])
        #expect(try memory.data("first") == fixture)
        #expect(try memory.data("second") == Data())
    }
}
