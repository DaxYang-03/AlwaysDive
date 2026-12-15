import AVFoundation
import CoreAudio
import Foundation

public enum AudioCaptureError: Error, LocalizedError, Sendable, Equatable {
    case permissionDenied
    case deviceNotFound(String)
    case engineStartFailed(String)
    case invalidHardwareFormat

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Microphone permission is not granted"
        case .deviceNotFound(let uid):
            return "Audio input device not found: \(uid)"
        case .engineStartFailed(let detail):
            return "Failed to start audio capture engine: \(detail)"
        case .invalidHardwareFormat:
            return "Audio input hardware reported an unsupported format"
        }
    }
}

/// Enumerates macOS CoreAudio input devices (including virtual microphones such as BlackHole 2ch)
/// and checks Microphone TCC authorization status.
public enum CoreAudioDeviceManager {
    public static func microphonePermissionGranted() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    public static func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    public static func defaultInputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    public static func listInputDevices() -> [AudioInputDevice] {
        let defaultID = defaultInputDeviceID()
        var results: [AudioInputDevice] = []

        for deviceID in allDeviceIDs() {
            let channels = inputChannelCount(for: deviceID)
            guard channels > 0 else { continue }
            guard let uid = stringProperty(
                deviceID: deviceID,
                selector: kAudioDevicePropertyDeviceUID
            ) else { continue }
            let name = stringProperty(
                deviceID: deviceID,
                selector: kAudioObjectPropertyName
            ) ?? uid
            let sampleRate = nominalSampleRate(for: deviceID) ?? 48_000
            results.append(
                AudioInputDevice(
                    uid: uid,
                    name: name,
                    isDefault: deviceID == defaultID,
                    sampleRate: sampleRate,
                    channelCount: channels
                )
            )
        }

        return results.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault {
                return lhs.isDefault
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public static func deviceID(forUID targetUID: String) -> AudioDeviceID? {
        for id in allDeviceIDs() where inputChannelCount(for: id) > 0 {
            if stringProperty(deviceID: id, selector: kAudioDevicePropertyDeviceUID) == targetUID {
                return id
            }
        }
        return nil
    }

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }
        return deviceIDs
    }

    private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return 0
        }
        let rawBuffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBuffer.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawBuffer) == noErr else {
            return 0
        }
        let listPointer = rawBuffer.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(listPointer)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfValue: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfValue)
        guard status == noErr, let cfString = cfValue?.takeRetainedValue() else {
            return nil
        }
        return cfString as String
    }

    private static func nominalSampleRate(for deviceID: AudioDeviceID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        guard status == noErr, rate > 0 else { return nil }
        return rate
    }
}
