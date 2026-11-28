import AVFoundation
import Foundation
import Testing
@testable import Dictation

@Test func fillersGoInBothLanguages() {
    #expect(TextCleanup.removeFillers("Um, so I think, uh, we should fix it.") == "So I think, we should fix it.")
    #expect(TextCleanup.removeFillers("yyy no więc eee popraw ten test") == "No więc popraw ten test")
    #expect(TextCleanup.removeFillers("Run the tests, um.") == "Run the tests.")
    #expect(TextCleanup.removeFillers("Yyy.") == "")
    // Words that only look like fillers stay.
    #expect(TextCleanup.removeFillers("Ahead of the umbrella error") == "Ahead of the umbrella error")
}

@Test func detectsPolishAndEnglish() {
    #expect(TextCleanup.language(of: "Popraw proszę ten test w pliku i uruchom wszystkie testy jeszcze raz") == "pl")
    #expect(TextCleanup.language(of: "Please fix the failing test in the app model and run all the tests again") == "en")
}

@Test func polishNeverReachesTheModel() async {
    // With the model step on, Polish comes back only filler-free, never rewritten (it was translated in a probe).
    let text = "yyy popraw proszę ten test w pliku app model i potem uruchom wszystkie testy"
    #expect(await TextCleanup.clean(text, polish: true) == "Popraw proszę ten test w pliku app model i potem uruchom wszystkie testy")
}

@Test func samplesConvertToTheAnalyzersFormat() throws {
    let samples = (0..<16_000).map { sin(Float($0) / 10) * 0.5 }
    let int16 = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    let buffer = try AppleSpeechEngine.buffer(samples, in: int16)
    #expect(buffer.format == int16)
    #expect(abs(Int(buffer.frameLength) - 16_000) < 100)
}

@Test func aRephraseIsRejected() {
    let base = "I'm so can you fix the failing test in the app model and then run swift test?"
    #expect(!TextCleanup.keepsTheWords(base, "Fix the failing test in the app model. Run swift test."))
    #expect(TextCleanup.keepsTheWords(base, "So can you fix the failing test in the app model and then run Swift test?"))
}
