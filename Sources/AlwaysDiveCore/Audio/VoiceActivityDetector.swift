import Foundation

/// Per-frame output from VoiceActivityDetector.
public struct VADStepResult: Sendable, Equatable {
    public let isSpeechActive: Bool
    /// Normalized 0.0 to 1.0 audio level for UI metering.
    public let inputLevel: Float
    /// Completed utterance emitted when hangover expires or max segment cap is hit.
    public let completedSegment: SpeechSegment?

    public init(
        isSpeechActive: Bool,
        inputLevel: Float,
        completedSegment: SpeechSegment? = nil
    ) {
        self.isSpeechActive = isSpeechActive
        self.inputLevel = max(0, min(1, inputLevel))
        self.completedSegment = completedSegment
    }
}

/// Optional external Silero VAD verification hook (e.g., local Python sherpa-onnx runtime).
public typealias ExternalVADVerifier = @Sendable (SpeechSegment) async throws -> Bool

/// Low-CPU pure-Swift adaptive RMS + ZCR + hangover Voice Activity Detector
/// with 300 ms pre-roll preservation and optional external Silero VAD HTTP verification.
public actor VoiceActivityDetector {
    private var config: VADConfig
    private let sampleRate: Int
    private var preRollBuffer: AudioRingBuffer
    private let externalVerifier: ExternalVADVerifier?
    private let injectedSession: URLSession?

    private static let loopbackSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config)
    }()

    private var noiseFloorRMS: Float = 0.004
    private var inSpeech: Bool = false
    private var activeSamples: [Float] = []
    private var activeSpeechMs: Double = 0
    private var trailingSilenceMs: Double = 0
    private var segmentStartDate: Date?
    private var segmentLastFrameDate: Date?
    private var lastSourceTag: String = "microphone"

    public init(
        config: VADConfig = VADConfig(),
        sampleRate: Int = 16_000,
        externalVerifier: ExternalVADVerifier? = nil,
        session: URLSession? = nil
    ) {
        self.config = config
        self.sampleRate = max(8_000, sampleRate)
        self.preRollBuffer = AudioRingBuffer(durationMs: config.preRollMs, sampleRate: max(8_000, sampleRate))
        self.externalVerifier = externalVerifier
        self.injectedSession = session
    }

    public func updateConfig(_ newConfig: VADConfig) {
        let preRollChanged = newConfig.preRollMs != config.preRollMs
        self.config = newConfig
        if preRollChanged {
            self.preRollBuffer = AudioRingBuffer(durationMs: newConfig.preRollMs, sampleRate: sampleRate)
        }
    }

    public func reset() {
        inSpeech = false
        activeSamples.removeAll(keepingCapacity: true)
        activeSpeechMs = 0
        trailingSilenceMs = 0
        segmentStartDate = nil
        segmentLastFrameDate = nil
        preRollBuffer.clear()
        noiseFloorRMS = 0.004
    }

    public func process(_ frame: AudioFrame) async throws -> VADStepResult {
        guard !frame.samples.isEmpty else {
            return VADStepResult(isSpeechActive: inSpeech, inputLevel: 0)
        }

        lastSourceTag = frame.sourceTag
        let samples = frame.sampleRate == sampleRate
            ? frame.samples
            : AudioPCMUtilities.resampleLinear(frame.samples, from: frame.sampleRate, to: sampleRate)
        let frameMs = (Double(samples.count) / Double(sampleRate)) * 1000.0

        let rms = computeRMS(samples)
        let zcr = computeZCR(samples)
        let normalizedLevel = normalizeLevel(rms: rms)

        let adaptiveThreshold = max(
            config.energyThresholdRMS,
            noiseFloorRMS * config.adaptiveNoiseFloorMultiplier
        )
        let isVoiceFrame = rms >= adaptiveThreshold
            && zcr >= config.minZeroCrossingRate
            && zcr <= config.maxZeroCrossingRate

        if !inSpeech {
            if isVoiceFrame {
                inSpeech = true
                trailingSilenceMs = 0
                activeSpeechMs = frameMs
                let frameTime = frame.capturedAt ?? Date()
                segmentStartDate = frameTime.addingTimeInterval(-Double(config.preRollMs) / 1000.0)
                segmentLastFrameDate = frameTime
                activeSamples = preRollBuffer.drain()
                activeSamples.append(contentsOf: samples)
            } else {
                updateNoiseFloor(rms: rms)
                preRollBuffer.append(samples)
            }
            return VADStepResult(isSpeechActive: inSpeech, inputLevel: normalizedLevel)
        }

        activeSamples.append(contentsOf: samples)
        if let capturedAt = frame.capturedAt {
            segmentLastFrameDate = capturedAt
        }
        if isVoiceFrame {
            activeSpeechMs += frameMs
            trailingSilenceMs = 0
        } else {
            trailingSilenceMs += frameMs
            updateNoiseFloor(rms: rms, alpha: 0.01)
        }

        let totalBufferedMs = (Double(activeSamples.count) / Double(sampleRate)) * 1000.0
        let hitHangover = trailingSilenceMs >= Double(config.silenceHangoverMs)
        let hitMaxCap = totalBufferedMs >= Double(config.maxSegmentMs)

        if hitHangover || hitMaxCap {
            let segment = try await finalizeCurrentSegment()
            return VADStepResult(
                isSpeechActive: false,
                inputLevel: normalizedLevel,
                completedSegment: segment
            )
        }

        return VADStepResult(isSpeechActive: true, inputLevel: normalizedLevel)
    }

    /// Flushes any active buffered utterance (useful when a deterministic WAV source finishes).
    public func flush() async throws -> SpeechSegment? {
        guard inSpeech else { return nil }
        return try await finalizeCurrentSegment()
    }

    // Detach the completed segment before suspending for external verification.
    // A late verifier must never clear samples from a restarted microphone.
    private func takeCurrentSegment() -> SpeechSegment? {
        defer {
            inSpeech = false
            activeSamples.removeAll(keepingCapacity: true)
            activeSpeechMs = 0
            trailingSilenceMs = 0
            segmentStartDate = nil
            segmentLastFrameDate = nil
        }

        guard activeSpeechMs >= Double(config.minSpeechMs), !activeSamples.isEmpty else {
            return nil
        }

        let endedAt = segmentLastFrameDate ?? Date()
        return SpeechSegment(
            samples: activeSamples,
            sampleRate: sampleRate,
            channels: 1,
            startedAt: segmentStartDate ?? endedAt,
            endedAt: endedAt,
            sourceTag: lastSourceTag
        )
    }

    private func finalizeCurrentSegment() async throws -> SpeechSegment? {
        guard let segment = takeCurrentSegment() else { return nil }
        try Task.checkCancellation()

        if let verifier = externalVerifier {
            let confirmed = try await verifier(segment)
            return confirmed ? segment : nil
        }

        if config.useExternalSileroVAD, let endpoint = config.sileroVADEndpoint {
            let confirmed = try await verifyWithSileroHTTP(segment: segment, endpoint: endpoint)
            return confirmed ? segment : nil
        }

        return segment
    }

    private func updateNoiseFloor(rms: Float, alpha: Float = 0.05) {
        let clampedSample = min(rms, max(config.energyThresholdRMS * 0.9, 0.02))
        noiseFloorRMS = (1.0 - alpha) * noiseFloorRMS + alpha * clampedSample
        noiseFloorRMS = max(0.001, min(0.05, noiseFloorRMS))
    }

    private func computeRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples {
            sum += s * s
        }
        return (sum / Float(samples.count)).squareRoot()
    }

    private func computeZCR(_ samples: [Float]) -> Float {
        guard samples.count > 1 else { return 0 }
        var crossings = 0
        var prev = samples[0]
        for i in 1..<samples.count {
            let curr = samples[i]
            if (prev >= 0 && curr < 0) || (prev < 0 && curr >= 0) {
                crossings += 1
            }
            prev = curr
        }
        return Float(crossings) / Float(samples.count - 1)
    }

    private func normalizeLevel(rms: Float) -> Float {
        guard rms > 1e-6 else { return 0 }
        let db = 20.0 * log10(Double(rms))
        let scaled = (db + 60.0) / 60.0
        return Float(max(0.0, min(1.0, scaled)))
    }

    /// Sends multipart/form-data (file WAV + threshold + silence/speech duration hints) to /v1/vad.
    /// Rethrows CancellationError directly; falls back to local decision if the optional runtime is offline.
    private func verifyWithSileroHTTP(segment: SpeechSegment, endpoint: String) async throws -> Bool {
        try Task.checkCancellation()
        guard let url = URL(string: endpoint) else { return true }

        let boundary = "AlwaysDiveVAD-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 2.0
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.buildSileroMultipartBody(
            boundary: boundary,
            wavData: segment.wavData(),
            threshold: config.sileroSpeechThreshold,
            minSilenceDurationSeconds: Double(config.silenceHangoverMs) / 1000.0,
            minSpeechDurationSeconds: Double(config.minSpeechMs) / 1000.0
        )

        struct Response: Decodable {
            let has_speech: Bool?
            let speech_ratio: Float?
            let speech_probability: Float?
        }

        do {
            let activeSession = Self.resolveSession(injected: injectedSession, for: url)
            let (data, response) = try await activeSession.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return true
            }
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            if let hasSpeech = decoded.has_speech {
                return hasSpeech
            }
            if let probability = decoded.speech_probability {
                return probability >= config.sileroSpeechThreshold
            }
            if let ratio = decoded.speech_ratio {
                return ratio > 0
            }
            return true
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            // Fall back to local RMS+ZCR decision if local Silero HTTP runtime is offline.
            return true
        }
    }

    static func isLoopbackHost(_ host: String?) -> Bool {
        guard let host else { return false }
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "127.0.0.1"
            || normalized == "localhost"
            || normalized == "::1"
            || normalized == "[::1]"
    }

    static func resolveSession(injected: URLSession?, for url: URL) -> URLSession {
        if let injected {
            return injected
        }
        return isLoopbackHost(url.host) ? loopbackSession : .shared
    }

    private static func buildSileroMultipartBody(
        boundary: String,
        wavData: Data,
        threshold: Float,
        minSilenceDurationSeconds: Double,
        minSpeechDurationSeconds: Double
    ) -> Data {
        var body = Data()

        func appendField(name: String, value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }

        appendField(name: "threshold", value: String(format: "%.3f", threshold))
        appendField(name: "min_silence_duration", value: String(format: "%.3f", minSilenceDurationSeconds))
        appendField(name: "min_speech_duration", value: String(format: "%.3f", minSpeechDurationSeconds))

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"segment.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        return body
    }
}
