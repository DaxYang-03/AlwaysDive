import CoreAudio
import Foundation
import Security

/// Activity on any input device, excluding this process. No sample data is accessed.
public enum CoreAudioInputActivity: String, Sendable, Codable {
    static let pollIntervalMilliseconds = 500

    case idle
    case busy
    case unavailable
    /// Used only for observations that explicitly nominate a delivery target.
    case targetOnly
    /// Still busy. This does not identify the application that requested
    /// the recording or authorize another round of listening.
    case systemCaptureBusy

    public static func current(targetBundleIDs: Set<String> = []) -> Self {
        do {
            return inspect(try AudioHardwareSystem.shared.processes, targetBundleIDs: targetBundleIDs)
        } catch {
            return .unavailable
        }
    }

    static func currentForVoicePreparation(targetBundleIDs: Set<String>) -> Self {
        do {
            return inspect(try AudioHardwareSystem.shared.processes, targetBundleIDs: targetBundleIDs,
                           verifySystemInput: verifiedSystemInput)
        } catch {
            return .unavailable
        }
    }

    // Constrain the observation to the signed system recorder on the default
    // built-in microphone. Never treat its input as idle or as target-owned.
    fileprivate static func verifiedSystemInput(_ process: AudioHardwareProcess, pid: pid_t) -> Bool {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var address = inputDevices
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(process.id, &address, 0, nil, &size, &device) == noErr,
              size == MemoryLayout<AudioDeviceID>.size, device != kAudioObjectUnknown,
              device == CoreAudioDeviceManager.defaultInputDeviceID() else { return false }
        var transport: UInt32 = 0
        address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr,
              size == MemoryLayout<UInt32>.size, transport == kAudioDeviceTransportTypeBuiltIn else { return false }
        return signed(pid, satisfies: "anchor apple and identifier \"com.apple.replayd\"")
    }

    static func isSignedSkydive(pid: pid_t, bundleID: String) -> Bool {
        guard bundleID == SkydiveStateMonitor.realBundleIdentifier ||
              bundleID == SkydiveStateMonitor.realHelperBundleIdentifier else { return false }
        let rule = "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"2DC432GLL2\""
        return signed(pid, satisfies: rule)
    }

    private static func signed(_ pid: pid_t, satisfies rule: String) -> Bool {
        guard pid > 0 else { return false }
        var code: SecCode?
        var requirement: SecRequirement?
        let guest = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, guest, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    static let inputDevices = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyDevices,
        mScope: kAudioObjectPropertyScopeInput,
        mElement: kAudioObjectPropertyElementMain
    )

    static func inspect(
        _ processes: [AudioHardwareProcess],
        targetBundleIDs: Set<String> = [],
        verifySystemInput: ((AudioHardwareProcess, pid_t) -> Bool)? = nil,
        verifySkydive: (pid_t, String) -> Bool = isSignedSkydive
    ) -> Self {
        let ownPID = getpid()
        var result: Self = .idle
        for process in processes {
            do {
                guard try process.isRunningInput else { continue }
                let pid = try process.pid
                guard pid != ownPID else { continue }

                // Some system services report running input with zero input devices.
                // AudioHardwareProcess.devices describes output, so query the input scope.
                let size = try process.propertyDataSize(address: inputDevices)
                guard size > 0 else { continue }
                guard pid > 0 else { return .unavailable }
                guard !targetBundleIDs.isEmpty, let bundleID = try process.bundleID else { return .busy }
                if bundleID == "com.apple.replayd" {
                    guard result == .idle, let verifySystemInput,
                          targetBundleIDs.contains(SkydiveStateMonitor.realBundleIdentifier),
                          size == MemoryLayout<AudioDeviceID>.size, try !process.isRunningOutput,
                          verifySystemInput(process, pid) else { return .busy }
                    result = .systemCaptureBusy
                    continue
                }
                if targetBundleIDs.contains(bundleID) {
                    if verifySystemInput != nil {
                        guard result == .idle, size == MemoryLayout<AudioDeviceID>.size,
                              verifySkydive(pid, bundleID) else { return .busy }
                    }
                    if result == .idle { result = .targetOnly }
                    continue
                }
                return .busy
            } catch {
                // Closing our own live tap can invalidate its running-input
                // property during this scan. Only a positive PID match may
                // exclude that failure. Unidentified clients remain blocking.
                if (try? process.pid) == ownPID { continue }
                // A process may disappear during the scan. The next notification or
                // periodic snapshot retries without treating an error as a free mic.
                result = .unavailable
            }
        }
        return result
    }
}

