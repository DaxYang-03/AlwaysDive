import Foundation

/// A chunk of normalized mono PCM audio produced by an audio source.
public struct AudioFrame: Sendable, Equatable {
    /// Normalized mono samples in the range [-1.0, 1.0].
    public let samples: [Float]
    /// Sampling rate in Hz (default 16000 Hz).
    public let sampleRate: Int
    /// Relative or epoch timestamp in seconds when this frame was captured.
    public let timestamp: TimeInterval
    /// Optional wall-clock capture time set by live audio sources for staleness and overlap filtering.
    public let capturedAt: Date?
    /// Identifier of the audio origin (e.g. device UID or file name).
    public let sourceTag: String

    public init(
        samples: [Float],
        sampleRate: Int = 16_000,
        timestamp: TimeInterval = 0,
        capturedAt: Date? = nil,
        sourceTag: String = "microphone"
    ) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.timestamp = timestamp
        self.capturedAt = capturedAt
        self.sourceTag = sourceTag
    }

    public var durationSeconds: TimeInterval {
        guard sampleRate > 0 else { return 0 }
        return Double(samples.count) / Double(sampleRate)
    }

    public var rms: Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples {
            sum += sample * sample
        }
        return (sum / Float(samples.count)).squareRoot()
    }

    public var peak: Float {
        var maxValue: Float = 0
        for sample in samples {
            let absValue = abs(sample)
            if absValue > maxValue {
                maxValue = absValue
            }
        }
        return maxValue
    }

    public var int16Samples: [Int16] {
        AudioPCMUtilities.floatToInt16(samples)
    }
}

/// A segmented utterance detected by VAD and ready for ASR transcription.
public struct SpeechSegment: Sendable, Identifiable, Equatable {
    public let id: UUID
    /// Normalized mono Float32 PCM samples in [-1.0, 1.0].
    public let samples: [Float]
    /// Sampling rate in Hz (typically 16000 Hz).
    public let sampleRate: Int
    /// Channel count (1 for mono).
    public let channels: Int
    /// Duration of the segment in seconds.
    public let durationSeconds: TimeInterval
    /// Wall clock time when speech began (including pre-roll).
    public let startedAt: Date
    /// Wall clock time when speech ended.
    public let endedAt: Date
    /// Origin tag (microphone device UID, file fixture, etc.).
    public let sourceTag: String

    public init(
        id: UUID = UUID(),
        samples: [Float],
        sampleRate: Int = 16_000,
        channels: Int = 1,
        startedAt: Date = Date(),
        endedAt: Date = Date(),
        sourceTag: String = "microphone"
    ) {
        self.id = id
        self.samples = samples
        self.sampleRate = sampleRate
        self.channels = max(1, channels)
        if sampleRate > 0 {
            self.durationSeconds = Double(samples.count) / Double(sampleRate * max(1, channels))
        } else {
            self.durationSeconds = 0
        }
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.sourceTag = sourceTag
    }

    public init(
        id: UUID = UUID(),
        int16Samples: [Int16],
        sampleRate: Int = 16_000,
        channels: Int = 1,
        startedAt: Date = Date(),
        endedAt: Date = Date(),
        sourceTag: String = "microphone"
    ) {
        self.init(
            id: id,
            samples: AudioPCMUtilities.int16ToFloat(int16Samples),
            sampleRate: sampleRate,
            channels: channels,
            startedAt: startedAt,
            endedAt: endedAt,
            sourceTag: sourceTag
        )
    }

    public var int16Samples: [Int16] {
        AudioPCMUtilities.floatToInt16(samples)
    }

    /// 16-bit signed little-endian PCM payload at the segment's native sample rate.
    public var pcm16Data: Data {
        AudioPCMUtilities.encodePCM16LittleEndian(samples)
    }

    /// Standard RIFF/WAVE 16-bit PCM container at the segment's native sample rate.
    public func wavData() -> Data {
        AudioPCMUtilities.encodeWAV(
            pcm16Data: pcm16Data,
            sampleRate: sampleRate,
            channels: channels
        )
    }

