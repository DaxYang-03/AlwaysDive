import AppKit
import ApplicationServices
import Darwin
import Foundation
import Synchronization

/// Public-API macOS bridge for Skydive and the standalone MockSkydive app.
public final class RealSkydiveBridge: SkydiveBridgeProtocol, Sendable {
    public typealias DeliveryObserver = @Sendable (SkydiveDeliveryStage, SkydiveEditorDiagnostics?) -> Void

    private struct Launcher {
        let pid: pid_t
        let didWake: Bool
        let fromClosed: Bool
        let backdropID: CGWindowID?
        var sawCapture = false
        var activation: SkydiveActivation?
    }

#if DEBUG
    /// A VM without a microphone can make the mock busier, never quieter.
    @TaskLocal static var simulatedTargetInput: (@Sendable () -> Bool)?
    @TaskLocal static var simulatedSystemCapture: (@Sendable () -> Bool)?
#endif

    public let config: SkydiveBridgeConfig
    private let monitor: SkydiveStateMonitor
    private let directOnly: Bool
    private let expectedPID: pid_t?
    private let preferenceObserver: (@Sendable (SkydiveTextPreferenceResult) -> Void)?
    private let observer: DeliveryObserver?
    private let inFlight = Mutex(false)

    /// directOnly disables the global wake shortcut and compatibility typing.
    /// After an AX write, the verified voice composer may still receive one
    /// PID-scoped Return. Launch preferences apply only to new sessions.
    public init(
        config: SkydiveBridgeConfig = SkydiveBridgeConfig(), directOnly: Bool = false, expectedPID: pid_t? = nil,
        preferenceObserver: (@Sendable (SkydiveTextPreferenceResult) -> Void)? = nil,
        observer: DeliveryObserver? = nil
    ) {
        self.config = config
        self.directOnly = directOnly
        self.expectedPID = expectedPID
        self.preferenceObserver = preferenceObserver
        self.observer = observer
        self.monitor = SkydiveStateMonitor(
            targetMode: config.targetMode,
            bundleIdentifier: config.bundleIdentifier, allowIdleVoice: config.prefersVoiceWithEditor
        )
    }

    public func detectState() async -> SkydiveState {
        monitor.detectState()
    }

    public func diagnostics() async -> SkydiveDiagnostics {
        monitor.diagnostics()
    }

    /// Inspect only structural metadata, without opening the panel, requesting
    /// permissions, changing focus, or reading a text area's value or selection.
    public func editorDiagnostics() -> SkydiveEditorDiagnostics {
        guard AXIsProcessTrusted() else {
            var report = SkydiveEditorDiagnostics()
            report.status = .accessibilityDenied
            return report
        }
        guard let pid = monitor.runningPID() else { return SkydiveEditorDiagnostics() }
        return SkydiveAccessibilityHelper.inspectLauncher(
            pid: pid, monitor: monitor, didWake: false, includeMetadata: true, inspectSubmission: true
        ).report
    }

    public func wake() async throws {
        try beginOperation()
        defer { inFlight.withLock { $0 = false } }
        _ = try await prepareLauncher(reuseVisibleEditor: false)
    }

    public func injectCommand(_ text: String) async throws -> SkydiveInjectionResult {
        let start = ContinuousClock.now
        let command = try UTF8CommandSanitizer.completeCommand(text, maxBytes: config.maxUTF8Bytes)
        try beginOperation()
        defer { inFlight.withLock { $0 = false } }

        let scope = SkydiveReceiptObservation.current ?? SkydiveReceiptObservation()
        let (receipt, expanded) = try await SkydiveReceiptObservation.$current.withValue(scope) {
            defer { scope.endVoicePreparation() }
            let activation = config.prefersVoiceWithEditor ? await MainActor.run { SkydiveActivation() } : nil
            var launcher = try await prepareLauncher(reuseVisibleEditor: true)
            launcher.activation = activation
            do {
                let delivery = try await deliver(command, launcher: launcher)
                await activation?.restore(using: monitor)
                return delivery
            } catch {
                await activation?.restore(using: monitor)
                throw error
            }
        }
        observer?(receipt.confirmed ? .confirmed : .unconfirmed, nil)

        let duration = start.duration(to: .now).components
        return SkydiveInjectionResult(
            succeeded: receipt.confirmed,
            latencyMs: Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15,
            switchedFromVoiceMode: expanded,
            verificationPassed: true,
            errorMessage: receipt.confirmed ? nil : "已尝试发送，结果未确认，请检查 Skydive",
            injectedByteCount: command.utf8.count,
            deliveryMethod: receipt.method,
            submissionMethod: receipt.submissionMethod
        )
    }

    public func stopSession() async throws {
        guard AXIsProcessTrusted() else {
            throw SkydiveBridgeError.accessibilityNotGranted
        }
        guard monitor.detectState().isActiveSession else { return }
        try await SkydiveInputSynthesizer.postShortcut(config.stopShortcut)
    }

    private func beginOperation() throws {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else {
            throw SkydiveBridgeError.accessibilityNotGranted
        }
        try inFlight.withLock { busy in
            guard !busy else {
                throw SkydiveBridgeError.injectionFailed("正在向 Skydive 发送上一条指令")
            }
            busy = true
        }
    }

