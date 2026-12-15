import AppKit
import ApplicationServices
import AVFoundation
import CoreAudio
import CoreGraphics
import Foundation

/// Zero-privilege multi-signal monitor for both real Skydive (`com.openai.sky.dive`)
/// and the standalone test simulator (`com.alwaysdive.mockskydive`).
public struct SkydiveStateMonitor: Sendable {
    public static let realBundleIdentifier = "com.openai.sky.dive"
    public static let realHelperBundleIdentifier = "com.openai.sky.dive.agent"
    public static let mockBundleIdentifier = "com.alwaysdive.mockskydive"

    public let targetMode: SkydiveTargetMode
    public let bundleIdentifier: String

    let allowIdleVoice: Bool

    public init(targetMode: SkydiveTargetMode = .real, bundleIdentifier: String? = nil, allowIdleVoice: Bool = false) {
        self.allowIdleVoice = allowIdleVoice
        self.targetMode = targetMode
        self.bundleIdentifier = bundleIdentifier ?? targetMode.defaultBundleIdentifier
    }

    public func detectState() -> SkydiveState {
        stateAndPID().state
    }

    func stateAndPID() -> (state: SkydiveState, pid: pid_t?) {
        let collected = collectObservation()
        return (collected.state, collected.observation.runningPID)
    }

    public func diagnostics() -> SkydiveDiagnostics {
        let collected = collectObservation()
        let state = collected.state
        let defaultsInfo = readSkydiveUserDefaults()

        return SkydiveDiagnostics(
            isInstalled: collected.observation.isInstalled,
            appPath: collected.appPath,
            pid: collected.observation.runningPID,
            launcherInputSetting: defaultsInfo.launcherInput,
            opensWithVoiceSetting: defaultsInfo.opensWithVoice,
            onboardingStep: defaultsInfo.onboardingStep,
            accessibilityGranted: AXIsProcessTrusted(),
            microphoneGranted: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            coreAudioInputActive: collected.observation.audio.isRunningInput || collected.observation.helperAudioActive,
            coreAudioOutputActive: collected.observation.audio.isRunningOutput,
            bundleIdentifier: bundleIdentifier,
            state: state
        )
    }

    public func runningPID() -> Int32? {
        locateRunningApplication()?.processIdentifier
    }

    public func isHelperRunning() -> Bool {
        guard targetMode == .real else { return false }
        return locateHelperPID() != nil
    }

    public func installedAppURL() -> URL? {
        if let running = locateRunningApplication()?.bundleURL {
            return running
        }
        if let appPath = resolveInstalledAppPath() {
            return URL(fileURLWithPath: appPath)
        }
        return nil
    }

    public func hasOnscreenLauncherWindow(pid: Int32) -> Bool {
        let snapshot = inspectWindows(for: pid).snapshot
        return snapshot.hasOnscreenLauncherLayer || snapshot.hasOnscreenAuxiliaryPanel
    }

    func hasActiveOutput(pid: pid_t) -> Bool {
        inspectCoreAudioActivity(targetPID: pid, targetBundleID: bundleIdentifier, helperPID: nil).main.isRunningOutput
    }

    func hasActiveAudio(pid: pid_t) -> Bool {
        let audio = inspectCoreAudioActivity(
            targetPID: pid, targetBundleID: bundleIdentifier,
            helperPID: targetMode == .real ? locateHelperPID() : nil
        )
        return audio.main.isRunningInput || audio.main.isRunningOutput || audio.helperActive
    }

    // MARK: - Private Signal Collectors

    private struct CollectedObservation {
        let appPath: String?
        let observation: SkydiveSignalObservation
        let verifiedTextPanel: Bool
        let windowQuerySucceeded: Bool

        var state: SkydiveState {
            // Missing WindowServer data is not evidence that an existing
            // instance has closed. Never reopen it on this observation.
            guard windowQuerySucceeded else { return .working }
            return verifiedTextPanel ? .visible : SkydiveStateFusion.resolve(observation)
        }
    }