    /// Resamples the mono Float32 audio linearly to a target sample rate (e.g. 24000 Hz for OpenAI Realtime).
    public func resampledSamples(to targetSampleRate: Int) -> [Float] {
        AudioPCMUtilities.resampleLinear(samples, from: sampleRate, to: targetSampleRate)
    }

    /// Returns 16-bit little-endian PCM data linearly resampled to the requested rate.
    public func resampledPCM16Data(to targetSampleRate: Int) -> Data {
        let converted = resampledSamples(to: targetSampleRate)
        return AudioPCMUtilities.encodePCM16LittleEndian(converted)
    }

    /// Returns a standard RIFF/WAVE container resampled to the requested rate.
    public func resampledWAVData(to targetSampleRate: Int) -> Data {
        let pcm = resampledPCM16Data(to: targetSampleRate)
        return AudioPCMUtilities.encodeWAV(
            pcm16Data: pcm,
            sampleRate: targetSampleRate,
            channels: channels
        )
    }
}

/// CoreAudio input device descriptor.
public struct AudioInputDevice: Sendable, Codable, Identifiable, Equatable, Hashable {
    public var id: String { uid }
    public let uid: String
    public let name: String
    public let isDefault: Bool
    public let sampleRate: Double
    public let channelCount: Int

    public init(
        uid: String,
        name: String,
        isDefault: Bool,
        sampleRate: Double = 16_000,
        channelCount: Int = 1
    ) {
        self.uid = uid
        self.name = name
        self.isDefault = isDefault
        self.sampleRate = sampleRate
        self.channelCount = channelCount
    }
}

/// Abstraction over real microphone capture and deterministic file playback.
public protocol AudioSourceProtocol: Sendable {
    var sourceName: String { get }
    var sampleRate: Int { get }
    func start() async throws -> AsyncThrowingStream<AudioFrame, Error>
    func stop() async
}

/// Configuration parameters for frontend voice activity detection.
public struct VADConfig: Sendable, Codable, Equatable, Hashable {
    /// Absolute RMS floor required to consider a frame active speech.
    public var energyThresholdRMS: Float
    /// Multiplier above the rolling background noise floor RMS.
    public var adaptiveNoiseFloorMultiplier: Float
    /// Lower zero-crossing rate bound to filter DC hum.
    public var minZeroCrossingRate: Float
    /// Upper zero-crossing rate bound to reject pure high-frequency hiss.
    public var maxZeroCrossingRate: Float
    /// Pre-roll buffer duration in milliseconds preserved before speech onset.
    public var preRollMs: Int
    /// Minimum duration of speech in milliseconds to emit a segment.
    public var minSpeechMs: Int
    /// Silence duration in milliseconds before closing an utterance.
    public var silenceHangoverMs: Int
    /// Hard cap on a single utterance length in milliseconds.
    public var maxSegmentMs: Int
    /// Optional external Silero VAD HTTP verification hook on local runtime.
    public var useExternalSileroVAD: Bool
    public var sileroVADEndpoint: String?
    public var sileroSpeechThreshold: Float

    public init(
        energyThresholdRMS: Float = 0.015,
        adaptiveNoiseFloorMultiplier: Float = 2.5,
        minZeroCrossingRate: Float = 0.005,
        maxZeroCrossingRate: Float = 0.55,
        preRollMs: Int = 300,
        minSpeechMs: Int = 240,
        silenceHangoverMs: Int = 650,
        maxSegmentMs: Int = 15_000,
        useExternalSileroVAD: Bool = false,
        sileroVADEndpoint: String? = "http://127.0.0.1:8765/v1/vad",
        sileroSpeechThreshold: Float = 0.5
    ) {
        self.energyThresholdRMS = energyThresholdRMS
        self.adaptiveNoiseFloorMultiplier = adaptiveNoiseFloorMultiplier
        self.minZeroCrossingRate = minZeroCrossingRate
        self.maxZeroCrossingRate = maxZeroCrossingRate
        self.preRollMs = preRollMs
        self.minSpeechMs = minSpeechMs
        self.silenceHangoverMs = silenceHangoverMs
        self.maxSegmentMs = maxSegmentMs
        self.useExternalSileroVAD = useExternalSileroVAD
        self.sileroVADEndpoint = sileroVADEndpoint
        self.sileroSpeechThreshold = sileroSpeechThreshold
    }
}

