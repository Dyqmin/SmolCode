import Foundation

/// The speech-to-text engines the composer's mic can use, a registry (principle 6). Each takes one finished
/// utterance (16 kHz mono Float32) and returns its text. ADR 0062.
public protocol DictationEngine: Sendable {
    var id: DictationEngineID { get }
    /// Whether the engine is ready without a download.
    func isInstalled() async -> Bool
    /// Downloads and loads what the engine needs. `progress` gets 0…1.
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws
    /// Transcribes one utterance. `language` is a hint (the Apple engines need it; Parakeet detects).
    func transcribe(_ samples: [Float], language: DictationLanguage) async throws -> String
    /// Frees loaded models (called after a quiet period to keep memory down).
    func unload() async
}

public enum DictationEngineID: String, CaseIterable, Sendable, Identifiable {
    case parakeet, appleDictation, appleSpeech
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .parakeet: "Parakeet Ultra"
        case .appleDictation: "Apple Dictation"
        case .appleSpeech: "Apple Speech"
        }
    }

    public var summary: String {
        switch self {
        case .parakeet: "25 European languages including Polish; detects the language. A 595 MB download on first use."
        case .appleDictation: "Polish or English (choose below). No app download; macOS may fetch its language model."
        case .appleSpeech: "Apple's newer model. English only here: it has no Polish."
        }
    }

    /// Whether the engine needs the language chosen (it doesn't detect it).
    public var needsLanguage: Bool { self != .parakeet }
}

/// The language hint for engines that need one.
public enum DictationLanguage: String, CaseIterable, Sendable, Identifiable {
    case polish = "pl-PL", english = "en-US"
    public var id: String { rawValue }
    public var locale: Locale { Locale(identifier: rawValue) }
    public var title: String { self == .polish ? "Polish" : "English" }
}

/// Audio every engine receives.
public enum DictationAudio {
    public static let sampleRate: Double = 16_000
}

public struct DictationError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}
