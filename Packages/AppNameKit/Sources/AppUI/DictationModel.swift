import Dictation
import Foundation
import Observation

/// The composer's mic (ADR 0062): records while on, then transcribes with the chosen engine, tidies the text
/// and hands it to the composer. Nothing is sent: the text waits in the composer.
@MainActor @Observable
final class DictationModel {
    enum Phase: Equatable {
        case idle, recording, transcribing
        /// The engine's model is downloading (0…1).
        case downloading(Double)
    }

    private(set) var phase = Phase.idle
    /// The input level while recording (0…1), for the button's meter.
    private(set) var level: Float = 0
    @ObservationIgnored private let recorder = AudioRecorder()
    @ObservationIgnored private var engines: [DictationEngineID: any DictationEngine] = [:]
    @ObservationIgnored private var unloadTask: Task<Void, Never>?
    @ObservationIgnored private let modelsFolder: URL
    /// Gets the tidied text.
    @ObservationIgnored var onText: ((String) -> Void)?
    /// Gets a problem to show (the error banner).
    @ObservationIgnored var onError: ((String) -> Void)?

    init(modelsFolder: URL) {
        self.modelsFolder = modelsFolder
        recorder.onLevel = { [weak self] value in Task { @MainActor in self?.level = value } }
    }

    // Settings (the Settings window writes the same keys).
    static let engineKey = "dictationEngine", languageKey = "dictationLanguage", tidyKey = "dictationTidyEnglish"
    var engineID: DictationEngineID {
        UserDefaults.standard.string(forKey: Self.engineKey).flatMap(DictationEngineID.init) ?? .parakeet
    }
    var language: DictationLanguage {
        UserDefaults.standard.string(forKey: Self.languageKey).flatMap(DictationLanguage.init) ?? Self.defaultLanguage
    }
    static var defaultLanguage: DictationLanguage {
        Locale.preferredLanguages.first?.hasPrefix("pl") == true ? .polish : .english
    }
    var tidyEnglish: Bool { UserDefaults.standard.object(forKey: Self.tidyKey) as? Bool ?? true }

    private func engine(_ id: DictationEngineID) -> any DictationEngine {
        if let e = engines[id] { return e }
        let e: any DictationEngine = id == .parakeet ? ParakeetEngine(modelsFolder: modelsFolder) : AppleSpeechEngine(id)
        engines[id] = e
        return e
    }

    /// The button: starts, or stops and transcribes.
    func toggle() {
        switch phase {
        case .idle: Task { await start() }
        case .recording: Task { await stop() }
        case .transcribing, .downloading: break
        }
    }

    func start() async {
        guard phase == .idle else { return }
        guard await AudioRecorder.requestAccess() else {
            onError?("Microphone access is off. Turn it on in System Settings › Privacy & Security › Microphone.")
            return
        }
        let engine = engine(engineID)
        // A missing model downloads first (Parakeet: once, 595 MB); the next click records.
        if !(await engine.isInstalled()), engineID == .parakeet {
            phase = .downloading(0)
            do {
                try await engine.prepare { p in Task { @MainActor [weak self] in self?.phase = .downloading(p) } }
                phase = .idle
            } catch {
                phase = .idle
                onError?("Couldn't download \(engineID.title): \(error)")
            }
            return
        }
        do {
            try recorder.start()
            unloadTask?.cancel()
            phase = .recording
        } catch {
            onError?("\(error)")
        }
    }

    func stop() async {
        guard phase == .recording else { return }
        let samples = recorder.stop()
        level = 0
        // Under a third of a second is a stray click.
        guard Double(samples.count) > DictationAudio.sampleRate / 3 else { phase = .idle; return }
        phase = .transcribing
        let id = engineID
        do {
            let raw = try await engine(id).transcribe(samples, language: language)
            let text = await TextCleanup.clean(raw, polish: tidyEnglish)
            if !text.isEmpty { onText?(text) }
        } catch {
            onError?("Couldn't transcribe: \(error)")
        }
        phase = .idle
        scheduleUnload(id)
    }

    /// Drops the recording.
    func cancel() {
        guard phase == .recording else { return }
        _ = recorder.stop()
        level = 0
        phase = .idle
    }

    /// Parakeet holds about 600 MB while loaded, far over the memory budget, so it's unloaded after two quiet
    /// minutes (reloading takes about a second).
    private func scheduleUnload(_ id: DictationEngineID) {
        unloadTask?.cancel()
        let engine = engine(id)
        unloadTask = Task {
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled else { return }
            await engine.unload()
        }
    }
}