/// Pure-Swift PCM conversion, linear resampling, and RIFF/WAVE header primitives.
public enum AudioPCMUtilities {
    public static func floatToInt16(_ samples: [Float]) -> [Int16] {
        samples.map { sample in
            let clamped = max(-1.0, min(1.0, sample))
            if clamped >= 1.0 {
                return Int16.max
            } else if clamped <= -1.0 {
                return Int16.min
            }
            return Int16((clamped * Float(Int16.max)).rounded())
        }
    }

    public static func int16ToFloat(_ samples: [Int16]) -> [Float] {
        let scale: Float = 1.0 / 32768.0
        return samples.map { Float($0) * scale }
    }

    public static func encodePCM16LittleEndian(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in floatToInt16(samples) {
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { bytes in
                data.append(contentsOf: bytes)
            }
        }
        return data
    }

    public static func decodePCM16LittleEndian(_ data: Data) -> [Float] {
        let sampleCount = data.count / 2
        guard sampleCount > 0 else { return [] }
        var result = [Float]()
        result.reserveCapacity(sampleCount)
        let scale: Float = 1.0 / 32768.0
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1])
                let value = Int16(bitPattern: lo | (hi << 8))
                result.append(Float(value) * scale)
            }
        }
        return result
    }

    public static func resampleLinear(_ samples: [Float], from sourceRate: Int, to targetRate: Int) -> [Float] {
        guard !samples.isEmpty, sourceRate > 0, targetRate > 0 else { return [] }
        if sourceRate == targetRate { return samples }
        let ratio = Double(targetRate) / Double(sourceRate)
        let outputCount = max(1, Int((Double(samples.count) * ratio).rounded()))
        var output = [Float]()
        output.reserveCapacity(outputCount)
        let step = Double(sourceRate) / Double(targetRate)
        let lastIndex = samples.count - 1
        for i in 0..<outputCount {
            let position = Double(i) * step
            let low = min(lastIndex, Int(position))
            let high = min(lastIndex, low + 1)
            let frac = Float(position - Double(low))
            let interpolated = samples[low] * (1.0 - frac) + samples[high] * frac
            output.append(interpolated)
        }
        return output
    }

    public static func encodeWAV(pcm16Data: Data, sampleRate: Int, channels: Int = 1) -> Data {
        let safeChannels = max(1, channels)
        let bitsPerSample = 16
        let byteRate = sampleRate * safeChannels * (bitsPerSample / 8)
        let blockAlign = safeChannels * (bitsPerSample / 8)
        let dataSize = UInt32(pcm16Data.count)
        let riffSize = UInt32(36) + dataSize

        var wav = Data(capacity: 44 + pcm16Data.count)
        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendUInt32LE(riffSize, to: &wav)
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendUInt32LE(16, to: &wav) // PCM subchunk size
        appendUInt16LE(1, to: &wav) // AudioFormat = 1 (PCM)
        appendUInt16LE(UInt16(safeChannels), to: &wav)
        appendUInt32LE(UInt32(sampleRate), to: &wav)
        appendUInt32LE(UInt32(byteRate), to: &wav)
        appendUInt16LE(UInt16(blockAlign), to: &wav)
        appendUInt16LE(UInt16(bitsPerSample), to: &wav)
        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendUInt32LE(dataSize, to: &wav)
        wav.append(pcm16Data)
        return wav
    }

    private static func appendUInt16LE(_ value: UInt16, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
