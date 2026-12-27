/// What fills a Session's context, whichever harness counted it.
struct ContextReport: Equatable, Sendable {
    struct Category: Identifiable, Equatable, Sendable {
        enum Kind: Sendable {
            case used, free
            /// Kept free for compaction.
            case buffer
            /// Loaded on demand, so not in the context now.
            case deferred
        }
        /// The known ones have a color of their own (`ContextReportView`): messages, system_prompt, system_tools, skills, custom_agents,
        /// memory_files.
        var id: String
        var name: String
        var tokens: Int
        var kind = Kind.used
    }

    var model: String?
    var total: Int
    var window: Int
    /// 0 to 100, as the harness rounds it.
    var percentage: Int
    var categories: [Category]
    /// Where it compacts by itself; nil: it doesn't.
    var autoCompactsAt: Int?
    /// Where the numbers come from, for the user.
    var note: String
}
