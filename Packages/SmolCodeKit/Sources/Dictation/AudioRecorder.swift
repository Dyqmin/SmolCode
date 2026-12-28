@preconcurrency import AVFoundation
import Foundation

/// Records an utterance.
public protocol DictationRecorder: AnyObject {
    /// The input level (0…1) for the button's meter, called on any thread.
    var onLevel: (@Sendable (Float) -> Void)? { get set }
    func start() throws
    /// Stops and returns everything recorded.
    func stop() -> [Float]
}

/// Records the default microphone with `AVAudioEngine` into 16 kHz mono Float32, the format every engine takes.
/// The engine runs only between `start` and `stop`; nothing listens otherwise.
public final class AudioRecorder: DictationRecorder, @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples: [Float] = []
    private var converter: AVAudioConverter?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: DictationAudio.sampleRate,
                                       channels: 1, interleaved: false)!
    /// The input level (0…1) for the button's meter, called on the audio thread.
    public var onLevel: (@Sendable (Float) -> Void)?

    public init() {}

    /// Asks for the microphone once (the system remembers). False when denied.
    public static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    public func start() throws {
        lock.withLock { samples.removeAll(keepingCapacity: true) }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw DictationError("No microphone is available.") }
        converter = AVAudioConverter(from: format, to: target)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw DictationError("Couldn't start the microphone: \(error.localizedDescription)")
        }
    }

    /// Stops and returns everything recorded.
    public func stop() -> [Float] {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        return lock.withLock { samples }
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let data = out.floatChannelData?[0] else { return }
        let chunk = Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
        lock.withLock { samples.append(contentsOf: chunk) }
        if let onLevel, !chunk.isEmpty {
            let rms = sqrt(chunk.reduce(0) { $0 + $1 * $1 } / Float(chunk.count))
            onLevel(min(1, rms * 8))
        }
    }
}
