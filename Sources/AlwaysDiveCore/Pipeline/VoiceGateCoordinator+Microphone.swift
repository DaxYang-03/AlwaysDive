import Foundation

extension VoiceGateCoordinator {
    func discardReceipt() {
        voicePreparationTimeout?.cancel()
        voicePreparationTimeout = nil
        receiptObservation?.invalidate()
        receiptObservation = nil
    }

    func finishReceipt(_ receipt: SkydiveReceiptObservation) {
        guard receiptObservation === receipt else { return }
        discardReceipt()
        if microphoneHold != nil, let source = activeAudioSource as? any MonitoredMicrophoneSource,
           source.inputActivity() == .idle { scheduleMicrophoneResume() }
    }

    /// A recorder can hold the same device indefinitely without another
    /// notification. Expire only this still-pending preparation in that case.
    private func watchVoicePreparation() {
        guard let receipt = receiptObservation, let deadline = receipt.preparationDeadline else { return }
        voicePreparationTimeout = Task { [weak self, weak receipt] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let receipt else { return }
            await self?.expireVoicePreparation(receipt)
        }
    }

    private func expireVoicePreparation(_ receipt: SkydiveReceiptObservation) async {
        guard !Task.isCancelled, receiptObservation === receipt,
              let deadline = receipt.preparationDeadline, ContinuousClock.now >= deadline,
              status == .injecting, microphoneHold == nil,
              let source = activeAudioSource as? any MonitoredMicrophoneSource else { return }
        await holdMicrophone(source, reason: .microphoneBusy)
    }

    func observeMicrophone(_ source: any MonitoredMicrophoneSource) {
        var targets: Set<String> = [config.skydive.bundleIdentifier]
        if config.skydive.targetMode == .real { targets.insert(SkydiveStateMonitor.realHelperBundleIdentifier) }
        let updates = source.inputActivityUpdates(targetBundleIDs: targets)
        microphoneObserver = Task { [weak self] in
            for await activity in updates {
                guard !Task.isCancelled, let self else { break }
                await self.handleInputActivity(activity)
            }
        }
    }

    func stopMicrophoneObserver() {
        discardUnsentCommand()
        discardReceipt()
        microphoneObserver?.cancel()
        microphoneObserver = nil
        microphoneResumeTask?.cancel()
        microphoneResumeTask = nil
        microphoneHold = nil
        acceptLiveFramesAfter = nil
        interruptionDuringDelivery = nil
    }

    /// Re-read the HAL at irreversible boundaries, independently of the change
    /// notifications. The live audio callback never performs these queries.
    func microphoneAllowsProcessing(generation: UInt64) async -> Bool {
        guard !Task.isCancelled, generation == runGeneration, !isPaused, microphoneHold == nil else {
            return false
        }
        guard let source = activeAudioSource as? any MonitoredMicrophoneSource else { return true }
        let activity = source.inputActivity()
        guard activity != .idle else { return true }
        await handleInputActivity(activity)
        return false
    }

    func handleInputActivity(_ activity: CoreAudioInputActivity) async {
        guard !Task.isCancelled, let source = activeAudioSource as? any MonitoredMicrophoneSource else {
            return
        }
        if activity == .idle {
            scheduleMicrophoneResume()
            return
        }

        microphoneResumeTask?.cancel()
        microphoneResumeTask = nil
        if status == .injecting, !isPaused, activity == .targetOnly || activity == .systemCaptureBusy,
           receiptObservation?.observeVoiceCapture() == true {
            // Stop listening immediately. Only this already classified
            // command may continue in its verified new voice panel.
            if interruptionDuringDelivery == nil {
                interruptionDuringDelivery = activity
                watchVoicePreparation()
                inputLevel = 0
                clearPendingWaitMore()
                contextBuffer = TranscriptContextBuffer()
                let generation = runGeneration
                await source.stop()
                guard generation == runGeneration else { return }
                await vad.reset()
            }
            return
        }

        let reason: GateStatus = activity == .unavailable ? .microphoneUnavailable : .microphoneBusy
        await holdMicrophone(source, reason: reason)
    }

    func holdMicrophone(_ source: any MonitoredMicrophoneSource, reason: GateStatus) async {
        discardUnsentCommand()
        let alreadyHeld = microphoneHold != nil
        interruptionDuringDelivery = nil
        microphoneHold = reason
        inputLevel = 0
        if !alreadyHeld {
            // Never relax capture cancellation. Only an action already
            // requested in this delivery may still produce a receipt.
            if let receipt = receiptObservation, let stage = receipt.interrupt(), !isPaused, status == .injecting {
                let cause = reason == .microphoneUnavailable ? "无法确认麦克风状态" : "麦克风被占用"
                let message: String
                switch stage {
                case .preparationTimeout: message = "语音面板准备超时，未发送"
                case .beforeSubmission: message = "\(cause)，未发送"
                case .afterWrite: message = "已写入，\(cause)，未发送"
                }
                recordEvent(receipt.failureEvent(message))
            }
            runGeneration &+= 1
            captureTask?.cancel()
            captureTask = nil
            clearPendingWaitMore()
            contextBuffer = TranscriptContextBuffer()
        }
        if !isPaused, status != reason {
            status = reason
            broadcastSnapshot()
        }
        guard !alreadyHeld else { return }
        let generation = runGeneration
        await vad.reset()
        guard generation == runGeneration else { return }
        await source.stop()
        // A short interruption may already have ended while the bridge was busy.
        if generation == runGeneration, source.inputActivity() == .idle {
            scheduleMicrophoneResume()
        }
    }

    private func scheduleMicrophoneResume() {
        guard microphoneHold != nil, !isPaused, microphoneResumeTask == nil,
              receiptObservation?.observing != true else { return }
        let generation = runGeneration
        microphoneResumeTask = Task { [weak self] in
            // Ignore brief release/reacquire gaps when a dictation app changes devices.
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            await self?.resumeMicrophone(generation: generation)
        }
    }

    private func resumeMicrophone(generation: UInt64) async {
        guard !Task.isCancelled, generation == runGeneration,
              let source = activeAudioSource as? any MonitoredMicrophoneSource else { return }
        microphoneResumeTask = nil
        guard !isPaused, microphoneHold != nil else { return }
        discardReceipt()
        microphoneHold = nil
        acceptLiveFramesAfter = Date()
        do {
            try await startCapture(source, generation: generation)
        } catch {
            handleFatalStreamError(error, generation: generation)
        }
    }
}
