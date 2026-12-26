import AppCore
import SessionIndex

/// Which agent program runs a Session (ADR 0213). This is the only place that knows (ADR 0222).
extension AppModel {
    /// A new Session's as it was picked or inherited here, else the index's. It never changes once the Session has started.
    func harness(of id: SessionID) -> Harness {
        if let new = newHarnesses[id] { return new }
        if let stored = storedHarnesses[id] { return stored }
        // Neither made here nor indexed: nothing can run it, and the answer isn't remembered.
        guard let record = (try? store.session(id)) ?? nil else { return .claudeCode }
        storedHarnesses[id] = record.harness
        return record.harness
    }

    /// Every Session made here gets its harness when it's made.
    func setHarness(_ harness: Harness, of id: SessionID) {
        newHarnesses[id] = harness
        codexSessions[id] = harness == .codex ? codexSessions[id] ?? CodexSession() : nil
    }

    /// A new Session's agent, with what was picked last for it.
    func begin(_ id: SessionID, with harness: Harness) {
        setHarness(harness, of: id)
        driver(harness).begin(id)
    }

    /// "Claude" or "Codex", for texts about the Session's agent.
    func agentName(_ id: SessionID?) -> String { (id.map(harness(of:)) ?? .claudeCode).agentName }
}
