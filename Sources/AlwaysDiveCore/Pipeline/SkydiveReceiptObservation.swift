import Foundation
import Synchronization

/// Tracks one live delivery across the coordinator and the bridge. This scope
/// never holds an editor, command or action to retry.
final class SkydiveReceiptObservation: Sendable {
    @TaskLocal static var current: SkydiveReceiptObservation?

    private struct Action {
        let submission: SkydiveSubmissionMethod
        let method: SkydiveDeliveryMethod
        let byteCount: Int
    }

    private enum Phase {
        case pending, revealing, preparing(ContinuousClock.Instant, lastCapture: ContinuousClock.Instant?)
        case voiceDelivery(ContinuousClock.Instant, written: Bool), connectionTimedOut
        case ready, written, dispatching(interrupted: Bool), submitted(Action), interrupted(Action), invalid
    }

    enum Interruption: Equatable { case beforeSubmission, afterWrite, preparationTimeout }

    private let started = ContinuousClock.now
    private let phase = Mutex(Phase.pending)
    private let milestones = Mutex((attemptedWrite: false, beganNewLaunch: false, requestedVoice: false))

    var hasAttemptedWrite: Bool { milestones.withLock { $0.attemptedWrite } }

    // Even a timed-out AX write may have reached the target. Claim the only
    // attempt under the same lock as interruption and never clear it.
    @discardableResult
    func beginWriteAttempt() -> Bool {
        phase.withLock { state in
            guard !Task.isCancelled else { return false }
            switch state {
            case .pending, .ready: break
            case .voiceDelivery(let deadline, false) where ContinuousClock.now < deadline: break
            default: return false
            }
            return milestones.withLock {
                guard !$0.attemptedWrite else { return false }
                $0.attemptedWrite = true
                return true
            }
        }
    }

    var failedBeforeWrite: Bool {
        return phase.withLock {
            guard !hasAttemptedWrite else { return false }
            switch $0 {
            case .pending, .revealing, .ready, .preparing, .connectionTimedOut: return true
            default: return false
            }
        }
    }

    func failureEvent(_ reason: String) -> PipelineEvent {
        let elapsed = started.duration(to: .now).components
        return PipelineEvent(
            transcript: "", latencyTotalMs: Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15,
            note: "inject_error: \(reason)"
        )
    }

    /// Revealing an unmounted bar does not authorize recording or writing.
    func beginIdleBarReveal() -> Bool {
        phase.withLock {
            guard case .pending = $0, !Task.isCancelled, !hasAttemptedWrite else { return false }
            $0 = .revealing
            return true
        }
    }

    var didBeginNewLaunch: Bool { milestones.withLock { $0.beganNewLaunch } }
    var didRequestVoice: Bool { milestones.withLock { $0.requestedVoice } }

    @discardableResult
    func beginVoicePreparation() -> Bool {
        phase.withLock {
            guard case .pending = $0, !Task.isCancelled, !hasAttemptedWrite else { return false }
            $0 = .preparing(.now + .seconds(5), lastCapture: nil)
            milestones.withLock { $0.beganNewLaunch = true }
            return true
        }
    }

    /// One explicit Speak/Unmute in an otherwise idle, verified composer.
    /// An already-started launch retains its original deadline.
    func beginIdleVoicePreparation() -> Bool {
        phase.withLock { state in
            guard !Task.isCancelled else { return false }
            switch state {
            case .pending, .revealing:
                guard !hasAttemptedWrite else { return false }
                state = .preparing(.now + .seconds(5), lastCapture: nil)
            case .preparing(let deadline, _):
                guard ContinuousClock.now < deadline, didBeginNewLaunch else { return false }
            default: return false
            }
            return milestones.withLock {
                guard !$0.attemptedWrite, !$0.requestedVoice else { return false }
                $0.requestedVoice = true
                return true
            }
        }
    }

    var preparationDeadline: ContinuousClock.Instant? {
        phase.withLock {
            switch $0 {
            case .preparing(let deadline, _), .voiceDelivery(let deadline, _): deadline
            default: nil
            }
        }
    }

    var canPrepareVoice: Bool { preparationDeadline.map { ContinuousClock.now < $0 } == true }

    /// The bridge has verified the newly opened, empty voice editor. An
    /// audio notification alone can never authorize a write or extend the deadline.
    func authorizeVoiceDelivery() throws {
        try Task.checkCancellation()
        try phase.withLock {
            guard case .preparing(let deadline, _) = $0, ContinuousClock.now < deadline else {
                throw SkydiveBridgeError.injectionFailed("本次语音面板准备已失效，未发送")
            }
            $0 = .voiceDelivery(deadline, written: false)
        }
    }