    private func collectObservation() -> CollectedObservation {
        let appPath = resolveInstalledAppPath()
        let runningApp = locateRunningApplication()
        let pid = runningApp?.processIdentifier
        let effectivePath = appPath ?? runningApp?.bundleURL?.path ?? runningApp?.executableURL?.path
        let isInstalled = (effectivePath != nil)

        let windows: SkydiveWindowLayerSnapshot
        let audio: SkydiveAudioActivity
        let helperAudioActive: Bool
        let hasVoiceActiveAXElement: Bool
        var verifiedTextPanel = false
        var windowQuerySucceeded = true

        if let pid {
            let visible = inspectWindows(for: pid)
            windowQuerySucceeded = visible.querySucceeded
            windows = visible.snapshot
            let helperPID = (targetMode == .real) ? locateHelperPID() : nil
            let audioScan = inspectCoreAudioActivity(
                targetPID: pid,
                targetBundleID: bundleIdentifier,
                helperPID: helperPID
            )
            audio = audioScan.main
            helperAudioActive = audioScan.helperActive

            // "Speak" is an invitation, not proof the microphone is in use.
            // Only a plausible, silent text panel merits a structural check.
            // This never reads the field contents or changes the AX focus.
            if !audio.isRunningInput, !audio.isRunningOutput, !helperAudioActive,
               windows.hasOnscreenLauncherLayer, !windows.hasOnscreenAuxiliaryPanel,
               visible.working.isEmpty || (visible.working.count == 1 && visible.working.first?.layer == 102),
               AXIsProcessTrusted() {
                let panel = SkydiveAccessibilityHelper.inspectLauncher(
                    pid: pid, monitor: self, didWake: false, visibleWindows: visible
                )
                verifiedTextPanel = panel.reusableText
                hasVoiceActiveAXElement = panel.hasSessionIndicator && !verifiedTextPanel
            } else if windows.hasAnyActiveUIWindow, !windows.hasOnscreenWorkingLayer,
                      !audio.isRunningInput, !audio.isRunningOutput, !helperAudioActive, AXIsProcessTrusted() {
                hasVoiceActiveAXElement = SkydiveAccessibilityHelper.hasVoiceActiveIndicator(pid: pid)
            } else {
                hasVoiceActiveAXElement = false
            }
        } else {
            windows = SkydiveWindowLayerSnapshot()
            audio = SkydiveAudioActivity()
            helperAudioActive = false
            hasVoiceActiveAXElement = false
        }

        return CollectedObservation(
            appPath: effectivePath,
            observation: SkydiveSignalObservation(
                isInstalled: isInstalled,
                runningPID: pid,
                windows: windows,
                audio: audio,
                helperAudioActive: helperAudioActive,
                hasVoiceActiveAXElement: hasVoiceActiveAXElement
            ),
            verifiedTextPanel: verifiedTextPanel,
            windowQuerySucceeded: windowQuerySucceeded
        )
    }

    private func resolveInstalledAppPath() -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path

        let candidates: [String]
        if targetMode == .real {
            candidates = [
                "\(home)/.codex/skydive/Skydive.app",
                "/Applications/ChatGPT.app/Contents/Resources/Skydive.app",
            ]
        } else {
            let cwd = fm.currentDirectoryPath
            candidates = [
                "\(cwd)/dist/MockSkydive.app",
                "\(home)/Applications/MockSkydive.app",
                "/Applications/MockSkydive.app",
            ]
        }

        for path in candidates where fm.fileExists(atPath: path) {
            return path
        }

