import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

/// Live microphone capture via AVAudioEngine targeting either system default or a specific CoreAudio UID.
public actor CoreAudioMicrophoneSource: AudioSourceProtocol {
    public nonisolated let deviceUID: String?
    public nonisolated let sampleRate: Int
    public nonisolated let frameDurationMs: Int

    private var session: UInt64 = 0
    private var engine: AVAudioEngine?
    private var continuation: AsyncThrowingStream<AudioFrame, Error>.Continuation?

    public nonisolated var sourceName: String {
        if let deviceUID,
           let device = CoreAudioDeviceManager.listInputDevices().first(where: { $0.uid == deviceUID }) {
            return device.name
        }
        return "System Microphone"
    }

    public init(
        deviceUID: String? = nil,
        sampleRate: Int = 16_000,
        frameDurationMs: Int = 32
    ) {
        self.deviceUID = deviceUID
        self.sampleRate = sampleRate
        self.frameDurationMs = max(10, frameDurationMs)
    }

    public func start() async throws -> AsyncThrowingStream<AudioFrame, Error> {
        teardown()
        let openingSession = session
        let granted = await CoreAudioDeviceManager.requestMicrophonePermission()
        try Task.checkCancellation()
        guard openingSession == session else { throw CancellationError() }
        guard granted else {
            throw AudioCaptureError.permissionDenied
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        if let deviceUID {
            guard var audioDeviceID = CoreAudioDeviceManager.deviceID(forUID: deviceUID) else {
                throw AudioCaptureError.deviceNotFound(deviceUID)
            }
            guard let audioUnit = inputNode.audioUnit else {
                throw AudioCaptureError.engineStartFailed("Unable to select the requested microphone")
            }
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &audioDeviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                throw AudioCaptureError.engineStartFailed(
                    "Unable to bind audio device \(deviceUID) (OSStatus \(status))"
                )
            }
        }

        let inputFormat = inputNode.inputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioCaptureError.invalidHardwareFormat
        }

        let targetRate = self.sampleRate
        let frameSize = max(160, (targetRate * self.frameDurationMs) / 1000)
        let sourceTag = self.deviceUID ?? "default-mic"
        let (stream, continuation) = AsyncThrowingStream<AudioFrame, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(16)
        )
        self.engine = engine
        self.continuation = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.teardown(matching: openingSession) }
        }

        // Each tap owns its frame buffer and continuation. A late callback from
        // an old engine can only write to its own already-finished stream.
        let pending = FrameBuffer()
        let hardwareRate = Int(inputFormat.sampleRate.rounded())
        let tapBufferSize = AVAudioFrameCount(max(512, hardwareRate / 25))
        inputNode.installTap(onBus: 0, bufferSize: tapBufferSize, format: inputFormat) { @Sendable buffer, _ in
            let mono = Self.extractMonoFloatSamples(from: buffer)
            guard !mono.isEmpty else { return }
            let resampled = AudioPCMUtilities.resampleLinear(mono, from: hardwareRate, to: targetRate)
            for frame in pending.append(resampled, rate: targetRate, frameSize: frameSize, sourceTag: sourceTag) {
                continuation.yield(frame)
            }
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            teardown()
            throw AudioCaptureError.engineStartFailed(error.localizedDescription)
        }

        return stream
    }

    public func stop() async {
        teardown()
    }

    private func teardown(matching expected: UInt64? = nil) {
        guard expected == nil || expected == session else { return }
        session &+= 1
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            if engine.isRunning {
                engine.stop()
            }
        }
        engine = nil
        continuation?.finish()
        continuation = nil
    }

    final class FrameBuffer: Sendable {
        private let pending = Mutex<[Float]>([])
        private let started = Date()

        func append(_ samples: [Float], rate: Int, frameSize: Int, sourceTag: String) -> [AudioFrame] {
            pending.withLock { buffer in
                var frames: [AudioFrame] = []
                buffer.append(contentsOf: samples)
                while buffer.count >= frameSize {
                    let now = Date()
                    frames.append(AudioFrame(
                        samples: Array(buffer.prefix(frameSize)),
                        sampleRate: rate,
                        timestamp: max(0, now.timeIntervalSince(started)),
                        capturedAt: now,
                        sourceTag: sourceTag
                    ))
                    buffer.removeFirst(frameSize)
                }
                return frames
            }
        }
    }

    private static func extractMonoFloatSamples(from buffer: AVAudioPCMBuffer) -> [Float] {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return [] }
        let channels = Int(buffer.format.channelCount)

        if let floatChannels = buffer.floatChannelData {
            if channels == 1 {
                return Array(UnsafeBufferPointer(start: floatChannels[0], count: frameLength))
            }
            var mono = [Float](repeating: 0, count: frameLength)
            let inv = 1.0 / Float(channels)
            for c in 0..<channels {
                let channelPtr = floatChannels[c]
                for i in 0..<frameLength {
                    mono[i] += channelPtr[i] * inv
                }
            }
            return mono
        }

        if let int16Channels = buffer.int16ChannelData {
            let scale: Float = 1.0 / 32768.0
            var mono = [Float](repeating: 0, count: frameLength)
            let inv = 1.0 / Float(max(1, channels))
            for c in 0..<channels {
                let channelPtr = int16Channels[c]
                for i in 0..<frameLength {
                    mono[i] += Float(channelPtr[i]) * scale * inv
                }
            }
            return mono
        }

        return []
    }
}
