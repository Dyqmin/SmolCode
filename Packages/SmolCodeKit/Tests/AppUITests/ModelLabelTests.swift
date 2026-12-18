import Foundation
@testable import Runners
import Testing
@testable import AppUI

/// The model under the field always names a version, never "Default" (ADR 0175).
struct ModelLabelTests {
    let catalog = ModelCatalog(entries: [
        .init(value: "default", resolvedModel: "claude-opus-5-5", displayName: "Default (recommended)", description: nil),
        .init(value: "opus", resolvedModel: "claude-opus-5-5", displayName: "Opus 5.5", description: nil),
        .init(value: "sonnet", resolvedModel: "claude-sonnet-5-5", displayName: "Sonnet 5.5", description: nil),
    ])

    @Test func anAliasShowsTheModelItRunsAs() {
        #expect(ModelName.label(chosen: "opus", catalog: catalog, lastReply: nil) == "Opus 5.5")
        #expect(ModelName.label(chosen: "opus[1m]", catalog: catalog, lastReply: nil) == "Opus 5.5 (1M)")
        #expect(ModelName.label(chosen: "opusplan", catalog: catalog, lastReply: nil) == "Opus 5.5 Plan")
        // Just switched: the list, not the last reply of another family.
        #expect(ModelName.label(chosen: "sonnet", catalog: catalog, lastReply: "claude-opus-5-5") == "Sonnet 5.5")
    }

    @Test func noChoiceShowsWhatRanElseWhatWouldRun() {
        #expect(ModelName.label(chosen: nil, catalog: catalog, lastReply: "claude-sonnet-5-5") == "Sonnet 5.5")
        #expect(ModelName.label(chosen: nil, catalog: catalog, lastReply: nil) == "Opus 5.5")
        var settings = catalog
        settings.settingsModel = "sonnet"
        #expect(ModelName.label(chosen: nil, catalog: settings, lastReply: nil) == "Sonnet 5.5")
        // A local command's reply (`/usage`) isn't a model.
        #expect(ModelName.label(chosen: nil, catalog: catalog, lastReply: "<synthetic>") == "Opus 5.5")
    }

    @Test func withoutAListTheReplyOfTheSameFamilyGivesTheVersion() {
        #expect(ModelName.label(chosen: "opus", catalog: nil, lastReply: "claude-opus-5-5") == "Opus 5.5")
        #expect(ModelName.label(chosen: "claude-opus-4-8", catalog: nil, lastReply: nil) == "Opus 4.8")
        #expect(ModelName.label(chosen: "sonnet", catalog: nil, lastReply: "claude-opus-5-5") == "Sonnet")
        #expect(ModelName.label(chosen: nil, catalog: nil, lastReply: "claude-opus-5-5") == "Opus 5.5")
    }

    @Test func neverDefault() {
        #expect(ModelName.label(chosen: nil, catalog: nil, lastReply: nil) == "Model")
        #expect(ModelName.label(chosen: nil, catalog: ModelCatalog(entries: [catalog.entries[1]]), lastReply: nil) == "Model")
    }
}
