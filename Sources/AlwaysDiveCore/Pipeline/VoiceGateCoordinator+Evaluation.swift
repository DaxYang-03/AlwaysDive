import Foundation

extension VoiceGateCoordinator {
    /// The legacy monitor argument remains source-compatible. Microphone
    /// activity is observed continuously, independently of the launcher.
    public func evaluateSegment(
        _ segment: SpeechSegment,
        startMonitorOnInject _: Bool = true
    ) async -> PipelineEvent? {
        await evaluateSegment(segment, expectedGeneration: runGeneration)
    }

    func evaluateSegment(_ segment: SpeechSegment, expectedGeneration: UInt64) async -> PipelineEvent? {
        let pipelineStart = ContinuousClock.now
        let now = Date()

        guard !Task.isCancelled, expectedGeneration == runGeneration,
              !isPaused, microphoneHold == nil, status != .injecting, receiptObservation == nil else { return nil }

        if let acceptLiveFramesAfter, segment.endedAt <= acceptLiveFramesAfter { return nil }
        guard await microphoneAllowsProcessing(generation: expectedGeneration) else { return nil }

        // Step 1: Transcribe segment via ASRProvider
        discardUnsentCommand()
        status = .transcribing
        broadcastSnapshot()

        let asrResult: ASRResult
        do {
            asrResult = try await asrProvider.transcribe(segment)
        } catch {
            if Self.isCancellation(error) || Task.isCancelled || expectedGeneration != runGeneration {
                return nil
            }
            let totalMs = elapsedMs(since: pipelineStart)
            let event = PipelineEvent(
                transcript: "",
                asrLatencyMs: totalMs,
                decision: nil,
                injected: false,
                latencyTotalMs: totalMs,
                note: "asr_error: \(error.localizedDescription)"
            )
            recordEvent(event)
            restoreListeningIfActive(generation: expectedGeneration)
            return event
        }

        guard !Task.isCancelled, expectedGeneration == runGeneration else { return nil }

        if asrResult.isEffectivelyEmpty {
            restoreListeningIfActive(generation: expectedGeneration)
            return nil
        }

        // Microphone availability governs recognition. Inspect Skydive only
        // once a decision actually calls for delivery.
        guard await microphoneAllowsProcessing(generation: expectedGeneration) else { return nil }

        // Step 2: Merge any non-expired wait_more prefix and assemble 15 s rolling context
        let rawTranscript = asrResult.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTranscript = contextBuffer.combineWithPending(
            rawTranscript,
            now: now,
            timeoutSeconds: config.decision.waitMoreTimeoutSeconds
        )
        let recent = contextBuffer.recentTexts(
            now: now,
            windowSeconds: config.decision.contextWindowSeconds
        )

        let appName = await foregroundAppProvider()
        guard await microphoneAllowsProcessing(generation: expectedGeneration) else { return nil }

        let context = DecisionContext(
            transcript: effectiveTranscript,
            recentTranscripts: recent,
            foregroundAppName: appName,
            secondsSinceLastTrigger: lastTriggerDate.map { now.timeIntervalSince($0) },
            audioTags: asrResult.audioTags
        )

        // Step 3: Evaluate intent via Jev / Decision gate
        status = .deciding
        broadcastSnapshot()

        let decisionResult: DecisionResult
        do {
            decisionResult = try await decisionProvider.decide(context)
        } catch {
            if Self.isCancellation(error) || Task.isCancelled || expectedGeneration != runGeneration {
                return nil
            }
            let totalMs = elapsedMs(since: pipelineStart)
            let event = PipelineEvent(
                transcript: effectiveTranscript,
                asrLatencyMs: asrResult.latencyMs,
                decision: nil,
                injected: false,
                latencyTotalMs: totalMs,
                note: "decision_error: \(error.localizedDescription)"
            )
            recordEvent(event)
            restoreListeningIfActive(generation: expectedGeneration)
            return event
        }

        guard await microphoneAllowsProcessing(generation: expectedGeneration) else { return nil }

        // Step 4: Route decision outcome
        let event = await routeDecision(
            decisionResult,
            effectiveTranscript: effectiveTranscript,
            asrLatencyMs: asrResult.latencyMs,
            now: now,
            pipelineStart: pipelineStart,
            generation: expectedGeneration
        )
        if expectedGeneration == runGeneration, let interruption = interruptionDuringDelivery {
            interruptionDuringDelivery = nil
            await handleInputActivity(interruption)
        }
        return event
    }

