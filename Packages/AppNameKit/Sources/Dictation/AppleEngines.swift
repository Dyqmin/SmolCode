@preconcurrency import AVFoundation
import Foundation
import Speech

/// Apple's on-device engines through `SpeechAnalyzer` (macOS 26). Dictation (`DictationTranscriber`) has
/// Polish; Speech (`SpeechTranscriber`, the newer model) doesn't (checked 2026-11-28, ADR 0062). Language
/// models are system assets that macOS downloads and shares between apps.
public struct AppleSpeechEngine: DictationEngine {
    public let id: DictationEngineID

    public init(_ id: DictationEngineID) {
        precondition(id != .parakeet)
        self.id = id
    }

    private func module(_ language: DictationLanguage) -> any SpeechModule {
        switch id {
        // No volatile results: a batch run only needs the finished text (with volatile reporting on, the last
        // stretch arrived only as a volatile result in testing).
        case .appleSpeech:
            SpeechTranscriber(locale: language.locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        default:
            DictationTranscriber(locale: language.locale, contentHints: [], transcriptionOptions: [.punctuation],
                                 reportingOptions: [], attributeOptions: [])
        }
    }

    public func isInstalled() async -> Bool {
        let installed = id == .appleSpeech ? await SpeechTranscriber.installedLocales : await DictationTranscriber.installedLocales
        return !installed.isEmpty
    }

    /// Supported locales, to refuse a language the engine lacks before recording.
    public func supports(_ language: DictationLanguage) async -> Bool {
        let all = id == .appleSpeech ? await SpeechTranscriber.supportedLocales : await DictationTranscriber.supportedLocales
        return all.contains { $0.identifier(.bcp47) == language.locale.identifier(.bcp47) }
    }

    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {}

    /// Installs the language's system asset if needed (macOS shows nothing; progress is reported).
    private func install(_ modules: [any SpeechModule], progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: modules) else { return }
        let observation = request.progress.observe(\.fractionCompleted) { p, _ in progress(p.fractionCompleted) }
        defer { observation.invalidate() }
        try await request.downloadAndInstall()
    }

    public func transcribe(_ samples: [Float], language: DictationLanguage) async throws -> String {
        guard await supports(language) else {
            throw DictationError("\(id.title) has no \(language.title). Choose another engine in Settings.")
        }
        let module = module(language)
        try await install([module]) { _ in }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw DictationError("\(id.title) has no audio format for \(language.title).")
        }
        let buffer = try Self.buffer(samples, in: format)
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(modules: [module])
        // Results first, so nothing is missed.
        let collect = Task { () throws -> String in
            var text = ""
            if let t = module as? DictationTranscriber {
                for try await r in t.results where r.isFinal { text += String(r.text.characters) }
            } else if let t = module as? SpeechTranscriber {
                for try await r in t.results where r.isFinal { text += String(r.text.characters) }
            }
            return text
        }
        input.yield(AnalyzerInput(buffer: buffer))
        input.finish()
        try await analyzer.start(inputSequence: stream)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await collect.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func unload() async {}

    /// 16 kHz Float32 samples converted to the analyzer's format.
    static func buffer(_ samples: [Float], in format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: DictationAudio.sampleRate, channels: 1, interleaved: false)!
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)) else {
            throw DictationError("Couldn't prepare the audio.")
        }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        if format == source { return input }
        guard let converter = AVAudioConverter(from: source, to: format),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity:
                AVAudioFrameCount(Double(samples.count) * format.sampleRate / source.sampleRate) + 64) else {
            throw DictationError("Couldn't convert the audio.")
        }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed { status.pointee = .endOfStream; return nil }
            consumed = true
            status.pointee = .haveData
            return input
        }
        if let error { throw DictationError("Couldn't convert the audio: \(error.localizedDescription)") }
        return out
    }
}