/// Only live microphone sources participate. Offline files and synthetic streams
/// can run independently of microphone use on the host.
protocol MonitoredMicrophoneSource: AudioSourceProtocol {
    func inputActivity() -> CoreAudioInputActivity
    func inputActivityUpdates(targetBundleIDs: Set<String>) -> AsyncStream<CoreAudioInputActivity>
}

extension CoreAudioMicrophoneSource: MonitoredMicrophoneSource {
    /// An explicitly selected device must never fall back to the system default.
    nonisolated var selectedDeviceID: AudioDeviceID? {
        let system = AudioHardwareSystem.shared
        if let deviceUID { return try? system.device(forUID: deviceUID)?.id }
        return try? system.defaultInputDevice?.id
    }

    nonisolated func inputActivity() -> CoreAudioInputActivity {
        guard selectedDeviceID != nil else { return .unavailable }
        return .current()
    }

    nonisolated func inputActivityUpdates(targetBundleIDs: Set<String>) -> AsyncStream<CoreAudioInputActivity> {
        AsyncStream { continuation in
            let observer = CoreAudioInputObserver(
                source: self,
                targetBundleIDs: targetBundleIDs,
                continuation: continuation
            )
            continuation.onTermination = { _ in observer.stop() }
            observer.start()
        }
    }
}

/// All mutable state and HAL callbacks run on the same private serial queue.
/// The independent observer stays alive while the capture engine is stopped and
/// while ASR or a decision provider is suspended.
private final class CoreAudioInputObserver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.alwaysdive.input-activity")
    private let source: CoreAudioMicrophoneSource
    private var lastDeviceID: AudioDeviceID?
    private let targetBundleIDs: Set<String>
    private let continuation: AsyncStream<CoreAudioInputActivity>.Continuation
    private var watched = Set<AudioObjectID>()
    private var timer: DispatchSourceTimer?
    private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        self?.refresh()
    }

    private let systemProperties = [
        PropertyAddress(kAudioHardwarePropertyProcessObjectList),
        PropertyAddress(kAudioHardwarePropertyDefaultInputDevice),
        PropertyAddress(kAudioHardwarePropertyDevices),
    ]
    private let inputProperties = [
        AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningInput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
        CoreAudioInputActivity.inputDevices,
    ]

    init(
        source: CoreAudioMicrophoneSource,
        targetBundleIDs: Set<String>,
        continuation: AsyncStream<CoreAudioInputActivity>.Continuation
    ) {
        self.source = source
        self.lastDeviceID = source.selectedDeviceID
        self.targetBundleIDs = targetBundleIDs
        self.continuation = continuation
    }

    func start() {
        queue.async { [self] in
            for property in systemProperties {
                changeListener(on: AudioObjectID(kAudioObjectSystemObject), for: property, adding: true)
            }
            // Also recover from missed notifications, transient HAL failures and process churn.
            let timer = DispatchSource.makeTimerSource(queue: queue)
            self.timer = timer
            timer.schedule(deadline: .now(), repeating: .milliseconds(CoreAudioInputActivity.pollIntervalMilliseconds),
                           leeway: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.refresh() }
            timer.resume()
        }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            for property in systemProperties {
                changeListener(on: AudioObjectID(kAudioObjectSystemObject), for: property, adding: false)
            }
            updateWatchedProcesses([])
        }
    }

    private func refresh() {
        guard timer != nil else { return }
        do {
            let processes = try AudioHardwareSystem.shared.processes
            updateWatchedProcesses(Set(processes.map(\.id)))
            // Preserve who was recording at the time of the event. A short third-party
            // session must still invalidate a command even if it has already ended.
            let usage = CoreAudioInputActivity.inspect(
                processes, targetBundleIDs: targetBundleIDs,
                verifySystemInput: CoreAudioInputActivity.verifiedSystemInput
            )
            let selected = source.selectedDeviceID
            let changed = lastDeviceID != nil && selected != lastDeviceID
            lastDeviceID = selected
            // On a default-device switch, invalidate the old tap and reopen it
            // through the same debounced restart used for a microphone conflict.
            if selected == nil || changed {
                continuation.yield(.unavailable)
            } else {
                continuation.yield(usage)
            }
        } catch {
            continuation.yield(.unavailable)
        }
    }

    private func updateWatchedProcesses(_ current: Set<AudioObjectID>) {
        for id in watched.symmetricDifference(current) {
            for property in inputProperties {
                changeListener(on: id, for: property, adding: current.contains(id))
            }
        }
        watched = current
    }

    private func changeListener(on id: AudioObjectID, for property: AudioObjectPropertyAddress, adding: Bool) {
        var address = property
        if adding {
            AudioObjectAddPropertyListenerBlock(id, &address, queue, listener)
        } else {
            AudioObjectRemovePropertyListenerBlock(id, &address, queue, listener)
        }
    }
}