    /// The coordinator always stops listening. Preserve only the current
    /// command while the bridge checks its own freshly opened voice editor.
    func observeVoiceCapture() -> Bool {
        phase.withLock {
            let now = ContinuousClock.now
            if case .voiceDelivery(let deadline, _) = $0 { return now < deadline }
            guard case .preparing(let deadline, _) = $0, now < deadline else { return false }
            $0 = .preparing(deadline, lastCapture: now)
            return true
        }
    }

    private var lastVoiceCapture: ContinuousClock.Instant? {
        phase.withLock {
            guard case .preparing(_, let lastCapture) = $0 else { return nil }
            return lastCapture
        }
    }

    var sawVoiceCapture: Bool { lastVoiceCapture != nil }
    var isVoiceCaptureRecent: Bool {
        lastVoiceCapture.map { $0.duration(to: .now) < .milliseconds(400) } == true
    }

    var preparationExpired: Bool {
        phase.withLock {
            switch $0 {
            case .preparing(let deadline, _), .voiceDelivery(let deadline, _): ContinuousClock.now >= deadline
            case .invalid, .connectionTimedOut: true
            default: false
            }
        }
    }

    /// Read-only terminal outcome. The bridge has just seen the same empty
    /// connecting field and no input activity. Expiry grants no writing rights.
    func finishEmptyConnectionTimeout(now: ContinuousClock.Instant = .now) {
        phase.withLock {
            guard case .preparing(let deadline, nil) = $0, now >= deadline, !Task.isCancelled,
                  !hasAttemptedWrite else { return }
            $0 = .connectionTimedOut
        }
    }

    func endVoicePreparation() {
        phase.withLock {
            if case .voiceDelivery = $0 { $0 = .invalid; return }
            if case .preparing(let deadline, let lastCapture) = $0 {
                let now = ContinuousClock.now
                // A normal text editor still requires an idle microphone.
                let recent = lastCapture.map { $0.duration(to: now) < .milliseconds(400) } == true
                $0 = now < deadline && !recent ? .ready : .invalid
            }
        }
    }

    func acceptedWrite() {
        phase.withLock {
            switch $0 {
            case .pending, .ready: $0 = .written
            case .voiceDelivery(let deadline, false): $0 = .voiceDelivery(deadline, written: true)
            default: break
            }
        }
    }

    /// Claim the one submission immediately before the AX action or key event.
    /// If the microphone interruption won this race, no action may be requested.
    func beginSubmission() throws {
        try phase.withLock {
            switch $0 {
            case .written: break
            case .voiceDelivery(let deadline, true):
                guard ContinuousClock.now < deadline else {
                    throw SkydiveBridgeError.injectionFailed("已写入，本次语音面板准备已失效，未发送")
                }
            default: throw CancellationError()
            }
            $0 = .dispatching(interrupted: false)
        }
    }

    func submitted(_ submission: SkydiveSubmissionMethod, method: SkydiveDeliveryMethod, byteCount: Int) {
        phase.withLock {
            guard case .dispatching(let interrupted) = $0 else { return }
            let action = Action(submission: submission, method: method, byteCount: byteCount)
            $0 = interrupted ? .interrupted(action) : .submitted(action)
        }
    }

    @discardableResult
    func interrupt() -> Interruption? {
        phase.withLock {
            let reason: Interruption
            switch $0 {
            case .dispatching:
                $0 = .dispatching(interrupted: true)
                return nil
            case .submitted(let action):
                $0 = .interrupted(action)
                return nil
            case .interrupted, .invalid: return nil
            case .written, .voiceDelivery(_, true): reason = .afterWrite
            case .preparing(let deadline, _), .voiceDelivery(let deadline, false):
                reason = ContinuousClock.now >= deadline ? .preparationTimeout : .beforeSubmission
            default: reason = .beforeSubmission
            }
            $0 = .invalid
            return reason
        }
    }

    func invalidate() { phase.withLock { $0 = .invalid } }

    func consume(_ result: SkydiveInjectionResult) -> Bool {
        phase.withLock {
            guard case .interrupted(let action) = $0 else { return false }
            $0 = .invalid
            return result.verificationPassed && result.submissionMethod == action.submission
                && result.deliveryMethod == action.method && result.injectedByteCount == action.byteCount
                && action.byteCount > 0
        }
    }

    var observing: Bool {
        phase.withLock {
            switch $0 {
            case .interrupted, .dispatching(interrupted: true): true
            default: false
            }
        }
    }

    /// Only used by the bounded, read-only poll after a submission. Preserve
    /// its normal cadence even when the surrounding capture task is cancelled.
    static func waitForNextRead() async throws {
        do {
            try await Task.sleep(for: .milliseconds(20))
        } catch is CancellationError {
            guard let current, current.observing else { throw CancellationError() }
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(20)) {
                    continuation.resume()
                }
            }
            guard current.observing else { throw CancellationError() }
        }
    }
}