    private func microphoneActivity(afterWake: Bool) -> CoreAudioInputActivity {
        // Only this delivery's short-lived, verified launch can distinguish
        // the target from another recorder. Ordinary capture always yields.
        let preparing = afterWake && SkydiveReceiptObservation.current?.canPrepareVoice == true
        let allowed: Set<String> = preparing && config.targetMode == .real
            ? [config.bundleIdentifier, SkydiveStateMonitor.realHelperBundleIdentifier]
            : []
        let activity = preparing
            ? CoreAudioInputActivity.currentForVoicePreparation(targetBundleIDs: allowed)
            : CoreAudioInputActivity.current()
#if DEBUG
        if config.targetMode == .mock, activity == .idle {
            let target = Self.simulatedTargetInput?() == true
            let system = Self.simulatedSystemCapture?() == true
            if target || system {
                guard preparing, target != system else { return .busy }
                return system ? .systemCaptureBusy : .targetOnly
            }
        }
#endif
        return activity
    }

    private func checkMicrophone(afterWake: Bool) throws {
        try Task.checkCancellation()
        try checkPreparationDeadline()
        try microphoneActivity(afterWake: afterWake).requireAvailableForDelivery()
        try Task.checkCancellation()
    }

    private func checkPreparationDeadline() throws {
        if SkydiveReceiptObservation.current?.preparationExpired == true {
            throw SkydiveBridgeError.injectionFailed("本次语音面板准备已失效，未发送")
        }
    }

    /// A matching bundle identifier alone is not enough to focus a resting
    /// field or change the presentation of our newly opened voice session.
    private func checkTargetIdentity(pid: pid_t) throws {
        let bundle = config.bundleIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            .filter { !$0.isTerminated }.map(\.processIdentifier)
        let valid = config.targetMode == .real
            ? bundle == SkydiveStateMonitor.realBundleIdentifier
                && CoreAudioInputActivity.isSignedSkydive(pid: pid, bundleID: bundle)
            : bundle == SkydiveStateMonitor.mockBundleIdentifier
        guard running == [pid], valid else {
            throw SkydiveBridgeError.injectionFailed("无法确认唯一的 Skydive 进程，未发送")
        }
    }

    private func checkVoiceTarget(_ launcher: Launcher) throws {
        try checkTargetIdentity(pid: launcher.pid)
        guard let scope = SkydiveReceiptObservation.current, scope.canPrepareVoice,
              (launcher.didWake && launcher.fromClosed) || scope.didRequestVoice else {
            throw SkydiveBridgeError.injectionFailed("无法核实本次新开的 Skydive，未发送")
        }
    }

    /// Read-only. Never creates an editor, activates a window or reads its text.
    func dormantBarIfIdle() throws -> SkydiveIdleBar.Surface? {
        guard config.prefersVoiceWithEditor, let pid = monitor.runningPID(),
              expectedPID == nil || expectedPID == pid,
              let url = monitor.installedAppURL(), let bundle = Bundle(url: url),
              bundle.bundleIdentifier == config.bundleIdentifier,
              config.targetMode == .mock || SkydiveTextPreference.knownSchema(bundle) else { return nil }
        try checkTargetIdentity(pid: pid)
        try checkMicrophone(afterWake: false)
        guard !monitor.hasActiveAudio(pid: pid),
              let surface = SkydiveAccessibilityHelper.dormantSurface(
                  pid: pid, visible: monitor.inspectWindows(for: pid)
              ) else { return nil }
        try checkMicrophone(afterWake: false)
        return surface
    }

    /// Standalone verification uses the same signed-target and idle checks as
    /// a real launch. It never opens a window or dispatches an input event.
    func prepareInputPreferenceIfClosed() throws -> SkydiveTextPreferenceResult {
        try beginOperation()
        defer { inFlight.withLock { $0 = false } }
        return try prepareInputPreference(initial: monitor.stateAndPID(), url: monitor.installedAppURL())
    }

    private func prepareInputPreference(
        initial: (state: SkydiveState, pid: pid_t?), url: URL?
    ) throws -> SkydiveTextPreferenceResult {
        if let skip = SkydiveTextPreference.eligibility(config: config, state: initial.state, pid: initial.pid) {
            return skip
        }
        guard expectedPID == nil || expectedPID == initial.pid, let url, let bundle = Bundle(url: url),
              bundle.bundleIdentifier == SkydiveStateMonitor.realBundleIdentifier else { return .unverified }
        try checkMicrophone(afterWake: false)
        if let pid = initial.pid {
            try checkTargetIdentity(pid: pid)
        } else if !SkydiveTextPreference.verifiedColdInstall(url) {
            return .unverified
        }
        return try SkydiveTextPreference.ensure(
            .init(config: config), in: SkydiveTextPreference.Domain(),
            knownSchema: SkydiveTextPreference.knownSchema(bundle)
        ) {
            // Signature checks and preference synchronization can take time.
            // Observe the original, still closed process immediately before writing.
            let latest = monitor.stateAndPID()
            guard latest == initial, monitor.installedAppURL()?.standardizedFileURL == url.standardizedFileURL else {
                throw SkydiveBridgeError.notClosed(current: latest.state)
            }
            try checkMicrophone(afterWake: false)
        }
    }

