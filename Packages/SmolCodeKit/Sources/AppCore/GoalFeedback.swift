import Foundation

/// What Claude Code tells the model after a reply that doesn't meet its goal (cli-facts, "Goals"):
/// `Stop hook feedback:\n[<the goal>]: <why not yet>`. A Stop hook of the user's own reads the same but for the goal.
public enum GoalFeedback {
    private static let start = "Stop hook feedback:\n["

    public static func reason(_ text: String, objective: String) -> String? {
        let lead = start + objective + "]: "
        guard text.hasPrefix(lead) else { return nil }
        return text.dropFirst(lead.count).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The `goal_status` lines Claude Code writes after each check.
public enum GoalStatus {
    /// Whether the last check in this end of a transcript found the goal met; nil: there's none in it.
    public static func lastMet(in tail: Data) -> Bool? {
        let word = Data(#""goal_status""#.utf8), newline = Data([UInt8(ascii: "\n")])
        var end = tail.endIndex
        while let found = tail.range(of: word, options: .backwards, in: tail.startIndex..<end) {
            let start = tail.range(of: newline, options: .backwards, in: tail.startIndex..<found.lowerBound)?.upperBound ?? tail.startIndex
            let stop = tail.range(of: newline, in: found.upperBound..<tail.endIndex)?.lowerBound ?? tail.endIndex
            if let json = try? JSONDecoder().decode(JSONValue.self, from: Data(tail[start..<stop])), let status = json["attachment"],
               status["type"]?.stringValue == "goal_status" { return status["met"]?.boolValue }
            end = start
        }
        return nil
    }
}
