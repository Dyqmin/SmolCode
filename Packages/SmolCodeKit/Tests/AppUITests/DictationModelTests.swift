import Dictation
import Foundation
import Synchronization
import Testing
@testable import AppUI

/// The mic without a microphone or a model.
@MainActor @Suite(.serialized)
struct DictationModelTests {
    private final class Recorder: DictationRecorder {
        var onLevel: (@Sendable (Float) -> Void)?
        var starts = 0, samples: [Float] = Array(repeating: 0, count: 16_000)
        func start() throws { starts += 1 }
        func stop() -> [Float] { samples }
    }
    private final class Engine: DictationEngine {
        let id: DictationEngineID
        let unloads = Mutex(0), prepares = Mutex(0), installed: Bool
        init(_ id: DictationEngineID, installed: Bool = true) { (self.id, self.installed) = (id, installed) }
        func isInstalled() async -> Bool { installed }
        func prepare(progress: @escaping @Sendable (Double) -> Void) async throws { prepares.withLock { $0 += 1 } }
        func transcribe(_ samples: [Float], language: DictationLanguage) async throws -> String { "" }
        func unload() async { unloads.withLock { $0 += 1 } }
    }

    private func eventually(_ done: () -> Bool) async -> Bool {
        for _ in 0..<400 { if done() { return true }; try? await Task.sleep(for: .milliseconds(5)) }
        return done()
    }

    /// Released, or clicked again, while macOS still asks about the microphone: that's the end of it, not a second start.
    @Test(arguments: [true, false]) func aSecondClickDuringThePermissionPromptEndsTheFirst(installed: Bool) async throws {
        var answer: [CheckedContinuation<Bool, Never>] = []
        let recorder = Recorder(), engine = Engine(.parakeet, installed: installed)
        let model = DictationModel(modelsFolder: URL(fileURLWithPath: "/none"), recorder: recorder, engines: [engine]) {
            await withCheckedContinuation { answer.append($0) }
        }
        model.toggle()
        #expect(await eventually { answer.count == 1 })
        model.toggle()
        _ = await eventually { answer.count == 2 }
        for a in answer { a.resume(returning: true) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(answer.count == 1 && recorder.starts == 0 && engine.prepares.withLock { $0 } == 0 && model.phase == .idle)
        // The next click is a new one.
        answer = []
        model.toggle()
        try #require(await eventually { answer.count == 1 })
        answer[0].resume(returning: true)
        #expect(await eventually { installed ? recorder.starts == 1 : engine.prepares.withLock { $0 } == 1 })
    }

    /// Parakeet holds about 600 MB: whatever ends its last use, it goes after a while.
    @Test func anEngineIsUnloadedAfterAStrayClickAndAfterAnotherOne() async throws {
        let recorder = Recorder(), parakeet = Engine(.parakeet), apple = Engine(.appleSpeech)
        let model = DictationModel(modelsFolder: URL(fileURLWithPath: "/none"), recorder: recorder, engines: [parakeet, apple],
                                   unloadDelay: .milliseconds(150)) { true }
        defer { UserDefaults.standard.removeObject(forKey: DictationModel.engineKey) }
        func dictate(_ engine: DictationEngineID, samples: Int) async {
            UserDefaults.standard.set(engine.rawValue, forKey: DictationModel.engineKey)
            recorder.samples = Array(repeating: 0, count: samples)
            await model.start()
            await model.stop()
        }
        await dictate(.parakeet, samples: 16_000)
        await dictate(.parakeet, samples: 10)  // a stray click
        #expect(await eventually { parakeet.unloads.withLock { $0 } == 1 })
        await dictate(.parakeet, samples: 16_000)
        await dictate(.appleSpeech, samples: 16_000)
        #expect(await eventually { parakeet.unloads.withLock { $0 } == 2 })
    }
}
