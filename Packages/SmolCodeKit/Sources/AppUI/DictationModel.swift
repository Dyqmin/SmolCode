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
    @ObservationIgnored private let recorder: any DictationRecorder
    @ObservationIgnored private let requestAccess: @MainActor () async -> Bool
    /// How long an engine stays loaded after its last use.
    @ObservationIgnored private let unloadDelay: Duration
    @ObservationIgnored private var engines: [DictationEngineID: any DictationEngine] = [:]
    @ObservationIgnored private var unloads: [DictationEngineID: Task<Void, Never>] = [:]
    /// A start waits for macOS to say whether the microphone may be used, or for the engine to look for its model.
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private let modelsFolder: URL
    /// Gets the tidied text.
    @ObservationIgnored var onText: ((String) -> Void)?
    /// Gets a problem to show (the error banner).
    @ObservationIgnored var onError: ((String) -> Void)?

    /// The rest stands in for the microphone and the engines in tests.
    init(modelsFolder: URL, recorder: any DictationRecorder = AudioRecorder(), engines: [any DictationEngine] = [],
         unloadDelay: Duration = .seconds(120), requestAccess: @escaping @MainActor () async -> Bool = { await AudioRecorder.requestAccess() }) {
        self.modelsFolder = modelsFolder
        self.recorder = recorder
        self.unloadDelay = unloadDelay
        self.requestAccess = requestAccess
        self.engines = Dictionary(engines.map { ($0.id, $0) }) { $1 }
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

    /// The button: starts, or stops and transcribes. While a start still waits it ends that one: push-to-talk was let go.
    func toggle() {
        switch phase {
        case .idle where isStarting: isStarting = false
        case .idle: Task { await start() }
        case .recording: Task { await stop() }
        case .transcribing, .downloading: break
        }
    }

    func start() async {
        guard phase == .idle, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        guard await requestAccess() else {
            onError?("Microphone access is off. Turn it on in System Settings › Privacy & Security › Microphone.")
            return
        }
        let id = engineID, engine = engine(id)
        // A missing model downloads first (Parakeet: once, 595 MB); the next click records.
        let isInstalled = await engine.isInstalled()
        guard isStarting else { return }
        if !isInstalled, id == .parakeet {
            phase = .downloading(0)
            do {
                try await engine.prepare { p in Task { @MainActor [weak self] in self?.phase = .downloading(p) } }
                phase = .idle
            } catch {
                phase = .idle
                onError?("Couldn't download \(id.title): \(error)")
            }
            return
        }
        do {
            try recorder.start()
            unloads.removeValue(forKey: id)?.cancel()
            phase = .recording
        } catch {
            onError?("\(error)")
        }
    }

    func stop() async {
        guard phase == .recording else { return }
        let samples = recorder.stop()
        level = 0
        let id = engineID
        defer { scheduleUnload(id) }  // however it ends
        // Under a third of a second is a stray click.
        guard Double(samples.count) > DictationAudio.sampleRate / 3 else { phase = .idle; return }
        phase = .transcribing
        do {
            let raw = try await engine(id).transcribe(samples, language: language)
            let text = await TextCleanup.clean(raw, polish: tidyEnglish)
            if !text.isEmpty { onText?(text) }
        } catch {
            onError?("Couldn't transcribe: \(error)")
        }
        phase = .idle
    }

    /// Drops the recording.
    func cancel() {
        guard phase == .recording else { return }
        _ = recorder.stop()
        level = 0
        phase = .idle
        scheduleUnload(engineID)
    }

    /// Parakeet holds about 600 MB while loaded, far over the memory budget, so it's unloaded after two quiet
    /// minutes (reloading takes about a second).
    private func scheduleUnload(_ id: DictationEngineID) {
        unloads[id]?.cancel()
        let engine = engine(id)
        unloads[id] = Task { [unloadDelay] in
            try? await Task.sleep(for: unloadDelay)
            guard !Task.isCancelled else { return }
            await engine.unload()
        }
    }
}