    private func prepareLauncher(reuseVisibleEditor: Bool) async throws -> Launcher {
        observer?(.preparing, nil)
        let initial = monitor.stateAndPID()
        let originalPID = initial.pid
        let state = initial.state
        if let expectedPID, originalPID != expectedPID {
            throw SkydiveBridgeError.injectionFailed("Skydive 已重新启动，未发送")
        }
        switch state {
        case .notInstalled:
            throw SkydiveBridgeError.notInstalled(bundleIdentifier: config.bundleIdentifier)
        case .working:
            throw SkydiveBridgeError.notClosed(current: state)
        case .visible:
            guard reuseVisibleEditor, let pid = originalPID else {
                throw SkydiveBridgeError.notClosed(current: state)
            }
            try checkMicrophone(afterWake: false)
            return Launcher(pid: pid, didWake: false, fromClosed: false, backdropID: nil)
        case .notRunning:
            guard config.allowReopenFallback else {
                throw SkydiveBridgeError.notRunning(bundleIdentifier: config.bundleIdentifier)
            }
        case .closed:
            break
        }

        try checkMicrophone(afterWake: false)
        var authorizedPID = originalPID
        let url = monitor.installedAppURL()
        let reopenURL = config.allowReopenFallback ? url : nil
        let preference = try prepareInputPreference(initial: (state, originalPID), url: url)
        preferenceObserver?(preference)
        let latest = monitor.stateAndPID()
        guard latest == (state, originalPID) else { throw SkydiveBridgeError.notClosed(current: latest.state) }
        try checkMicrophone(afterWake: false)
        if reuseVisibleEditor, let scope = SkydiveReceiptObservation.current {
            // A cold start can begin capturing before Launch Services returns.
            // The short window only lets us observe it. No AX action is
            // authorized until the returned process has been verified below.
            try Self.beginPreparation(
                scope, initial: (state, originalPID), latest: latest
            )
        }
        // Prefer Launch Services' targeted reopen. A successful request can be
        // asynchronous. Never send a toggle while Skydive is already visible.
        if let url = reopenURL,
           Bundle(url: url)?.bundleIdentifier == config.bundleIdentifier {
            let options = NSWorkspace.OpenConfiguration()
            options.activates = false
            options.promptsUserIfNeeded = false
            if originalPID == nil, monitor.runningPID() != nil {
                throw SkydiveBridgeError.injectionFailed("Skydive 已由其他进程打开，未发送")
            }
            try Task.checkCancellation()
            let requestedAt = Date()
            if let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: options) {
                if originalPID == nil {
                    // Launch Services can return an already-running app. Only
                    // grant wake ownership to a provably new, unique process.
                    let running = NSRunningApplication.runningApplications(withBundleIdentifier: config.bundleIdentifier)
                    guard app.bundleIdentifier == config.bundleIdentifier,
                          app.bundleURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath(),
                          config.targetMode == .mock || CoreAudioInputActivity.isSignedSkydive(
                              pid: app.processIdentifier, bundleID: config.bundleIdentifier
                          ),
                          Self.isFreshLaunch(
                            pid: app.processIdentifier, started: app.launchDate, requested: requestedAt,
                            running: running.filter { !$0.isTerminated }.map(\.processIdentifier)
                          ) else { throw SkydiveBridgeError.injectionFailed("无法核实新启动的 Skydive，未发送") }
                    authorizedPID = app.processIdentifier
                }
                guard app.processIdentifier == authorizedPID else {
                    throw SkydiveBridgeError.injectionFailed("Skydive 已重新启动，未发送")
                }
                if let launcher = try await waitForLauncher(
                    reopenedPID: app.processIdentifier, closedPID: authorizedPID
                ) {
                    return launcher
                }
            }
        }
        let current = monitor.detectState()
        guard current == .closed || current == .notRunning else {
            throw SkydiveBridgeError.notClosed(current: current)
        }
        guard let authorizedPID, monitor.runningPID() == authorizedPID else {
            throw SkydiveBridgeError.injectionFailed("Skydive 已重新启动，未发送")
        }
        try checkMicrophone(afterWake: false)
        if config.targetMode == .mock, config.bundleIdentifier == SkydiveStateMonitor.mockBundleIdentifier,
           let pid = monitor.runningPID() {
            // The mock's dedicated signal avoids accidentally waking real Skydive.
            try Task.checkCancellation()
            guard Darwin.kill(pid, SIGUSR1) == 0 else { throw SkydiveBridgeError.wakeTimedOut }
        } else if !directOnly, !config.prefersVoiceWithEditor, config.targetMode == .real, monitor.isHelperRunning() {
            try await SkydiveInputSynthesizer.postShortcut(config.wakeShortcut)
        } else {
            throw SkydiveBridgeError.wakeTimedOut
        }
        guard let launcher = try await waitForLauncher(reopenedPID: nil, closedPID: authorizedPID) else {
            throw SkydiveBridgeError.wakeTimedOut
        }
        return launcher
    }

    static func isFreshLaunch(pid: pid_t, started: Date?, requested: Date, running: [pid_t]) -> Bool {
        guard let started, started >= requested else { return false }
        return pid > 0 && running == [pid]
    }

    static func beginPreparation(
        _ scope: SkydiveReceiptObservation,
        initial: (state: SkydiveState, pid: pid_t?), latest: (state: SkydiveState, pid: pid_t?)
    ) throws {
        guard initial == latest, (initial.state == .closed && (initial.pid ?? 0) > 0)
                || (initial.state == .notRunning && initial.pid == nil) else {
            throw SkydiveBridgeError.notClosed(current: latest.state)
        }
        guard scope.beginVoicePreparation(), scope.canPrepareVoice else {
            throw SkydiveBridgeError.notClosed(current: latest.state)
        }
    }

    private func waitForLauncher(
        reopenedPID: pid_t?, closedPID: pid_t?
    ) async throws -> Launcher? {
        let start = ContinuousClock.now
        var sawCapture = false
        var wait = SkydiveLauncherWait(
            reopenedPID: reopenedPID, timeoutMs: config.wakeTimeoutMs,
            allowShortcut: !directOnly && !config.prefersVoiceWithEditor, closedPID: closedPID
        )
        while true {
            try Task.checkCancellation()
            let pid = monitor.runningPID()
            var report = SkydiveEditorDiagnostics()
            var windows = SkydiveWindowLayerSnapshot()
            var overlay = SkydiveLauncherOverlay.clear
            if let pid {
                let visible = monitor.inspectWindows(for: pid)
                windows = visible.snapshot
                overlay = SkydiveAccessibilityHelper.inspectOverlay(
                    pid: pid, monitor: monitor, visible: visible, didWake: true,
                    fromClosed: pid == closedPID, report: &report
                )
                switch overlay {
                case .mountingBackdrop: report.status = .mountingBackdrop
                case .blocked: report.status = .workingOverlay
                default: report.status = windows.hasOnscreenLauncherLayer ? .noEditor : .noLauncher
                }
            }
            observer?(.waitingForLauncher, report)
            try checkPreparationDeadline()
            let input = microphoneActivity(afterWake: true)
            let preparing = SkydiveReceiptObservation.current?.canPrepareVoice == true && pid != nil && pid == closedPID
            if preparing && (input == .targetOnly || input == .systemCaptureBusy
                || SkydiveReceiptObservation.current?.sawVoiceCapture == true) {
                sawCapture = true
            }
            switch try wait.step(
                pid: pid, windows: windows, microphone: input,
                elapsed: start.duration(to: .now), overlay: overlay, preparing: preparing,
                capturedBetweenPolls: sawCapture
            ) {
            case .ready(let pid):
                return Launcher(
                    pid: pid, didWake: true, fromClosed: pid == closedPID, backdropID: overlay.backdropID,
                    sawCapture: sawCapture
                )
            case .tryShortcut: return nil
            case .waiting:
                try await Task.sleep(for: .milliseconds(max(10, config.wakePollIntervalMs)))
            }
        }
    }

    /// A verified empty bar may request speech exactly once. The mounted
    /// editor needs no mouse action, shortcut, close or reopen.
    private func startIdleVoice(
        _ command: String, launcher: Launcher, original: SkydiveAccessibilityHelper.Editor? = nil,
        expanded: Bool = false
    ) async throws -> (SkydiveCommandDelivery, Bool) {
        let pid = launcher.pid
        let blocked = SkydiveIdleBar.unavailable
        guard let scope = SkydiveReceiptObservation.current else { throw blocked }
        var pointer: SkydiveIdleBar.Pointer?
        func checkIdle(activated: Bool = false) throws {
            guard monitor.runningPID() == pid, !monitor.hasActiveAudio(pid: pid),
                  (activated ? pointer?.remainedStill : pointer?.unchanged) != false else { throw blocked }
            try checkMicrophone(afterWake: false)
        }
        func inspect() -> SkydiveAccessibilityHelper.LauncherInspection {
            SkydiveAccessibilityHelper.inspectLauncher(
                pid: pid, monitor: monitor, didWake: false, observer: observer, checkingIdleBar: true
            )
        }
        try checkTargetIdentity(pid: pid)
        try checkIdle()
        var panel = inspect()
        if original == nil, panel.report.status == .noEditor, let surface = try dormantBarIfIdle() {
            guard surface.pid == pid, let movement = SkydiveIdleBar.Pointer() else { throw blocked }
            try await Task.sleep(for: .milliseconds(110))
            guard let current = try dormantBarIfIdle(), surface.matches(current) else { throw blocked }
            try await movement.reveal(surface, scope: scope) { try checkIdle() }
            pointer = movement
            let end = ContinuousClock.now.advanced(by: .milliseconds(1_250))
            repeat {
                try checkIdle()
                let visible = monitor.inspectWindows(for: pid)
                guard visible.querySucceeded, visible.working.isEmpty, !visible.snapshot.hasOnscreenAuxiliaryPanel,
                      Set(visible.launcherIDs) == [surface.windowID, surface.auxiliaryID] else {
                    throw SkydiveIdleBar.revealFailed
                }
                panel = inspect()
                if panel.editor != nil { break }
                try await Task.sleep(for: .milliseconds(35))
            } while .now < end
            guard panel.editor?.windowID == surface.windowID else { throw SkydiveIdleBar.revealFailed }
        }
        observer?(.inspectingEditor, panel.report)
        guard panel.reusableText, let editor = panel.editor, panel.startVoice != nil,
              original?.matches(editor) != false, editor.activationFocus != nil else { throw blocked }
        let interaction = SkydiveIdleBar.Interaction()
        try editor.checkIdleBarEmpty()
        try checkIdle()
        try await launcher.activation?.acquire(
            pid: pid, windowID: editor.windowID, interaction: interaction, deadline: scope.preparationDeadline
        )
        // Activation can move first responder from the window to its field.
        // Pin the fresh controls only after proving the very same empty bar.
        let active = inspect()
        guard active.reusableText, let current = active.editor, editor.matches(current),
              let button = active.startVoice, let focus = current.activationFocus else { throw blocked }
        try current.checkIdleBarEmpty()
        try await Task.sleep(for: .milliseconds(110))
        try checkTargetIdentity(pid: pid)
        try current.requestVoice(button, focus: focus, scope: scope) {
            try interaction.check()
            try checkIdle(activated: true)
            try SkydiveActivation.check(pid)
        }
        return try await awaitVoice(
            command, launcher: launcher, original: editor, expanded: expanded, interaction: interaction
        )
    }

    /// A microphone request grants one observation interval. Recover only
    /// before attempting any write, on the same pinned composer window.
    private func awaitVoice(
        _ command: String, launcher: Launcher, original: SkydiveAccessibilityHelper.Editor,
        expanded: Bool, interaction: SkydiveIdleBar.Interaction = .init()
    ) async throws -> (SkydiveCommandDelivery, Bool) {
        let pid = launcher.pid
        guard let scope = SkydiveReceiptObservation.current, let deadline = scope.preparationDeadline,
              original.windowID != nil else { throw SkydiveIdleBar.unavailable }
        if !scope.didRequestVoice, let activation = launcher.activation {
            try checkVoiceTarget(launcher)
            try original.checkVoiceEmpty(requireReadable: false)
            try await activation.acquire(
                pid: pid, windowID: original.windowID, interaction: interaction, deadline: deadline
            )
        }
        var transition = SkydiveVoiceTransition(original: original, expanded: expanded)
        var announcedVoice = false

        func beforeControl() throws {
            try SkydiveActivation.check(pid)
            try checkTargetIdentity(pid: pid)
            guard !monitor.hasActiveOutput(pid: pid) else { throw SkydiveIdleBar.outputActive }
            let input = microphoneActivity(afterWake: true)
            try interaction.check()
            guard scope.canPrepareVoice, !scope.hasAttemptedWrite else { throw SkydiveIdleBar.Wait.preflight }
            try Self.checkNewVoiceInput(input, mode: .speaking, authorized: true)
        }

        while .now < deadline {
            try interaction.check()
            try SkydiveActivation.check(pid)
            guard monitor.runningPID() == pid else { throw SkydiveIdleBar.otherWindow }
            let visible = monitor.inspectWindows(for: pid)
            guard !monitor.hasActiveOutput(pid: pid) else { throw SkydiveIdleBar.outputActive }
            let panel = SkydiveAccessibilityHelper.inspectLauncher(
                pid: pid, monitor: monitor, didWake: launcher.didWake, fromClosed: launcher.fromClosed,
                afterExpansion: transition.didExpand, observer: observer, visibleWindows: visible, joiningVoice: true
            )
            guard scope.preparationDeadline == deadline, !scope.hasAttemptedWrite else { throw CancellationError() }
            var report = panel.report
            do {
                let step = try transition.observe(
                    panel, visible: visible, activity: microphoneActivity(afterWake: true),
                    interaction: interaction, observer: observer
                )
                if case .wait(let issue) = step { transition.interrupted(issue) }
                report.voiceTransitions = transition.transitions
                observer?(.inspectingEditor, report)
                guard .now < deadline else { break }
                switch step {
                case .wait: break
                case .expand(let target):
                    try beforeControl()
                    try target.requestExpansion(pid: pid)
                    transition.attemptedExpansion()
                    observer?(.expanding, report)
                case .focus(let editor):
                    try editor.requestVoiceFocus(beforeAction: beforeControl)
                    transition.attemptedFocus()
                    transition.interrupted(.focus)
                case .send(let editor):
                    if !announcedVoice {
                        observer?(.voiceConnected, report)
                        announcedVoice = true
                    }
                    let receipt = try await deliverToNewVoice(
                        command, launcher: launcher, editor: editor, mode: .speaking,
                        focused: true, interaction: interaction
                    )
                    return (receipt, transition.didExpand)
                }
            } catch let wait as SkydiveIdleBar.Wait where !scope.hasAttemptedWrite {
                transition.interrupted(wait)
                report.voiceTransitions = transition.transitions
                observer?(.inspectingEditor, report)
            } catch let error as SkydiveBridgeError where !scope.hasAttemptedWrite &&
                [.editorChanged, .editorUnreadable, .editorNotWritable, SkydiveIdleBar.focusUnavailable].contains(error) {
                if let editor = panel.editor {
                    try SkydiveVoiceTransition.reject(editor.readRejection, report: report, observer: observer)
                    _ = try editor.voiceFocus()
                    try editor.checkVoiceEmpty(requireReadable: false)
                }
                transition.interrupted(.preflight)
            }
            try await Task.sleep(until: min(.now + .milliseconds(35), deadline), clock: .continuous)
        }
        try interaction.check()
        let failure = transition.timeout
        if failure == SkydiveIdleBar.voiceTimeout, transition.mayRecoverTimeout,
           microphoneActivity(afterWake: false) == .idle {
            scope.finishEmptyConnectionTimeout()
        }
        throw failure
    }

    /// An already visible panel gets only a verified direct write. No wake
    /// ownership, microphone handoff or retry can be obtained from this path.
    private func deliverToVisible(
        _ command: String, pid: pid_t, restingOriginal: SkydiveAccessibilityHelper.Editor? = nil
    ) async throws -> SkydiveCommandDelivery {
        func checkInput() throws {
            guard monitor.runningPID() == pid, !monitor.hasActiveAudio(pid: pid) else {
                throw SkydiveBridgeError.notClosed(current: .working)
            }
            try checkMicrophone(afterWake: false)
        }
        try checkTargetIdentity(pid: pid)
        try checkInput()
        let panel = SkydiveAccessibilityHelper.inspectLauncher(
            pid: pid, monitor: monitor, didWake: false, includeMetadata: true, observer: observer
        )
        observer?(.inspectingEditor, panel.report)
        guard panel.idleClose == nil, let editor = panel.editor, panel.reusableText || panel.plainText else {
            throw SkydiveBridgeError.injectionFailed("无法确认已打开的 Skydive 文字输入框，未发送")
        }
        if let restingOriginal {
            guard panel.reusableText, panel.report.focused == false, restingOriginal.matches(editor) else {
                throw SkydiveBridgeError.editorChanged
            }
        }
        if panel.reusableText {
            try await editor.prepareComposer(mode: .typing, initialFocus: panel.report.focused, checkInput: checkInput)
        }
        return try await SkydiveCommandDelivery.send(
            command, to: editor, directOnly: true, allowFocusedReturn: panel.reusableText,
            observer: observer, beforeAction: checkInput
        )
    }

    private func deliver(_ command: String, launcher: Launcher) async throws -> (SkydiveCommandDelivery, Bool) {
        if !launcher.didWake {
            if config.prefersVoiceWithEditor { return try await startIdleVoice(command, launcher: launcher) }
            return (try await deliverToVisible(command, pid: launcher.pid), false)
        }
        // A small status panel can be visible before the real SwiftUI editor.
        // Wait through one normal wake budget before and after expansion.
        let timeout = Duration.milliseconds(max(300, config.voiceSwitchTimeoutMs, config.wakeTimeoutMs))
        let start = ContinuousClock.now
        var deadline = start.advanced(by: timeout)
        var expansion = SkydiveExpansionGate()
        var lastTarget: SkydiveAccessibilityHelper.ExpansionTarget?
        var expandedTarget: SkydiveAccessibilityHelper.ExpansionTarget?
        var firstWindow: AXUIElement?
        var pinnedBackdrop = launcher.backdropID
        var stableEditor: SkydiveAccessibilityHelper.Editor?
        var stableSince = start
        var sawCapture = launcher.sawCapture
        var mayFocus = launcher.fromClosed
        var failure: SkydiveBridgeError = .textAreaNotFound
        while true {
            try Task.checkCancellation()
            let poll = ContinuousClock.now
            let inspection = SkydiveAccessibilityHelper.inspectLauncher(
                pid: launcher.pid, monitor: monitor, didWake: launcher.didWake,
                fromClosed: launcher.fromClosed, afterExpansion: expansion.requested,
                includeMetadata: observer != nil || mayFocus, observer: observer
            )
            observer?(.inspectingEditor, inspection.report)
            try checkPreparationDeadline()
            let activity = microphoneActivity(afterWake: launcher.didWake)
            if activity == .targetOnly || activity == .systemCaptureBusy
                || SkydiveReceiptObservation.current?.sawVoiceCapture == true {
                guard launcher.fromClosed, SkydiveReceiptObservation.current?.canPrepareVoice == true else {
                    throw SkydiveBridgeError.notClosed(current: .working)
                }
                sawCapture = true
            }
            if activity == .busy || activity == .unavailable { try activity.requireAvailableForDelivery() }
            if inspection.report.focused == true { mayFocus = false }
            if let pinnedBackdrop, inspection.overlay.backdropID != pinnedBackdrop {
                throw SkydiveBridgeError.notClosed(current: .working)
            }
            pinnedBackdrop = inspection.overlay.backdropID
            switch inspection.report.status {
            case .workingOverlay: throw SkydiveBridgeError.notClosed(current: .working)
            case .notRunning: throw SkydiveBridgeError.notRunning(bundleIdentifier: config.bundleIdentifier)
            case .ambiguousEditor: throw SkydiveBridgeError.editorAmbiguous
            case .notWritable: failure = .editorNotWritable
            case .mountingBackdrop: failure = .notClosed(current: .working)
            case .incompleteTree, .editorChanged, .noMatchingWindow: failure = .editorChanged
            default: break
            }
            let sameButton = lastTarget.flatMap { last in
                inspection.expansion.map { last.matches($0) }
            } ?? false
            lastTarget = inspection.expansion
            let budgetExpired = ContinuousClock.now >= deadline
            let mayExpand = expansion.observe(
                inspection.report, sameButton: sameButton, elapsed: start.duration(to: .now),
                ordinaryWaitComplete: budgetExpired
            )
            if config.prefersVoiceWithEditor, launcher.fromClosed, let editor = inspection.editor,
               let mode = inspection.composerMode {
                if let expandedTarget, !expandedTarget.contains(editor) { throw SkydiveIdleBar.voiceChanged }
                if mode == .typing || mode == .muted {
                    return try await startIdleVoice(
                        command, launcher: launcher, original: editor, expanded: expansion.requested
                    )
                }
                return try await awaitVoice(
                    command, launcher: launcher, original: editor, expanded: expansion.requested
                )
            }
            var ready = !config.prefersVoiceWithEditor
            if config.prefersVoiceWithEditor && inspection.report.textAreaCount > 0 {
                failure = SkydiveIdleBar.unavailable
            }
            let voiceMode = inspection.composerMode == .typing ? nil : inspection.composerMode
            if (inspection.reusableText || voiceMode != nil), inspection.report.focused == false,
               let editor = inspection.editor {
                // Only the original window itself may hand focus to the field.
                guard mayFocus, SkydiveFocusedReturn.textFocus(
                    pid: launcher.pid, window: editor.window, editor: editor.element
                ) == .restingWindow else { throw SkydiveBridgeError.editorChanged }
                if let previous = stableEditor, !previous.matches(editor) { throw SkydiveBridgeError.editorChanged }
            }
            if pinnedBackdrop != nil || expansion.requested || inspection.reusableText || voiceMode != nil {
                // A startup animation can temporarily expose duplicate AX
                // windows. Require the same unique, writable editor
                // to survive multiple observations before checking its draft.
                if let previous = stableEditor, let current = inspection.editor, previous.matches(current) {
                    let remaining = Duration.milliseconds(100) - stableSince.duration(to: .now)
                    if remaining > .zero { try await Task.sleep(for: remaining) }
                } else {
                    stableEditor = inspection.editor
                    stableSince = .now
                    ready = false
                }
            }
            // If the app finished connecting in *text* mode, use only
            // ordinary idle checks. An old capture sample grants no rights.
            if sawCapture, inspection.composerMode == .typing,
               activity != .idle || SkydiveReceiptObservation.current?.isVoiceCaptureRecent == true {
                ready = false
                failure = .notClosed(current: .working)
            }
            if ready, let editor = inspection.editor {
                if let expandedTarget, !expandedTarget.contains(editor) {
                    throw SkydiveBridgeError.injectionFailed("展开后输入窗口已变化，未发送")
                }
                if let firstWindow, !CFEqual(firstWindow, editor.window) { throw SkydiveBridgeError.editorChanged }
                firstWindow = editor.window
                if let voiceMode {
                    let receipt = try await deliverToNewVoice(
                        command, launcher: launcher, editor: editor, mode: voiceMode,
                        focused: inspection.report.focused
                    )
                    return (receipt, expansion.requested)
                }
                // Only a recognized, verified voice editor can continue while
                // the freshly opened application is recording.
                guard !inspection.connecting, !sawCapture || inspection.composerMode == .typing else {
                    throw SkydiveBridgeError.injectionFailed("无法确认本次语音输入框，未发送")
                }
                try checkPreparationDeadline()
                SkydiveReceiptObservation.current?.endVoicePreparation()
                if inspection.reusableText {
                    let receipt = try await deliverToVisible(command, pid: launcher.pid, restingOriginal: editor)
                    return (receipt, false)
                }
                do {
                    let receipt = try await SkydiveCommandDelivery.send(
                        command, to: editor, directOnly: directOnly || pinnedBackdrop != nil || expansion.requested,
                        allowFocusedReturn: launcher.didWake && launcher.fromClosed,
                        observer: observer
                    ) {
                        try self.checkMicrophone(afterWake: false)
                    }
                    return (receipt, expansion.requested)
                } catch let error as SkydiveBridgeError where error == .editorChanged || error == .editorUnreadable {
                    // These errors are reserved for pre-write checks. A failed or
                    // unconfirmed write or press is never eligible for rediscovery.
                    failure = error
                    stableEditor = nil
                }
            } else if mayExpand, let target = inspection.expansion {
                guard config.autoSwitchFromVoiceMode else { throw SkydiveBridgeError.expansionDisabled }
                // An ordinary Expand can accompany a mounting editor. Only
                // the complete, stable collapsed voice bar is unambiguous
                // before that budget expires.
                if target.paired { try checkVoiceTarget(launcher) }
                let current = SkydiveAccessibilityHelper.inspectLauncher(
                    pid: launcher.pid, monitor: monitor, didWake: launcher.didWake, fromClosed: launcher.fromClosed
                )
                guard let verified = current.expansion, target.matches(verified),
                      !monitor.hasActiveOutput(pid: launcher.pid) else {
                    // No action was performed. If the editor appeared while
                    // we were rechecking, discover it instead of toggling it.
                    _ = expansion.observe(current.report, sameButton: false, elapsed: start.duration(to: .now))
                    lastTarget = nil
                    if !budgetExpired { continue }
                    throw SkydiveBridgeError.injectionFailed("语音面板已变化，无法安全展开，未发送")
                }
                observer?(.expanding, inspection.report)
                let input = microphoneActivity(afterWake: launcher.didWake)
                if input == .systemCaptureBusy || input == .targetOnly {
                    guard verified.paired, SkydiveReceiptObservation.current?.canPrepareVoice == true else {
                        throw SkydiveBridgeError.notClosed(current: .working)
                    }
                    sawCapture = true
                } else {
                    try input.requireAvailableForDelivery()
                }
                try checkPreparationDeadline()
                try verified.requestExpansion(pid: launcher.pid)
                expandedTarget = verified
                expansion.requested = true
                deadline = ContinuousClock.now.advanced(by: timeout)
                continue
            }
            if budgetExpired { break }
            let delay = Duration.milliseconds(max(10, config.wakePollIntervalMs)) - poll.duration(to: .now)
            if delay > .zero { try await Task.sleep(for: delay) }
        }
        if expansion.requested && !expansion.sawEditor {
            throw SkydiveBridgeError.injectionFailed("已请求展开语音面板，但未出现输入框，未发送")
        }
        if expansion.ambiguous && !expansion.sawEditor { throw SkydiveBridgeError.expansionAmbiguous }
        throw failure
    }

    /// Listening for the next command has already yielded to the microphone.
    /// This one command may finish in its own newly opened, verified editor.
    private func deliverToNewVoice(
        _ command: String, launcher: Launcher, editor: SkydiveAccessibilityHelper.Editor,
        mode: SkydiveFocusedReturn.Mode, focused: Bool?, interaction: SkydiveIdleBar.Interaction? = nil
    ) async throws -> SkydiveCommandDelivery {
        guard mode != .typing, let scope = SkydiveReceiptObservation.current else {
            throw SkydiveBridgeError.notClosed(current: .working)
        }
        try checkVoiceTarget(launcher)
        observer?(.preparingVoice, nil)

        func checkInput() throws {
            try Task.checkCancellation()
            try interaction?.check()
            if launcher.activation != nil { try SkydiveActivation.check(launcher.pid) }
            try checkVoiceTarget(launcher)
            guard !monitor.hasActiveOutput(pid: launcher.pid) else {
                throw SkydiveBridgeError.notClosed(current: .working)
            }
            try Self.checkNewVoiceInput(
                microphoneActivity(afterWake: true), mode: mode, authorized: scope.canPrepareVoice
            )
            try Task.checkCancellation()
        }
        try checkInput()
        try await editor.prepareComposer(mode: mode, initialFocus: focused, checkInput: checkInput)
        if !editor.claimsWriteAtSetter { try scope.authorizeVoiceDelivery() }
        return try await SkydiveCommandDelivery.send(
            command, to: editor, directOnly: true, allowFocusedReturn: true,
            observer: observer, beforeAction: checkInput
        )
    }

    static func checkNewVoiceInput(
        _ input: CoreAudioInputActivity, mode: SkydiveFocusedReturn.Mode, authorized: Bool
    ) throws {
        guard authorized, mode == .speaking || mode == .connecting else { throw SkydiveBridgeError.notClosed(current: .working) }
        // HAL cannot identify a system service's client. Only a single,
        // verified capture in this short-lived voice operation is eligible.
        if input != .systemCaptureBusy { try input.requireAvailableForDelivery() }
    }
}

