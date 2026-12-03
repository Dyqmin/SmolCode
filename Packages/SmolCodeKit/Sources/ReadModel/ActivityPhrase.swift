import Foundation

/// A tool call's `description` ("Switch to master and pull latest from origin") turned into the words of a
/// running step ("Switching to master and pulling latest from origin") or a finished one ("Switched to master
/// and pulled latest from origin"), like the desktop app (ADR 0106). Rules, not a model call: the first word
/// must be a known verb, and verbs after "and" / "then" follow it unless a verb of their own comes right after
/// ("and tests pass"). Anything else stays as written (nil).
public enum ActivityPhrase {
    public struct Forms: Sendable, Equatable {
        public var running: String
        public var done: String
    }

    public static func forms(_ description: String) -> Forms? {
        let trimmed = description.drop { $0.isWhitespace }
        let lead = String(description.prefix(description.count - trimmed.count))
        let space = trimmed.firstIndex(where: { $0.isWhitespace }) ?? trimmed.endIndex
        let first = String(trimmed[..<space]), rest = String(trimmed[space...])
        guard !first.isEmpty, !matches(rest, #"^\s+of\s"#) else { return nil }  // "Count of rows" is no command

        // "Re-run tests": the prefix stays, the verb after it changes.
        if first.range(of: #"^(re|un|de|pre|co|sub|over|out|mis|auto|post)-(.+)$"#, options: [.regularExpression, .caseInsensitive]) != nil,
           let dash = first.firstIndex(of: "-") {
            let prefix = String(first[..<dash]), verb = String(first[first.index(after: dash)...])
            guard isWord(verb), verbs.contains((prefix + verb).lowercased()) || verbs.contains(verb.lowercased()) else { return nil }
            return Forms(running: lead + prefix + "-" + capitalizedLike(verb, ing(verb)) + following(rest, ing),
                         done: lead + prefix + "-" + capitalizedLike(verb, past(verb)) + following(rest, past))
        }
        guard isWord(first), verbs.contains(first.lowercased()) else { return nil }
        return Forms(running: lead + capitalizedLike(first, ing(first)) + following(rest, ing),
                     done: lead + capitalizedLike(first, past(first)) + following(rest, past))
    }

    // MARK: Verb forms

    /// "pull" → "pulling", "stage" → "staging", "stop" → "stopping", "commit" → "committing".
    static func ing(_ verb: String) -> String {
        let v = verb.lowercased()
        if let irregular = doubledIng[v] { return irregular }
        if matches(verb, #"[^eoy]e$"#) { return String(verb.dropLast()) + "ing" }
        if shortConsonantEnd(verb) { return verb + String(verb.last!) + "ing" }
        return verb + "ing"
    }

    /// "pull" → "pulled", "run" → "ran", "copy" → "copied", "stop" → "stopped".
    static func past(_ verb: String) -> String {
        let v = verb.lowercased()
        if let irregular = irregularPast[v] { return irregular }
        if verb.lowercased().hasSuffix("e") { return verb + "d" }
        if matches(verb, #"[^aeiou]y$"#) { return String(verb.dropLast()) + "ied" }
        if shortConsonantEnd(verb) { return verb + String(verb.last!) + "ed" }
        if let doubled = doubledIng[v] { return String(doubled.dropLast(3)) + "ed" }
        return verb + "ed"
    }

    /// One vowel, ending consonant-vowel-consonant: the last letter doubles ("stop" → "stopping").
    static func shortConsonantEnd(_ verb: String) -> Bool {
        matches(verb, #"[^aeiou][aeiou][bcdfghjklmnpqrstvz]$"#) && verb.lowercased().filter { "aeiou".contains($0) }.count == 1
    }

    /// Verbs after "and" / "then" in the rest of the description take the same form.
    static func following(_ rest: String, _ form: (String) -> String) -> String {
        let ns = rest as NSString
        var out = "", last = 0
        for m in followingVerb.matches(in: rest, range: NSRange(location: 0, length: ns.length)) {
            let word = ns.substring(with: m.range(at: 2))
            let after = ns.substring(from: m.range.location + m.range.length)
            guard joinable.contains(word), !matches(after, verbAhead) else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range(at: 2).location - last)) + form(word)
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    static func isWord(_ s: String) -> Bool { matches(s, #"^[A-Za-z]+$"#) && s != s.uppercased() }
    static func capitalizedLike(_ original: String, _ s: String) -> String {
        original.first?.isUppercase == true ? s.prefix(1).uppercased() + s.dropFirst() : s
    }
    static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }

    static let followingVerb = try! NSRegularExpression(pattern: #"(?<![\w-])((?:(?:[Aa]nd|[Tt]hen)\s+)+)([a-z]{2,16})(?=$|[\s,;!?]|\.(?:\s|$))"#)
    /// "and check the build passes": a verb of its own follows, so "check" isn't the description's.
    static let verbAhead = #"^(?:\s+\w+){0,2}\s+(?:is|are|was|were|has|have|do|does|did|will|would|should|can|could|passes|passed|fails|failed|exists|works|worked|succeeds|succeeded|stays|remains|looks|runs|ran|not|if|when|unless|whether)(?:n['’]t)?\b"#

    // MARK: Word lists

    static let doubledIng: [String: String] = [
        "begin": "beginning", "commit": "committing", "control": "controlling", "debug": "debugging", "emit": "emitting",
        "equip": "equipping", "forget": "forgetting", "format": "formatting", "input": "inputting", "occur": "occurring",
        "omit": "omitting", "output": "outputting", "permit": "permitting", "prefer": "preferring", "quit": "quitting",
        "refer": "referring", "rerun": "rerunning", "reset": "resetting", "screenshot": "screenshotting",
        "snapshot": "snapshotting", "submit": "submitting", "sync": "syncing", "transfer": "transferring",
        "unset": "unsetting", "unwrap": "unwrapping", "unzip": "unzipping",
    ]

    static let irregularPast: [String: String] = [
        "begin": "began", "bind": "bound", "bring": "brought", "build": "built", "buy": "bought", "catch": "caught",
        "choose": "chose", "come": "came", "cut": "cut", "debug": "debugged", "dig": "dug", "do": "did", "draw": "drew",
        "feed": "fed", "feel": "felt", "fight": "fought", "find": "found", "fly": "flew", "forget": "forgot",
        "freeze": "froze", "get": "got", "give": "gave", "go": "went", "have": "had", "hide": "hid", "hit": "hit",
        "hold": "held", "input": "input", "keep": "kept", "know": "knew", "lead": "led", "leave": "left", "let": "let",
        "lose": "lost", "make": "made", "mean": "meant", "meet": "met", "override": "overrode", "overwrite": "overwrote",
        "pay": "paid", "put": "put", "quit": "quit", "read": "read", "rebuild": "rebuilt", "redo": "redid",
        "rerun": "reran", "reset": "reset", "rewrite": "rewrote", "run": "ran", "see": "saw", "seek": "sought",
        "send": "sent", "set": "set", "show": "showed", "shut": "shut", "sit": "sat", "sleep": "slept", "spend": "spent",
        "spin": "spun", "split": "split", "spread": "spread", "stand": "stood", "sweep": "swept", "sync": "synced",
        "take": "took", "teach": "taught", "tear": "tore", "tell": "told", "think": "thought", "throw": "threw",
        "understand": "understood", "undo": "undid", "unset": "unset", "win": "won", "unwrap": "unwrapped",
        "unzip": "unzipped", "write": "wrote",
    ]

    /// Regular verbs a command description starts with.
    static let regular: Set<String> = Set("""
        add analyze append apply archive assert attempt audit autofix await benchmark bisect bump call capture check \
        clear click clone collect compare compile compute configure confirm connect convert copy count create curl \
        decode delete deploy detect determine disable discard dismiss display download dump edit emit enable encode \
        ensure enumerate evaluate examine execute expand expect explore export extract fetch fill filter fix flush \
        focus follow generate grep identify ignore import include initialize inject insert inspect install invoke kill \
        launch lint list load locate look loop measure merge migrate monitor move navigate normalize parse patch pick \
        ping pipe poll post prepare preview print probe profile prune publish pull push queue rebase recheck record \
        recover redirect reduce refresh regenerate reinstall relaunch reload remove rename render reopen repeat replace \
        replay reply report reproduce request resolve restart restore retry revert review save scan screenshot scroll \
        search select serialize serve settle skip snapshot sort spawn squash stage start stash stop strip summarize \
        switch sync tail tally test toggle touch trace track trigger trim truncate try typecheck unblock uninstall \
        unlink unmount unpack update upgrade upload validate verify view visit wait walk warn watch wipe
        """.split(whereSeparator: { $0.isWhitespace }).map(String.init))

    static let verbs: Set<String> = regular.union(irregularPast.keys).union(doubledIng.keys)

    /// Verbs that also read as nouns or adjectives after "and" ("and output", "and clear"): they don't follow.
    static let ambiguous: Set<String> = Set("""
        output input lead feed spread set cut split hit let put quit shut read go make dig tear win fly spin control \
        permit clear look review view watch have hold keep mean feel do see know think understand
        """.split(whereSeparator: { $0.isWhitespace }).map(String.init))

    static let joinable: Set<String> = verbs.subtracting(ambiguous)
}
