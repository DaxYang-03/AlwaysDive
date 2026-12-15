import Foundation

extension VoiceGateCoordinator {
    /// A visible launcher is safe for listening. Only reject stale input or
    /// audio queued before the current live capture became eligible.
    func shouldDropLiveFrame(capturedAt: Date, now: Date) -> Bool {
        if let acceptLiveFramesAfter, capturedAt <= acceptLiveFramesAfter { return true }
        return now.timeIntervalSince(capturedAt) > 1.5
    }

    func setPendingWaitMore(_ text: String, at timestamp: Date) {
        contextBuffer.setPending(text, at: timestamp)
        waitMoreExpiryTask?.cancel()
        let timeoutSeconds = max(0.2, config.decision.waitMoreTimeoutSeconds)
        waitMoreExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.expirePendingWaitMoreIfMatching(timestamp: timestamp)
        }
    }

    private func expirePendingWaitMoreIfMatching(timestamp: Date) {
        if contextBuffer.expirePendingIfMatching(timestamp: timestamp) {
            broadcastSnapshot()
        }
    }

    func clearPendingWaitMore() {
        waitMoreExpiryTask?.cancel()
        waitMoreExpiryTask = nil
        contextBuffer.clearPending()
    }

    func recordEvent(_ event: PipelineEvent) {
        recentEvents.insert(event, at: 0)
        if recentEvents.count > config.maxRecentEvents {
            recentEvents = Array(recentEvents.prefix(config.maxRecentEvents))
        }
    }

    func removeSubscriber(id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    func broadcastSnapshot() {
        let snapshot = makeSnapshot()
        for continuation in subscribers.values {
            continuation.yield(snapshot)
        }
    }

    func makeSnapshot() -> PipelineSnapshot {
        let asrLabel = PresetCatalog.asrPreset(id: config.asr.presetID)?.displayName
            ?? config.asr.modelID
        let decisionLabel = PresetCatalog.decisionPreset(id: config.decision.presetID)?.displayName
            ?? config.decision.modelID
        return PipelineSnapshot(
            status: status,
            inputLevel: inputLevel,
            skydiveState: skydiveState,
            lastEvent: recentEvents.first,
            recentEvents: recentEvents,
            unsentCommandEventID: unsentCommandEventID,
            activeASRLabel: asrLabel,
            activeDecisionLabel: decisionLabel,
            pendingWaitMoreTranscript: contextBuffer.pendingText,
            updatedAt: Date()
        )
    }
}