/// An observed editor vetoes expansion for this wake. After observing two
/// controls, only a newly proven, stable Stop/Expand pair can proceed.
struct SkydiveExpansionGate {
    private var stableSince: Duration?
    private var needsVerifiedPair = false
    private(set) var sawEditor = false
    private(set) var ambiguous = false
    var requested = false

    mutating func observe(
        _ report: SkydiveEditorDiagnostics, sameButton: Bool, elapsed: Duration,
        ordinaryWaitComplete: Bool = true
    ) -> Bool {
        if report.textAreaCount > 0 { sawEditor = true }
        let paired = report.pairedVoiceExpand == true && report.expandButtonCount == 2
        if report.expandButtonCount > 1 {
            needsVerifiedPair = true
            if !paired { ambiguous = true }
        }
        guard !requested, !sawEditor, !needsVerifiedPair || paired, report.status == .noEditor,
              report.hasLauncherLayer, report.launcherWindowsVerified, report.expandButtonCount == 1 || paired,
              (1...2).contains(report.launcherFrameCount), report.matchingWindowCount == report.launcherFrameCount,
              report.workingLayerCount == 0 || (report.workingLayerCount == 1 && report.backdropVerified) else {
            stableSince = nil
            return false
        }
        if !sameButton || stableSince == nil { stableSince = elapsed }
        return (paired || ordinaryWaitComplete) && elapsed - (stableSince ?? elapsed) >= .milliseconds(180)
    }
}

