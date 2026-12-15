import Foundation

/// Deterministic WAV/PCM playback audio source for automated E2E tests and Cua VM verification.
public actor FileAudioSource: AudioSourceProtocol {
    public nonisolated let sourceName: String
    public nonisolated let sampleRate: Int

    private let fileURL: URL
    private let frameDurationMs: Int
    /// Playback speed multiplier: 1.0 = real-time paced, 0.0 = emit immediately without sleep.
    private let paceMultiplier: Double
    /// Trailing silence appended after file audio so VAD hangover cleanly closes the final utterance.
    private let trailingSilenceMs: Int

    private var playbackTask: Task<Void, Never>?

    public init(
        fileURL: URL,
        sampleRate: Int = 16_000,
        frameDurationMs: Int = 32,
        paceMultiplier: Double = 0.0,
        trailingSilenceMs: Int = 900
    ) {
        self.fileURL = fileURL
        self.sourceName = fileURL.lastPathComponent
        self.sampleRate = sampleRate
        self.frameDurationMs = max(10, frameDurationMs)
        self.paceMultiplier = max(0.0, paceMultiplier)
        self.trailingSilenceMs = max(0, trailingSilenceMs)
    }

    public func start() async throws -> AsyncThrowingStream<AudioFrame, Error> {
        let decoded = try WAVEncoder.readFile(at: fileURL, targetSampleRate: sampleRate)
        let trailingSamples = (trailingSilenceMs * sampleRate) / 1000
        var samples = decoded.samples
        if trailingSamples > 0 {
            samples.append(contentsOf: [Float](repeating: 0, count: trailingSamples))
        }

        let frameSize = max(160, (sampleRate * frameDurationMs) / 1000)
        let rate = sampleRate
        let tag = sourceName
        let pace = paceMultiplier
        let frameMs = frameDurationMs

        playbackTask?.cancel()

        let (stream, continuation) = AsyncThrowingStream<AudioFrame, Error>.makeStream()
        let task = Task {
            var offset = 0
            var elapsedSeconds: TimeInterval = 0
            let sleepNanos: UInt64 = pace > 0
                ? UInt64((Double(frameMs) / pace) * 1_000_000.0)
                : 0

            while offset < samples.count && !Task.isCancelled {
                let end = min(samples.count, offset + frameSize)
                let slice = Array(samples[offset..<end])
                let frame = AudioFrame(
                    samples: slice,
                    sampleRate: rate,
                    timestamp: elapsedSeconds,
                    sourceTag: tag
                )
                continuation.yield(frame)
                offset = end
                elapsedSeconds += Double(slice.count) / Double(rate)

                if sleepNanos > 0 {
                    try? await Task.sleep(nanoseconds: sleepNanos)
                }
            }
            continuation.finish()
        }

        playbackTask = task
        continuation.onTermination = { _ in
            task.cancel()
        }

        return stream
    }

    public func stop() async {
        playbackTask?.cancel()
        playbackTask = nil
    }
}
