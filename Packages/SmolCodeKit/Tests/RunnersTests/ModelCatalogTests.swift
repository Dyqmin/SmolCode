import AppCore
import Foundation
import Testing
@testable import Runners

struct ModelCatalogTests {
    /// The shape `initialize` and `get_settings` answered with on 2.1.352 (cli-facts, "Model list"), trimmed.
    static let initialize = #"""
    {"commands":[],"models":[
     {"value":"default","resolvedModel":"claude-opus-5-5","displayName":"Default (recommended)","description":"Opus 5.5 · For complex work"},
     {"value":"opus","resolvedModel":"claude-opus-5-5","displayName":"Opus 5.5","description":"For complex work"},
     {"value":"sonnet","resolvedModel":"claude-sonnet-5-5","displayName":"Sonnet 5.5","description":"Most efficient"},
     {"value":"claude-opus-4-8","resolvedModel":"claude-opus-4-8","displayName":"Opus 4.8","overflow":true},
     {"resolvedModel":"claude-x-1","displayName":"No value"}]}
    """#
    static let settings = #"{"effective":{"model":"sonnet"},"applied":{"model":"claude-haiku-5-5"}}"#

    static func json(_ s: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) }

    @Test func readsTheListAndTheSettingsModel() throws {
        let catalog = try #require(ModelCatalog(initializeResponse: Self.json(Self.initialize), settings: Self.json(Self.settings)))
        #expect(catalog.entries.map(\.value) == ["default", "opus", "sonnet", "claude-opus-4-8"])
        #expect(catalog.entry("opus")?.displayName == "Opus 5.5")
        // `effective.model` is the settings' own; `applied.model` follows `--model`.
        #expect(catalog.settingsModel == "sonnet" && catalog.modelWithoutChoice == "sonnet")
    }

    @Test func resolvesAliasesDefaultAndFullIDs() throws {
        let catalog = try #require(ModelCatalog(initializeResponse: Self.json(Self.initialize)))
        #expect(catalog.resolvedModel(for: "default") == "claude-opus-5-5")
        #expect(catalog.resolvedModel(for: "sonnet") == "claude-sonnet-5-5")
        #expect(catalog.resolvedModel(for: "claude-opus-4-1") == "claude-opus-4-1")
        #expect(catalog.resolvedModel(for: "best") == nil)
        #expect(catalog.modelWithoutChoice == "default")
        // A model's name is never `default`'s "Default (recommended)".
        #expect(catalog.displayName(forModel: "claude-opus-5-5") == "Opus 5.5")
        #expect(catalog.displayName(forModel: "claude-opus-4-8") == "Opus 4.8")
        #expect(catalog.displayName(forModel: "claude-opus-4-1") == nil)
    }

    @Test func aResponseWithoutModelsGivesNone() throws {
        #expect(ModelCatalog(initializeResponse: try Self.json(#"{"commands":[]}"#)) == nil)
    }
}