/// A voice-first process can open its mic well before the composer is visible.
/// Once it responds, a delayed hotkey would hide the panel we are waiting for.
struct SkydiveLauncherWait {
    enum Step: Equatable {
        case waiting
        case ready(pid_t)
        case tryShortcut
    }

    let reopenedPID: pid_t?
    let timeoutMs: Int
    var allowShortcut = true
    var closedPID: pid_t?
    private(set) var targetResponded = false
    private var pinnedBackdrop: CGWindowID?

    init(reopenedPID: pid_t?, timeoutMs: Int, allowShortcut: Bool = true, closedPID: pid_t? = nil) {
        self.reopenedPID = reopenedPID
        self.timeoutMs = timeoutMs
        self.allowShortcut = allowShortcut
        self.closedPID = closedPID
    }

    mutating func step(
        pid: pid_t?, windows: SkydiveWindowLayerSnapshot,
        microphone: CoreAudioInputActivity, elapsed: Duration, overlay: SkydiveLauncherOverlay = .clear,
        preparing: Bool = false, capturedBetweenPolls: Bool = false
    ) throws -> Step {
        if capturedBetweenPolls { targetResponded = true }
        if microphone == .systemCaptureBusy && preparing && pid != nil && pid == closedPID {
            targetResponded = true
        } else {
            try microphone.requireAvailableForDelivery()
        }
        if let pid, [reopenedPID, closedPID].compactMap({ $0 }).contains(where: { $0 != pid }) {
            throw SkydiveBridgeError.injectionFailed("Skydive 已重新启动，未发送")
        }
        if let pinnedBackdrop, overlay.backdropID != pinnedBackdrop {
            throw SkydiveBridgeError.notClosed(current: .working)
        }
        if let backdropID = overlay.backdropID {
            guard pid != nil, pid == closedPID, windows.hasOnscreenWorkingLayer else {
                throw SkydiveBridgeError.notClosed(current: .working)
            }
            targetResponded = true
            pinnedBackdrop = backdropID
            if case .mountingBackdrop = overlay {
                guard elapsed < .milliseconds(timeoutMs) else { throw SkydiveBridgeError.notClosed(current: .working) }
                return .waiting
            }
        }
        guard !windows.hasOnscreenWorkingLayer || (
            windows.hasOnscreenLauncherLayer && (overlay == .hiddenVoice || overlay.backdropID != nil)
        ) else {
            throw SkydiveBridgeError.notClosed(current: .working)
        }
        if let pid, windows.hasOnscreenLauncherLayer || windows.hasOnscreenAuxiliaryPanel {
            return .ready(pid)
        }
        if microphone == .targetOnly { targetResponded = true }
        if allowShortcut, reopenedPID != nil, !targetResponded, elapsed >= .milliseconds(max(300, timeoutMs / 3)) {
            return .tryShortcut
        }
        guard elapsed < .milliseconds(timeoutMs) else { throw SkydiveBridgeError.wakeTimedOut }
        return .waiting
    }
}

extension CoreAudioInputActivity {
    func requireAvailableForDelivery() throws {
        switch self {
        case .idle, .targetOnly: return
        case .busy, .systemCaptureBusy: throw SkydiveBridgeError.injectionFailed("其他应用正在使用麦克风，未发送")
        case .unavailable: throw SkydiveBridgeError.injectionFailed("无法确认麦克风是否空闲，未发送")
        }
    }
}