    private func routeDecision(
        _ decisionResult: DecisionResult,
        effectiveTranscript: String,
        asrLatencyMs: Double,
        now: Date,
        pipelineStart: ContinuousClock.Instant,
        generation: UInt64
    ) async -> PipelineEvent? {
        switch decisionResult.route {
        case .ignore:
            clearPendingWaitMore()
            contextBuffer.append(effectiveTranscript, at: now)
            let event = PipelineEvent(
                transcript: effectiveTranscript,
                asrLatencyMs: asrLatencyMs,
                decision: decisionResult,
                injected: false,
                latencyTotalMs: elapsedMs(since: pipelineStart),
                note: "ignored"
            )
            recordEvent(event)
            restoreListeningIfActive(generation: generation)
            return event

        case .waitMore:
            setPendingWaitMore(effectiveTranscript, at: now)
            let event = PipelineEvent(
                transcript: effectiveTranscript,
                asrLatencyMs: asrLatencyMs,
                decision: decisionResult,
                injected: false,
                latencyTotalMs: elapsedMs(since: pipelineStart),
                note: "wait_more"
            )
            recordEvent(event)
            restoreListeningIfActive(generation: generation)
            return event

        case .triggerSkydive:
            clearPendingWaitMore()
            guard decisionResult.triggerProbability >= config.decision.triggerThreshold else {
                contextBuffer.append(effectiveTranscript, at: now)
                let event = PipelineEvent(
                    transcript: effectiveTranscript,
                    asrLatencyMs: asrLatencyMs,
                    decision: decisionResult,
                    injected: false,
                    latencyTotalMs: elapsedMs(since: pipelineStart),
                    note: "below_threshold"
                )
                recordEvent(event)
                restoreListeningIfActive(generation: generation)
                return event
            }

            // A completed command is never a prefix or a hint for the next
            // utterance, even if delivery is refused or cannot be confirmed.
            contextBuffer = TranscriptContextBuffer()
            let preInjectState = await skydiveBridge.detectState()
            guard await microphoneAllowsProcessing(generation: generation),
                  status != .injecting, receiptObservation == nil else { return nil }
            skydiveState = preInjectState

            // Only the bridge can verify that a visible composer is safe to
            // reuse. A busy session blocks delivery without stopping ASR.
            if preInjectState == .working {
                let reason = SkydiveBridgeError.notClosed(current: preInjectState)
                let event = PipelineEvent(
                    transcript: "", asrLatencyMs: asrLatencyMs,
                    latencyTotalMs: elapsedMs(since: pipelineStart),
                    note: "inject_error: \(reason.localizedDescription)"
                )
                recordEvent(event)
                restoreListeningIfActive(generation: generation)
                return event
            }

            status = .injecting
            broadcastSnapshot()

            let command = decisionResult.cleanedCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            let textToInject = command.isEmpty ? effectiveTranscript : command
            let prefersVoice = config.skydive.prefersVoiceWithEditor
            let receipt = activeAudioSource is any MonitoredMicrophoneSource ? SkydiveReceiptObservation() : nil
            receiptObservation = receipt
            defer { if let receipt { finishReceipt(receipt) } }

            do {
                let bridge = skydiveBridge
                let injectionResult = try await SkydiveReceiptObservation.$current.withValue(receipt) {
                    try await bridge.injectCommand(textToInject)
                }
                guard !isPaused else { return nil }
                let interrupted = Task.isCancelled || generation != runGeneration
                if interrupted {
                    guard let receipt, receiptObservation === receipt, microphoneHold != nil,
                          receipt.consume(injectionResult) else { return nil }
                }
                let totalMs = elapsedMs(since: pipelineStart)
                let event = PipelineEvent(
                    transcript: effectiveTranscript,
                    asrLatencyMs: asrLatencyMs,
                    decision: decisionResult,
                    injected: injectionResult.succeeded,
                    injectionResult: injectionResult,
                    latencyTotalMs: totalMs,
                    note: injectionResult.succeeded ? "injected" : (injectionResult.errorMessage ?? "injection_failed")
                )
                if receiptObservation === receipt { recordEvent(event) }
                if interrupted {
                    // A late receipt is history only. Do not re-arm the mic,
                    // restore context or change gate status.
                    broadcastSnapshot()
                    return event
                }

                if injectionResult.succeeded { lastTriggerDate = Date() }
                if let receipt {
                    // A visible composer can start voice without a fresh launch.
                    let openingVoice = prefersVoice && (receipt.didBeginNewLaunch || receipt.didRequestVoice
                        || preInjectState == .closed || preInjectState == .notRunning)
                    let transition = openingVoice && injectionResult.succeeded
                        ? Double(CoreAudioInputActivity.pollIntervalMilliseconds) / 1_000 : 0
                    acceptLiveFramesAfter = Date().addingTimeInterval(transition)
                    inputLevel = 0
                    await vad.reset()
                }
                restoreListeningIfActive(generation: generation)
                return event
            } catch {
                if Self.isCancellation(error) || Task.isCancelled || generation != runGeneration || isPaused {
                    return nil
                }
                // Keep the bridge's explanation but never retain a live
                // command or its decision when submission was blocked.
                let event: PipelineEvent
                if let receipt {
                    let reason = (error as? SkydiveBridgeError)?.errorDescription ?? "无法完成 Skydive 投递"
                    event = receipt.failureEvent(reason)
                    retainUnsentCommand(textToInject, for: event.id, started: pipelineStart, error: error, receipt: receipt)
                } else {
                    event = PipelineEvent(
                        transcript: effectiveTranscript,
                        asrLatencyMs: asrLatencyMs,
                        decision: decisionResult,
                        injected: false,
                        latencyTotalMs: elapsedMs(since: pipelineStart),
                        note: "inject_error: \(error.localizedDescription)"
                    )
                }
                if receiptObservation === receipt { recordEvent(event) }
                restoreListeningIfActive(generation: generation)
                return event
            }
        }
    }

    private func restoreListeningIfActive(generation: UInt64) {
        guard generation == runGeneration, !isPaused else { return }
        if activeAudioSource != nil {
            status = .listening
        } else {
            status = .idle
        }
        broadcastSnapshot()
    }

    private func elapsedMs(since start: ContinuousClock.Instant) -> Double {
        let duration = ContinuousClock.now - start
        let seconds = Double(duration.components.seconds)
        let attoseconds = Double(duration.components.attoseconds) / 1e18
        return (seconds + attoseconds) * 1000.0
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        return false
    }
}
