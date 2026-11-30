import AVFoundation
import Foundation
import Testing
@testable import Dictation

/// Real engines on speech synthesized by `say` (no microphone). Off by default: they can download system
/// speech assets or the 595 MB Parakeet model. Run with `DICTATION_PROBE=1 swift test --filter EngineProbe`.
private let probe = ProcessInfo.processInfo.environment["DICTATION_PROBE"] == "1"

private func synthesize(_ text: String, voice: String) throws -> [Float] {
    let url = FileManager.default.temporaryDirectory.appending(path: "dictation-\(UUID().uuidString).aiff")
    defer { try? FileManager.default.removeItem(at: url) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    p.arguments = ["-v", voice, "-o", url.path, text]
    try p.run(); p.waitUntilExit()
    let file = try AVAudioFile(forReading: url)
    let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: input)
    let converter = AVAudioConverter(from: file.processingFormat, to: target)!
    let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(file.length) * 16_000 / file.processingFormat.sampleRate) + 64)!
    var done = false
    var error: NSError?
    converter.convert(to: out, error: &error) { _, status in
        if done { status.pointee = .endOfStream; return nil }
        done = true; status.pointee = .haveData; return input
    }
    return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
}

@Test(.enabled(if: probe)) func appleDictationEnglish() async throws {
    let samples = try synthesize("um so can you fix the failing test in the app model and then run swift test", voice: "Samantha")
    let start = Date()
    let text = try await AppleSpeechEngine(.appleDictation).transcribe(samples, language: .english)
    print("Apple Dictation EN (\(String(format: "%.2f", Date().timeIntervalSince(start)))s):", text)
    let tidy = await TextCleanup.clean(text, polish: true)
    print("tidied:", tidy)
    #expect(text.lowercased().contains("test"))
}

@Test(.enabled(if: probe)) func appleDictationPolish() async throws {
    let samples = try synthesize("popraw proszę ten test w pliku i potem uruchom wszystkie testy jeszcze raz", voice: "Zosia")
    let start = Date()
    let text = try await AppleSpeechEngine(.appleDictation).transcribe(samples, language: .polish)
    print("Apple Dictation PL (\(String(format: "%.2f", Date().timeIntervalSince(start)))s):", text)
    #expect(!text.isEmpty)
}

@Test(.enabled(if: probe && ProcessInfo.processInfo.environment["DICTATION_PARAKEET"] == "1"))
func parakeetPolishAndEnglish() async throws {
    // DICTATION_MODELS: reuse the app's folder (`<support>/Models`) so the model isn't downloaded twice.
    let folder = ProcessInfo.processInfo.environment["DICTATION_MODELS"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.temporaryDirectory.appending(path: "dictation-models")
    let engine = ParakeetEngine(modelsFolder: folder)
    let t0 = Date()
    try await engine.prepare { _ in }
    print("Parakeet load:", String(format: "%.1f", Date().timeIntervalSince(t0)), "s")
    for (text, voice, lang) in [("popraw proszę ten test w pliku i potem uruchom wszystkie testy jeszcze raz", "Zosia", DictationLanguage.polish),
                                ("um so can you fix the failing test in the app model and then run swift test", "Samantha", .english)] {
        let start = Date()
        let out = try await engine.transcribe(try synthesize(text, voice: voice), language: lang)
        print("Parakeet \(lang.title) (\(String(format: "%.2f", Date().timeIntervalSince(start)))s):", out)
    }
}
