import AppKit
import Foundation

/// Closure supplying the current frontmost macOS application name for decision context.
public typealias ForegroundAppProvider = @Sendable () async -> String?

/// Central Swift actor orchestrating Audio -> VAD -> ASR -> Context Window -> Decision -> Skydive Injection.
public actor VoiceGateCoordinator {
    var config: AppConfig
    var asrProvider: any ASRProvider
    var decisionProvider: any DecisionProvider
    var skydiveBridge: any SkydiveBridgeProtocol
    let vad: VoiceActivityDetector
    let foregroundAppProvider: ForegroundAppProvider

    var status: GateStatus = .idle
    var inputLevel: Float = 0
    var skydiveState: SkydiveState = .notInstalled
    var recentEvents: [PipelineEvent] = []
    private var unsentCommand: (id: UUID, text: String, expires: ContinuousClock.Instant)?
    private var unsentExpiry: Task<Void, Never>?
    private var lastClear = ContinuousClock.now
    var contextBuffer = TranscriptContextBuffer()
    var lastTriggerDate: Date?
    var lastLevelBroadcastAt: Date = .distantPast
    /// Invalidates every suspended stage when the user stops or another app takes the mic.
    var runGeneration: UInt64 = 0

    var activeAudioSource: (any AudioSourceProtocol)?
    var captureTask: Task<Void, Never>?
    var waitMoreExpiryTask: Task<Void, Never>?
    var isPaused: Bool = false
    var microphoneObserver: Task<Void, Never>?
    var microphoneResumeTask: Task<Void, Never>?
    var microphoneHold: GateStatus?
    /// Drop buffered input from a prior capture or an in-flight command.
    var acceptLiveFramesAfter: Date?
    var interruptionDuringDelivery: CoreAudioInputActivity?
    var receiptObservation: SkydiveReceiptObservation?
    var voicePreparationTimeout: Task<Void, Never>?

    var subscribers: [UUID: AsyncStream<PipelineSnapshot>.Continuation] = [:]

    public init(
        config: AppConfig,
        asrProvider: any ASRProvider,
        decisionProvider: any DecisionProvider,
        skydiveBridge: any SkydiveBridgeProtocol,
        foregroundAppProvider: ForegroundAppProvider? = nil,
        externalVADVerifier: ExternalVADVerifier? = nil
    ) {
        self.config = config
        self.asrProvider = asrProvider
        self.decisionProvider = decisionProvider
        self.skydiveBridge = skydiveBridge
        self.vad = VoiceActivityDetector(
            config: config.vad,
            sampleRate: 16_000,
            externalVerifier: externalVADVerifier
        )
        self.foregroundAppProvider = foregroundAppProvider ?? Self.defaultForegroundAppProvider
    }

    public static let defaultForegroundAppProvider: ForegroundAppProvider = {
        await MainActor.run {
            NSWorkspace.shared.frontmostApplication?.localizedName
        }
    }

    public static func joinUtterances(_ lhs: String, _ rhs: String) -> String {
        TranscriptContextBuffer.joinUtterances(lhs, rhs)
    }

    /// Subscribes to live PipelineSnapshot updates for menu bar UI, Settings, or CLI observation.
    public func snapshots() -> AsyncStream<PipelineSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<PipelineSnapshot>.makeStream(
            bufferingPolicy: .bufferingNewest(16)
        )
        subscribers[id] = continuation
        continuation.yield(makeSnapshot())
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id: id) }
        }
        return stream
    }

    public func currentSnapshot() -> PipelineSnapshot {
        makeSnapshot()
    }

    public func updateConfig(_ newConfig: AppConfig) async {
        if newConfig.skydive.targetMode != .real { discardUnsentCommand() }
        self.config = newConfig
        await vad.updateConfig(newConfig.vad)
        if recentEvents.count > newConfig.maxRecentEvents {
            recentEvents = Array(recentEvents.prefix(newConfig.maxRecentEvents))
        }
        broadcastSnapshot()
    }

    public func replaceProviders(
        asr: any ASRProvider,
        decision: any DecisionProvider,
        skydive: any SkydiveBridgeProtocol
    ) {
        self.asrProvider = asr
        self.decisionProvider = decision
        self.skydiveBridge = skydive
        broadcastSnapshot()
    }

    public func clearEvents() {
        lastClear = .now
        discardUnsentCommand()
        if let receiptObservation { finishReceipt(receiptObservation) }
        recentEvents.removeAll()
        broadcastSnapshot()
    }

    var unsentCommandEventID: UUID? {
        guard let item = unsentCommand, ContinuousClock.now < item.expires, item.id == recentEvents.first?.id else { return nil }
        return item.id
    }

    func discardUnsentCommand() {
        unsentExpiry?.cancel()
        unsentExpiry = nil
        unsentCommand = nil
    }

    func expireUnsentCommand(_ id: UUID, now: ContinuousClock.Instant = .now) {
        guard let item = unsentCommand, item.id == id, now >= item.expires else { return }
        discardUnsentCommand()
        broadcastSnapshot()
    }

    func retainUnsentCommand(
        _ text: String, for id: UUID, started: ContinuousClock.Instant,
        error: Error, receipt: SkydiveReceiptObservation
    ) {
        guard started >= lastClear, receiptObservation === receipt, receipt.failedBeforeWrite,
              !Task.isCancelled, !isPaused, microphoneHold == nil, interruptionDuringDelivery == nil,
              config.skydive.targetMode == .real, let failure = error as? SkydiveBridgeError,
              let mic = activeAudioSource as? any MonitoredMicrophoneSource, mic.inputActivity() == .idle,
              !text.isEmpty else { return }
        switch failure {
        case .notInstalled, .notRunning, .accessibilityNotGranted, .wakeTimedOut,
             .textAreaNotFound, .expansionDisabled, .expansionAmbiguous,
             .injectionFailed("已请求展开语音面板，但未出现输入框，未发送"),
             .editorAmbiguous, .editorChanged, .editorUnreadable, .editorNotWritable: break
        case SkydiveIdleBar.draft, SkydiveIdleBar.unavailable, SkydiveIdleBar.revealFailed,
             SkydiveIdleBar.voicePending, SkydiveIdleBar.voiceTimeout,
             SkydiveIdleBar.voiceChanged, SkydiveIdleBar.focusUnavailable: break
        case .notClosed, .emptyCommand, .injectionFailed: return
        }
        discardUnsentCommand()
        let expires = ContinuousClock.now + .seconds(120)
        unsentCommand = (id, text, expires)
        // Capture only the opaque ID and expiry in the timer, never the command.
        unsentExpiry = Task { [weak self] in
            do { try await Task.sleep(until: expires, clock: .continuous) } catch { return }
            await self?.expireUnsentCommand(id)
        }
    }

    /// One-shot retrieval for an explicit copy action on the matching failure row.
    public func takeUnsentCommand(for id: UUID) -> String? {
        guard unsentCommandEventID == id, !Task.isCancelled, status == .listening,
              !isPaused, microphoneHold == nil, config.skydive.targetMode == .real,
              let mic = activeAudioSource as? any MonitoredMicrophoneSource, mic.inputActivity() == .idle
        else { return nil }
        let text = unsentCommand?.text
        discardUnsentCommand()
        broadcastSnapshot()
        return text
    }

    @discardableResult
    public func refreshSkydiveState() async -> SkydiveState {
        let detected = await skydiveBridge.detectState()
        skydiveState = detected
        broadcastSnapshot()
        return detected
    }

    /// Starts continuous live voice gating from the provided AudioSourceProtocol.
    public func start(audioSource: any AudioSourceProtocol) async throws {
        let generation = runGeneration &+ 1
        await stop()
        guard generation == runGeneration else { return }
        await vad.reset()
        guard generation == runGeneration else { return }
        activeAudioSource = audioSource
        if let microphone = audioSource as? any MonitoredMicrophoneSource {
            observeMicrophone(microphone)
        }
        do {
            try await startCapture(audioSource, generation: generation)
        } catch {
            guard generation == runGeneration else { return }
            await stop()
            throw error
        }
    }

    func startCapture(_ audioSource: any AudioSourceProtocol, generation: UInt64) async throws {
        guard await microphoneAllowsProcessing(generation: generation) else { return }

        let stream: AsyncThrowingStream<AudioFrame, Error>
        do {
            stream = try await audioSource.start()
        } catch {
            // The hardware may have been claimed or removed while opening it.
            // Keep the observer armed in that case, but surface genuine failures.
            guard await microphoneAllowsProcessing(generation: generation) else { return }
            throw error
        }
        // stop() or a microphone interruption already closed the superseded
        // session. A second stop here could tear down a newer capture.
        guard generation == runGeneration else { return }
        guard await microphoneAllowsProcessing(generation: generation) else { return }

        status = .listening
        broadcastSnapshot()

        captureTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await frame in stream {
                    if Task.isCancelled { break }
                    try await self.handleIncomingFrame(frame, generation: generation)
                }
                if !Task.isCancelled {
                    if let trailing = try await self.vad.flush() {
                        _ = await self.evaluateSegment(
                            trailing,
                            expectedGeneration: generation
                        )
                    }
                    await self.finishStreamCleanly(generation: generation)
                }
            } catch is CancellationError {
                await self.finishStreamCleanly(generation: generation)
            } catch {
                await self.handleFatalStreamError(error, generation: generation)
            }
        }
    }

    /// Stops audio capture, background monitors, and returns status to idle.
    public func stop() async {
        runGeneration &+= 1
        captureTask?.cancel()
        captureTask = nil
        stopMicrophoneObserver()
        clearPendingWaitMore()
        contextBuffer = TranscriptContextBuffer()
        let source = activeAudioSource
        activeAudioSource = nil

        isPaused = false
        inputLevel = 0
        status = .idle
        broadcastSnapshot()
        await source?.stop()
    }

    public func pause() async {
        guard status.isRunning else { return }
        discardUnsentCommand()
        discardReceipt()
        isPaused = true
        clearPendingWaitMore()
        contextBuffer = TranscriptContextBuffer()
        inputLevel = 0
        status = .paused
        broadcastSnapshot()
        if microphoneHold == nil, let microphone = activeAudioSource as? any MonitoredMicrophoneSource {
            // Invalidate work already awaiting transcription, a decision, or
            // engine startup. Resume always opens a fresh live stream.
            await holdMicrophone(microphone, reason: .microphoneUnavailable)
        } else {
            await vad.reset()
        }
    }

    public func resume() async {
        guard isPaused else { return }
        isPaused = false
        if let microphoneHold, let microphone = activeAudioSource as? any MonitoredMicrophoneSource {
            status = microphoneHold
            broadcastSnapshot()
            await handleInputActivity(microphone.inputActivity())
            return
        }
        let generation = runGeneration
        guard await microphoneAllowsProcessing(generation: generation) else { return }
        acceptLiveFramesAfter = Date()
        status = .listening
        broadcastSnapshot()
    }

    /// Deterministic end-to-end runner for FileAudioSource fixtures in CLI and automated tests.
    public func runUntilExhausted(audioSource: any AudioSourceProtocol) async throws -> [PipelineEvent] {
        await stop()
        await vad.reset()

        runGeneration &+= 1
        let generation = runGeneration
        activeAudioSource = audioSource
        status = .listening
        broadcastSnapshot()

        var produced: [PipelineEvent] = []
        do {
            let stream = try await audioSource.start()
            for try await frame in stream {
                try Task.checkCancellation()
                let step = try await vad.process(frame)
                inputLevel = step.inputLevel
                if let segment = step.completedSegment {
                    if let event = await evaluateSegment(
                        segment,
                        expectedGeneration: generation
                    ) {
                        produced.append(event)
                    }
                }
            }

            if let trailing = try await vad.flush() {
                if let event = await evaluateSegment(
                    trailing,
                    expectedGeneration: generation
                ) {
                    produced.append(event)
                }
            }

            await cleanupBatchRun(audioSource: audioSource)
            return produced
        } catch {
            await cleanupBatchRun(audioSource: audioSource)
            throw error
        }
    }

    /// Evaluates a single transcript directly against the configured DecisionProvider without waking Skydive.
    public func dryRunDecision(
        transcript: String,
        foregroundAppName: String? = nil
    ) async throws -> DecisionResult {
        let now = Date()
        let recent = contextBuffer.recentTexts(now: now, windowSeconds: config.decision.contextWindowSeconds)
        let appName: String?
        if let foregroundAppName {
            appName = foregroundAppName
        } else {
            appName = await foregroundAppProvider()
        }
        let context = DecisionContext(
            transcript: transcript,
            recentTranscripts: recent,
            foregroundAppName: appName,
            secondsSinceLastTrigger: lastTriggerDate.map { now.timeIntervalSince($0) }
        )
        return try await decisionProvider.decide(context)
    }

    // MARK: - Internal Pipeline Helpers

    private func cleanupBatchRun(audioSource: any AudioSourceProtocol) async {
        await audioSource.stop()
        if activeAudioSource != nil {
            activeAudioSource = nil
        }
        inputLevel = 0
        status = .idle
        broadcastSnapshot()
    }

    private func handleIncomingFrame(_ frame: AudioFrame, generation: UInt64) async throws {
        guard generation == runGeneration, !isPaused else { return }

        let now = Date()
        if shouldDropLiveFrame(capturedAt: frame.capturedAt ?? now, now: now) {
            return
        }

        let step = try await vad.process(frame)
        guard generation == runGeneration, !isPaused else { return }
        inputLevel = step.inputLevel

        if step.isSpeechActive && status == .listening {
            discardUnsentCommand()
            status = .speechDetected
            broadcastSnapshot()
        } else if !step.isSpeechActive && status == .speechDetected && step.completedSegment == nil {
            status = .listening
            broadcastSnapshot()
        } else if now.timeIntervalSince(lastLevelBroadcastAt) >= 0.05 {
            lastLevelBroadcastAt = now
            broadcastSnapshot()
        }

        if let segment = step.completedSegment {
            _ = await evaluateSegment(
                segment,
                expectedGeneration: generation
            )
        }
    }

    private func finishStreamCleanly(generation: UInt64) {
        guard generation == runGeneration else { return }
        stopMicrophoneObserver()
        captureTask = nil
        inputLevel = 0
        if status.isRunning {
            status = .idle
        }
        broadcastSnapshot()
    }

    func handleFatalStreamError(_ error: Error, generation: UInt64) {
        guard generation == runGeneration else { return }
        stopMicrophoneObserver()
        captureTask = nil
        inputLevel = 0
        status = .error(error.localizedDescription)
        broadcastSnapshot()
    }
}