        if let registeredURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: bundleIdentifier
        ) {
            return registeredURL.path
        }
        return nil
    }

    private func locateRunningApplication() -> NSRunningApplication? {
        if let byBundle = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .first(where: { !$0.isTerminated })
        {
            return byBundle
        }

        // Allow matching an unbundled `swift build` MockSkydiveApp executable during local/VM testing.
        if targetMode == .mock {
            return NSWorkspace.shared.runningApplications.first { app in
                guard !app.isTerminated else { return false }
                let execName = app.executableURL?.lastPathComponent
                return execName == "MockSkydiveApp"
            }
        }
        return nil
    }

    private func locateHelperPID() -> Int32? {
        NSRunningApplication
            .runningApplications(withBundleIdentifier: Self.realHelperBundleIdentifier)
            .first(where: { !$0.isTerminated })?
            .processIdentifier
    }

    struct WorkingWindow {
        let id: CGWindowID
        let layer: Int
        let frame: CGRect
    }

    struct VisibleWindows {
        let snapshot: SkydiveWindowLayerSnapshot
        let launcherFrames: [CGRect]
        let working: [WorkingWindow]
        var launcherIDs: [CGWindowID] = []
        var querySucceeded = true

        var confirmedEmpty: Bool {
            querySucceeded && !snapshot.hasAnyActiveUIWindow && launcherFrames.isEmpty && working.isEmpty
        }

        /// AX and CG can report different frames during a resize. Bind to
        /// a single unambiguous CG window while their frames still agree.
        func launcherID(matching frame: CGRect) -> CGWindowID? {
            guard launcherIDs.count == launcherFrames.count else { return nil }
            let indices = launcherFrames.indices.filter {
                SkydiveAccessibilityHelper.matchesLauncherFrame(frame, candidates: [launcherFrames[$0]])
            }
            guard indices.count == 1, let index = indices.first, launcherIDs[index] != kCGNullWindowID else { return nil }
            return launcherIDs[index]
        }
    }

    /// Window bounds use the same coordinate system as AXPosition and AXSize.
    func inspectWindows(for pid: Int32) -> VisibleWindows {
        guard let windowInfoList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID)
            as? [[String: Any]]
        else {
            return VisibleWindows(snapshot: .init(), launcherFrames: [], working: [], querySucceeded: false)
        }

        var launcherFrames: [CGRect] = []
        var launcherIDs: [CGWindowID] = []
        var auxiliaryFrames: [CGRect] = []
        var working: [WorkingWindow] = []

        for info in windowInfoList {
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  ownerPID == pid
            else {
                continue
            }

            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            guard isOnscreen else { continue }

            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            var bounds = CGRect.zero
            if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary {
                _ = CGRectMakeWithDictionaryRepresentation(boundsDict, &bounds)
            }

            let classified = SkydiveStateFusion.classifyOnscreenWindow(
                layer: layer,
                alpha: alpha,
                bounds: bounds
            )
            let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? kCGNullWindowID
            if classified.isLauncher {
                launcherFrames.append(bounds)
                launcherIDs.append(id)
            }
            if classified.isWorking {
                working.append(WorkingWindow(id: id, layer: layer, frame: bounds))
            }
            if classified.isAuxiliary { auxiliaryFrames.append(bounds) }
        }

        let snapshot = SkydiveWindowLayerSnapshot(
            hasOnscreenLauncherLayer: !launcherFrames.isEmpty,
            hasOnscreenWorkingLayer: !working.isEmpty,
            hasOnscreenAuxiliaryPanel: !auxiliaryFrames.isEmpty
        )
        return VisibleWindows(
            snapshot: snapshot, launcherFrames: launcherFrames.isEmpty ? auxiliaryFrames : launcherFrames,
            working: working, launcherIDs: launcherIDs
        )
    }

    private func inspectCoreAudioActivity(
        targetPID: Int32,
        targetBundleID: String,
        helperPID: Int32?
    ) -> (main: SkydiveAudioActivity, helperActive: Bool) {
        var listAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddress,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return (SkydiveAudioActivity(), false)
        }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var processObjects = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddress,
            0,
            nil,
            &dataSize,
            &processObjects
        ) == noErr else {
            return (SkydiveAudioActivity(), false)
        }

        var runningInput = false
        var runningOutput = false
        var helperActive = false

        for objectID in processObjects {
            let pid = readAudioProcessPID(objectID: objectID)
            let objectBundleID = readAudioProcessBundleID(objectID: objectID)
            let isMainTarget = (pid == targetPID) || (objectBundleID == targetBundleID)
            let isHelperTarget = (helperPID != nil && pid == helperPID)
                || (targetMode == .real && objectBundleID == Self.realHelperBundleIdentifier)

            guard isMainTarget || isHelperTarget else { continue }

            let inputRunning = readAudioProcessFlag(
                objectID: objectID,
                selector: kAudioProcessPropertyIsRunningInput
            )
            let outputRunning = readAudioProcessFlag(
                objectID: objectID,
                selector: kAudioProcessPropertyIsRunningOutput
            )

            if isMainTarget {
                if inputRunning { runningInput = true }
                if outputRunning { runningOutput = true }
            }
            if isHelperTarget && (inputRunning || outputRunning) {
                helperActive = true
            }
        }

        return (
            SkydiveAudioActivity(isRunningInput: runningInput, isRunningOutput: runningOutput),
            helperActive
        )
    }

    private func readAudioProcessPID(objectID: AudioObjectID) -> pid_t? {
        var pid: pid_t = 0
        var pidSize = UInt32(MemoryLayout<pid_t>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &pidSize, &pid)
        return status == noErr ? pid : nil
    }

    private func readAudioProcessFlag(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector
    ) -> Bool {
        var flag: UInt32 = 0
        var flagSize = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &flagSize, &flag)
        return status == noErr && flag != 0
    }

    private func readAudioProcessBundleID(objectID: AudioObjectID) -> String? {
        var bundleRef: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = withUnsafeMutablePointer(to: &bundleRef) { ptr in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfString = bundleRef?.takeRetainedValue() else {
            return nil
        }
        return cfString as String
    }

    private struct DefaultsInfo {
        let launcherInput: String?
        let opensWithVoice: Bool?
        let onboardingStep: String?
    }

    var prefersVoiceInput: Bool {
        let settings = readSkydiveUserDefaults()
        return SkydiveDiagnostics.prefersVoice(settings.launcherInput, legacy: settings.opensWithVoice)
    }

    private func readSkydiveUserDefaults() -> DefaultsInfo {
        guard targetMode == .real,
              let suite = UserDefaults(suiteName: Self.realBundleIdentifier)
        else {
            return DefaultsInfo(launcherInput: nil, opensWithVoice: nil, onboardingStep: nil)
        }

        let launcherInput = suite.string(forKey: "skydive.launcherInput")
        let opensWithVoice: Bool? = suite.object(forKey: "skydive.opensWithVoice") != nil
            ? suite.bool(forKey: "skydive.opensWithVoice")
            : nil
        let onboardingStep = suite.string(forKey: "skydive.onboardingStep")

        return DefaultsInfo(
            launcherInput: launcherInput,
            opensWithVoice: opensWithVoice,
            onboardingStep: onboardingStep
        )
    }
}
