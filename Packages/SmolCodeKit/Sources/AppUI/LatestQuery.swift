import Foundation

/// Runs the newest of a series of queries off the main actor (Session search, prompt history). A newer one cancels the
/// one before it, whose answer is dropped however late it comes, so what's applied always belongs to the last `run`.
@MainActor
final class LatestQuery<Value: Sendable> {
    /// The last query's answer isn't in yet.
    private(set) var isPending = false
    private var number = 0
    private var work: Task<Value, Never>?
    private var delivery: Task<Void, Never>?

    func run(_ query: @escaping @Sendable () async -> Value, then apply: @escaping @MainActor (Value) -> Void) {
        cancel()
        isPending = true
        let mine = number
        let work = Task.detached(priority: .userInitiated) { await query() }
        self.work = work
        delivery = Task { [weak self] in
            let value = await work.value
            guard let self, self.number == mine else { return }
            self.isPending = false
            apply(value)
        }
    }

    func cancel() {
        number += 1
        work?.cancel()
        isPending = false
    }

    /// Returns once the last query's answer is applied (tests).
    func settled() async {
        while isPending { await delivery?.value }
    }
}
