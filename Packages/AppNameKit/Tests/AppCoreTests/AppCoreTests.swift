import Testing
@testable import AppCore

@Test func attentionStatesHaveDistinctLabels() {
    let labels = Set(AttentionState.allCases.map(\.label))
    #expect(labels.count == AttentionState.allCases.count)
}

@Test func markerEnvironmentKeyIsDerivedFromAppName() {
    #expect(AppIdentity.sessionMarkerEnvironmentKey == AppIdentity.name.uppercased() + "_SESSION")
}
