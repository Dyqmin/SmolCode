import Testing
@testable import AppCore

@Test func attentionStatesHaveDistinctLabels() {
    let labels = Set(AttentionState.allCases.map(\.label))
    #expect(labels.count == AttentionState.allCases.count)
}

@Test func markerEnvironmentKeyIsDerivedFromTheName() {
    #expect(AppIdentity.sessionMarkerEnvironmentKey == AppIdentity.name.uppercased() + "_SESSION")
}
