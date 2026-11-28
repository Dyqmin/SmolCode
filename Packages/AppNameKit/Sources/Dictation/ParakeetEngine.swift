import FluidAudio
import Foundation

/// Parakeet Ultra (moondream's post-training of NVIDIA's Parakeet TDT v3) through FluidAudio, on the Neural
/// Engine. 25 European languages, punctuation and capitals included. Models live in the app's support folder.
public actor ParakeetEngine: DictationEngine {
    public nonisolated let id = DictationEngineID.parakeet
    private let directory: URL
    private var manager: AsrManager?
    static let version = AsrModelVersion.ultra

    /// `modelsFolder`: where models are kept (`<support>/Models`).
    public init(modelsFolder: URL) {
        // FluidAudio resolves `<parent>/<repo folder>`, so keep its folder name under our own parent.
        directory = modelsFolder.appending(path: AsrModels.defaultCacheDirectory(for: Self.version).lastPathComponent)
    }

    public func isInstalled() async -> Bool {
        manager != nil || AsrModels.modelsExist(at: directory, version: Self.version)
    }

    public func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {
        guard manager == nil else { return }
        let models = try await AsrModels.downloadAndLoad(to: directory, version: Self.version) { p in
            progress(p.fractionCompleted)
        }
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        self.manager = manager
    }

    public func transcribe(_ samples: [Float], language: DictationLanguage) async throws -> String {
        if manager == nil { try await prepare { _ in } }
        guard let manager else { throw DictationError("Parakeet isn't loaded.") }
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        // A Latin-script hint keeps v3-family models from emitting Cyrillic words in Polish (FluidAudio #512).
        let hint: Language = language == .english ? .english : .polish
        let result = try await manager.transcribe(samples, decoderState: &state, language: hint)
        return result.text
    }

    public func unload() async {
        await manager?.cleanup()
        manager = nil
    }
}
