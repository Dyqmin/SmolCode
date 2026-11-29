import AppCore
import AppKit

/// An Attention change that can play a sound (ADR 0067, 0069). The app ships no sound files: each event plays
/// a macOS system sound or a file the user picks in Settings. Nothing plays until one is chosen.
enum AttentionSound: String, CaseIterable, Identifiable {
    /// A Session started needing you.
    case needsYou
    /// A Session finished a turn you haven't seen yet.
    case finished

    var id: String { rawValue }
    var settingsKey: String { "sound.\(rawValue)" }
    var title: String { self == .needsYou ? "Needs you" : "Finished" }
    /// Off: a default system sound sounded like the "not allowed" alert from an app in the background.
    var defaultChoice: SoundChoice { .none }

    /// The user's choice for this event, from the app's defaults.
    var choice: SoundChoice {
        UserDefaults.standard.string(forKey: settingsKey).map(SoundChoice.init(stored:)) ?? defaultChoice
    }
}

/// What plays for an event, stored as a string: "" (none), "system:Glass", or "file:/path/to/sound.mp3".
enum SoundChoice: Equatable, Hashable {
    case none
    case system(String)
    case file(String)

    init(stored: String) {
        if stored.hasPrefix("system:") { self = .system(String(stored.dropFirst(7))) }
        else if stored.hasPrefix("file:") { self = .file(String(stored.dropFirst(5))) }
        else { self = .none }
    }

    var stored: String {
        switch self {
        case .none: ""
        case .system(let name): "system:" + name
        case .file(let path): "file:" + path
        }
    }

    var title: String {
        switch self {
        case .none: "None"
        case .system(let name): name
        case .file(let path): URL(fileURLWithPath: path).lastPathComponent
        }
    }

    /// The macOS alert sounds (Glass, Ping, Tink…), read from the system's sound folders.
    static var systemNames: [String] {
        let dirs = ["/System/Library/Sounds", "/Library/Sounds", NSHomeDirectory() + "/Library/Sounds"]
        let names = dirs.flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
            .filter { !$0.hasPrefix(".") }
            .map { ($0 as NSString).deletingPathExtension }
        return Array(Set(names)).sorted()
    }

    /// A sound ready to play; nil for none, or when the file is gone (then nothing plays).
    func makeSound() -> NSSound? {
        switch self {
        case .none: nil
        case .system(let name): NSSound(named: NSSound.Name(name))?.copy() as? NSSound
        case .file(let path): NSSound(contentsOf: URL(fileURLWithPath: path), byReference: true)
        }
    }
}

/// Decides which sound a tick of Attention states should play. Pure, so it's tested without audio.
struct AttentionSoundTracker {
    private var needing: Set<SessionID>?
    private var done: Set<SessionID> = []

    /// At most one sound per tick: "needs you" wins over "finished". The first call only records the states,
    /// so launching the app doesn't play a burst for Sessions that were already waiting. A Session you're
    /// looking at (`looking`, nil when the app isn't active) never plays "needs you"; "finished" can't happen
    /// there, since that Session counts as reviewed.
    mutating func update(needing now: Set<SessionID>, done nowDone: Set<SessionID>, looking: SessionID?) -> AttentionSound? {
        defer { needing = now; done = nowDone }
        guard let before = needing else { return nil }
        let newNeeding = now.subtracting(before).subtracting(looking.map { [$0] } ?? [])
        if !newNeeding.isEmpty { return .needsYou }
        if !nowDone.subtracting(done).isEmpty { return .finished }
        return nil
    }
}

/// Plays the sound chosen for an event in Settings.
@MainActor
final class AttentionSoundPlayer {
    private var playing: NSSound?

    func play(_ sound: AttentionSound) { play(sound.choice) }

    func play(_ choice: SoundChoice) {
        playing?.stop()
        playing = choice.makeSound()
        playing?.play()
    }
}
