import Foundation

/// Decoded RIFF/WAVE audio payload normalized to mono Float32 samples.
public struct DecodedWAV: Sendable, Equatable {
    public let samples: [Float]
    public let sampleRate: Int
    public let originalChannels: Int
    public let bitsPerSample: Int

    public var durationSeconds: TimeInterval {
        guard sampleRate > 0 else { return 0 }
        return Double(samples.count) / Double(sampleRate)
    }

    public init(
        samples: [Float],
        sampleRate: Int,
        originalChannels: Int,
        bitsPerSample: Int
    ) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.originalChannels = originalChannels
        self.bitsPerSample = bitsPerSample
    }
}

public enum WAVCodecError: Error, LocalizedError, Sendable, Equatable {
    case invalidHeader(String)
    case unsupportedFormat(audioFormat: UInt16, bitsPerSample: UInt16)
    case missingChunk(String)
    case truncatedData

    public var errorDescription: String? {
        switch self {
        case .invalidHeader(let reason):
            return "Invalid WAV header: \(reason)"
        case .unsupportedFormat(let format, let bits):
            return "Unsupported WAV format (code \(format), \(bits)-bit)"
        case .missingChunk(let name):
            return "Missing required WAV chunk: \(name)"
        case .truncatedData:
            return "WAV audio data is truncated"
        }
    }
}

/// Pure-Swift WAV encoder, decoder (with full subchunk walking for afconvert/FLLR/LIST), and resampler.
public enum WAVEncoder {
    public static func encode(
        samples: [Float],
        sampleRate: Int = 16_000,
        channels: Int = 1
    ) -> Data {
        let pcm16 = AudioPCMUtilities.encodePCM16LittleEndian(samples)
        return AudioPCMUtilities.encodeWAV(
            pcm16Data: pcm16,
            sampleRate: sampleRate,
            channels: channels
        )
    }

    public static func encode(
        pcm16Data: Data,
        sampleRate: Int = 16_000,
        channels: Int = 1
    ) -> Data {
        AudioPCMUtilities.encodeWAV(
            pcm16Data: pcm16Data,
            sampleRate: sampleRate,
            channels: channels
        )
    }

    public static func resample(
        _ samples: [Float],
        from sourceRate: Int,
        to targetRate: Int
    ) -> [Float] {
        AudioPCMUtilities.resampleLinear(samples, from: sourceRate, to: targetRate)
    }

    public static func readFile(
        at url: URL,
        targetSampleRate: Int? = nil
    ) throws -> DecodedWAV {
        let data = try Data(contentsOf: url)
        var decoded = try decode(data)
        if let targetSampleRate, targetSampleRate > 0, targetSampleRate != decoded.sampleRate {
            let resampled = resample(decoded.samples, from: decoded.sampleRate, to: targetSampleRate)
            decoded = DecodedWAV(
                samples: resampled,
                sampleRate: targetSampleRate,
                originalChannels: decoded.originalChannels,
                bitsPerSample: decoded.bitsPerSample
            )
        }
        return decoded
    }

    public static func decode(_ data: Data) throws -> DecodedWAV {
        guard data.count >= 12 else {
            throw WAVCodecError.invalidHeader("File smaller than 12 bytes")
        }
        let riff = asciiTag(data, offset: 0)
        let wave = asciiTag(data, offset: 8)
        guard riff == "RIFF", wave == "WAVE" else {
            throw WAVCodecError.invalidHeader("Expected RIFF/WAVE magic, got \(riff)/\(wave)")
        }

        var audioFormat: UInt16?
        var channels: UInt16?
        var sampleRate: UInt32?
        var bitsPerSample: UInt16?
        var pcmPayload: Data?

        var cursor = 12
        while cursor + 8 <= data.count {
            let chunkID = asciiTag(data, offset: cursor)
            let chunkSize = Int(readUInt32LE(data, offset: cursor + 4))
            let chunkDataStart = cursor + 8
            let chunkDataEnd = chunkDataStart + chunkSize

            guard chunkDataEnd <= data.count else {
                throw WAVCodecError.truncatedData
            }

            if chunkID == "fmt " {
                guard chunkSize >= 16 else {
                    throw WAVCodecError.invalidHeader("fmt chunk shorter than 16 bytes")
                }
                audioFormat = readUInt16LE(data, offset: chunkDataStart)
                channels = readUInt16LE(data, offset: chunkDataStart + 2)
                sampleRate = readUInt32LE(data, offset: chunkDataStart + 4)
                bitsPerSample = readUInt16LE(data, offset: chunkDataStart + 14)
            } else if chunkID == "data" {
                pcmPayload = data.subdata(in: chunkDataStart..<chunkDataEnd)
            }

            // RIFF chunks are word-aligned (padded to even byte boundary)
            let paddedSize = chunkSize + (chunkSize % 2)
            cursor = chunkDataStart + paddedSize
        }

        guard let format = audioFormat,
              let channelCount = channels,
              let rate = sampleRate,
              let bits = bitsPerSample else {
            throw WAVCodecError.missingChunk("fmt ")
        }
        guard let payload = pcmPayload else {
            throw WAVCodecError.missingChunk("data")
        }
        guard channelCount > 0, rate > 0 else {
            throw WAVCodecError.invalidHeader("Non-positive channel count or sample rate")
        }

        let interleaved: [Float]
        switch (format, bits) {
        case (1, 16):
            interleaved = AudioPCMUtilities.decodePCM16LittleEndian(payload)
        case (3, 32):
            interleaved = decodeFloat32LittleEndian(payload)
        default:
            throw WAVCodecError.unsupportedFormat(audioFormat: format, bitsPerSample: bits)
        }

        let mono: [Float]
        if channelCount == 1 {
            mono = interleaved
        } else {
            let ch = Int(channelCount)
            let frameCount = interleaved.count / ch
            var downmixed = [Float]()
            downmixed.reserveCapacity(frameCount)
            let inv = 1.0 / Float(ch)
            for frame in 0..<frameCount {
                var sum: Float = 0
                let base = frame * ch
                for c in 0..<ch {
                    sum += interleaved[base + c]
                }
                downmixed.append(sum * inv)
            }
            mono = downmixed
        }

        return DecodedWAV(
            samples: mono,
            sampleRate: Int(rate),
            originalChannels: Int(channelCount),
            bitsPerSample: Int(bits)
        )
    }

    private static func asciiTag(_ data: Data, offset: Int) -> String {
        let sub = data.subdata(in: offset..<(offset + 4))
        return String(data: sub, encoding: .ascii) ?? ""
    }

    private static func readUInt16LE(_ data: Data, offset: Int) -> UInt16 {
        let b0 = UInt16(data[data.startIndex + offset])
        let b1 = UInt16(data[data.startIndex + offset + 1])
        return b0 | (b1 << 8)
    }

    private static func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.startIndex + offset])
        let b1 = UInt32(data[data.startIndex + offset + 1])
        let b2 = UInt32(data[data.startIndex + offset + 2])
        let b3 = UInt32(data[data.startIndex + offset + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    private static func decodeFloat32LittleEndian(_ data: Data) -> [Float] {
        let sampleCount = data.count / 4
        guard sampleCount > 0 else { return [] }
        var result = [Float]()
        result.reserveCapacity(sampleCount)
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                let base = i * 4
                let bits = UInt32(bytes[base])
                    | (UInt32(bytes[base + 1]) << 8)
                    | (UInt32(bytes[base + 2]) << 16)
                    | (UInt32(bytes[base + 3]) << 24)
                result.append(Float(bitPattern: bits))
            }
        }
        return result
    }
}
