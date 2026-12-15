import CoreAudio
import Foundation
import Synchronization
import XCTest
@testable import AlwaysDiveCore

final class MicrophoneInterruptionTests: XCTestCase {
    func testHALObserverForMissingFixedDeviceCanStopAndRestartWithoutOpeningTheMic() async throws {
        // Only subscribe to public HAL properties. Do not request permission or start an engine.
        let source = CoreAudioMicrophoneSource(deviceUID: "missing-\(UUID().uuidString)")
        await source.stop()
        XCTAssertNil(source.selectedDeviceID)
        XCTAssertEqual(source.inputActivity(), .unavailable)
        for _ in 0..<2 {
            let observations = source.inputActivityUpdates(targetBundleIDs: [])
            let recorder = ActivityRecorder()
            let task = Task {
                for await value in observations {
                    await recorder.record(value)
                }
            }
            defer { task.cancel() }
            try await eventually { await recorder.last == .unavailable }
            task.cancel()
            await task.value
            await source.stop()
        }
    }

    func testLateTapBuffersNeverSharePartialFramesAcrossSessions() {
        let old = CoreAudioMicrophoneSource.FrameBuffer()
        let current = CoreAudioMicrophoneSource.FrameBuffer()
        XCTAssertTrue(old.append([1, 1], rate: 16_000, frameSize: 4, sourceTag: "old").isEmpty)
        XCTAssertTrue(current.append([2, 2], rate: 16_000, frameSize: 4, sourceTag: "new").isEmpty)
        let late = old.append([1, 1], rate: 16_000, frameSize: 4, sourceTag: "old")
        let fresh = current.append([3, 3], rate: 16_000, frameSize: 4, sourceTag: "new")
        XCTAssertEqual(late.first?.samples, [1, 1, 1, 1])
        XCTAssertEqual(fresh.first?.samples, [2, 2, 3, 3])
    }

    func testInputRequiresAnotherPIDRunningOnAnActualInputDevice() {
        let own = AudioClient(pid: getpid())
        let outputOnly = AudioClient(runningInput: false)
        let systemService = AudioClient(inputDeviceCount: 0)
        let unreadable = AudioClient(inputDeviceCount: nil)
        let dictation = AudioClient()
        let skydive = AudioClient(bundle: SkydiveStateMonitor.realBundleIdentifier)
        let helper = AudioClient(bundle: SkydiveStateMonitor.realHelperBundleIdentifier)
        let allowed = Set([SkydiveStateMonitor.realBundleIdentifier, SkydiveStateMonitor.realHelperBundleIdentifier])

        XCTAssertEqual(CoreAudioInputActivity.inspect([own, outputOnly, systemService]), .idle)
        XCTAssertEqual(CoreAudioInputActivity.inspect([unreadable]), .unavailable)
        XCTAssertEqual(CoreAudioInputActivity.inspect([unreadable, dictation]), .busy)
        XCTAssertEqual(CoreAudioInputActivity.inspect([skydive]), .busy)
        XCTAssertEqual(CoreAudioInputActivity.inspect([skydive, helper], targetBundleIDs: allowed), .targetOnly)
        XCTAssertEqual(CoreAudioInputActivity.inspect([skydive, helper, dictation], targetBundleIDs: allowed), .busy)
        XCTAssertEqual(CoreAudioInputActivity.inspect([unreadable, skydive], targetBundleIDs: allowed), .unavailable)
    }

    func testOnlyVerifiedSingleSystemInputCanBeObservedDuringVoicePreparation() {
        let expected = Set([SkydiveStateMonitor.realBundleIdentifier, SkydiveStateMonitor.realHelperBundleIdentifier])
        let recorder = AudioClient(bundle: "com.apple.replayd")
        let target = AudioClient(bundle: SkydiveStateMonitor.realBundleIdentifier)
        let unreadable = AudioClient(inputDeviceCount: nil)
        func observe(_ clients: [AudioClient], verified: Bool = true) -> CoreAudioInputActivity {
            .inspect(clients, targetBundleIDs: expected, verifySystemInput: { _, _ in verified },
                     verifySkydive: { _, _ in verified })
        }
        XCTAssertEqual(CoreAudioInputActivity.inspect([recorder]), .busy)
        XCTAssertEqual(CoreAudioInputActivity.inspect([recorder], targetBundleIDs: expected), .busy)
        XCTAssertEqual(observe([recorder]), .systemCaptureBusy)
        // The real engine still has its own input open when the first
        // notification arrives. Its position in the HAL list is irrelevant.
        let own = AudioClient(pid: getpid())
        XCTAssertEqual(observe([own, recorder]), .systemCaptureBusy)
        XCTAssertEqual(observe([recorder, own]), .systemCaptureBusy)
        let closingOwnEngine = AudioClient(pid: getpid(), runningInput: nil)
        XCTAssertEqual(observe([recorder, closingOwnEngine]), .systemCaptureBusy)
        XCTAssertEqual(observe([closingOwnEngine]), .idle)
        XCTAssertEqual(observe([recorder, AudioClient(runningInput: nil)]), .unavailable)
        XCTAssertEqual(observe([recorder], verified: false), .busy)
        XCTAssertEqual(observe([AudioClient(bundle: "com.apple.replayd", inputDeviceCount: 2)]), .busy)
        XCTAssertEqual(observe([AudioClient(bundle: "com.apple.replayd", output: true)]), .busy)
        XCTAssertEqual(observe([AudioClient(bundle: "com.apple.another")]), .busy)
        XCTAssertEqual(observe([AudioClient(pid: 0, bundle: "com.apple.replayd")]), .unavailable)
        XCTAssertEqual(observe([target]), .targetOnly)
        XCTAssertEqual(observe([target], verified: false), .busy)
        XCTAssertFalse(CoreAudioInputActivity.isSignedSkydive(pid: getpid(), bundleID: SkydiveStateMonitor.realBundleIdentifier))
        XCTAssertEqual(observe([target, AudioClient(bundle: SkydiveStateMonitor.realHelperBundleIdentifier)]), .busy)
        XCTAssertEqual(observe([AudioClient(bundle: SkydiveStateMonitor.realBundleIdentifier, inputDeviceCount: 2)]), .busy)
        for other in [AudioClient(), target, AudioClient(pid: getpid() + 2, bundle: "com.apple.replayd")] {
            XCTAssertEqual(observe([other, recorder]), .busy)
            XCTAssertEqual(observe([recorder, other]), .busy)
        }
        XCTAssertEqual(observe([recorder, unreadable]), .unavailable)
        XCTAssertEqual(observe([unreadable, recorder]), .busy)
    }

    func testStartOccupiedOrUnavailableKeepsGateArmedWithoutStartingCapture() async throws {
        let mic = TestMicrophone(.unavailable)
        let fixture = Fixture()
        let gate = fixture.gate
        try await gate.start(audioSource: mic)
        let unavailable = await gate.currentSnapshot()
        XCTAssertEqual(unavailable.status, .microphoneUnavailable)
        XCTAssertTrue(unavailable.status.isRunning)
        mic.setActivity(.busy)
        try await eventually { await gate.currentSnapshot().status == .microphoneBusy }
        let skipped = await gate.evaluateSegment(Self.segment)
        XCTAssertNil(skipped)
        let segments = await fixture.services.segments
        XCTAssertTrue(segments.isEmpty)
        // A stale release notification cannot start the engine if the mic has been reacquired.
        await gate.handleInputActivity(.idle)
        let resume = await gate.microphoneResumeTask
        await resume?.value
        let starts = await mic.starts
        XCTAssertEqual(starts, 0)
        mic.setActivity(.idle)
        try await eventually { await gate.currentSnapshot().status == .listening }
        let resumed = await mic.starts
        XCTAssertEqual(resumed, 1)
        await gate.stop()
    }

    func testVisibleTextPanelAcceptsFreshSpeechWithoutReplayingQueuedInput() async throws {
        for legacyPause in [true, false] {
            let mic = TestMicrophone()
            let latch = Latch()
            let fixture = Fixture(stage: .delivery, latch: latch, autoPause: legacyPause)
            let gate = fixture.gate
            await fixture.services.setState(.visible)
            try await gate.start(audioSource: mic)
            let initial = await gate.currentSnapshot()
            XCTAssertEqual(initial.status, .listening)
            await mic.emit(Self.tone)
            await mic.emit(Self.silence)
            try await eventually { await latch.waiting }
            // A full utterance and a late ASR segment from the same blocked
            // stream must not become a second command after the AX transaction.
            await mic.emit(Self.tone)
            await mic.emit(Self.silence)
            let stale = SpeechSegment(samples: [0.1])
            await latch.open()
            try await eventually {
                let snapshot = await gate.currentSnapshot()
                return snapshot.status == .listening && snapshot.recentEvents.count == 1
            }
            let expired = await gate.evaluateSegment(stale)
            XCTAssertNil(expired)
            await mic.emit(Self.tone)
            await mic.emit(Self.silence)
            try await eventually {
                let snapshot = await gate.currentSnapshot()
                return snapshot.status == .listening && snapshot.recentEvents.count == 2
            }
            let contexts = await fixture.decision.contexts
            let segments = await fixture.services.segments
            let commands = await fixture.services.commands
            let snapshot = await gate.currentSnapshot()
            XCTAssertEqual(commands, ["sentence 1", "sentence 2"])
            XCTAssertEqual(segments.map { $0.samples.count }, [1_024, 1_024])
            XCTAssertEqual(contexts.map(\.skydiveState), [.closed, .closed])
            XCTAssertEqual(contexts.last?.recentTranscripts, [])
            XCTAssertNil(snapshot.pendingWaitMoreTranscript)
            XCTAssertEqual(snapshot.status, .listening)
            XCTAssertEqual(snapshot.skydiveState, .visible)
            let starts = await mic.starts
            XCTAssertEqual(starts, 1)
            await gate.stop()
        }
    }

    func testNewVoiceLauncherDropsTransitionFramesUntilHALSeesLateCapture() async throws {
        let mic = TestMicrophone()
        let fixture = Fixture()
        let gate = fixture.gate
        var config = AppConfig.default
        config.vad = Fixture.vad
        config.skydive.voiceWithEditor = true
        await gate.updateConfig(config)
        try await gate.start(audioSource: mic)
        let before = Date()
        let first = await gate.evaluateSegment(Self.segment)
        XCTAssertEqual(first?.injected, true)
        let watermark = await gate.acceptLiveFramesAfter
        let end = try XCTUnwrap(watermark)
        let poll = Double(CoreAudioInputActivity.pollIntervalMilliseconds) / 1_000
        XCTAssertGreaterThanOrEqual(end, before.addingTimeInterval(poll))
        XCTAssertLessThanOrEqual(end, Date().addingTimeInterval(poll))
        let transition = await gate.shouldDropLiveFrame(capturedAt: end, now: end)
        let later = end.addingTimeInterval(0.01)
        let fresh = await gate.shouldDropLiveFrame(capturedAt: later, now: later)
        XCTAssertTrue(transition)
        XCTAssertFalse(fresh)

        mic.setActivity(.systemCaptureBusy)
        try await eventually { await gate.currentSnapshot().status == .microphoneBusy }
        let held = await gate.evaluateSegment(Self.segment)
        XCTAssertNil(held)
        let commands = await fixture.services.commands
        XCTAssertEqual(commands, ["sentence 1"])
        mic.setActivity(.idle)
        try await eventually { await gate.currentSnapshot().status == .listening }
        await mic.emit(Self.tone)
        await mic.emit(Self.silence)
        try await eventually { await fixture.services.commands.count == 2 }
        let contexts = await fixture.decision.contexts
        XCTAssertEqual(contexts.map(\.transcript), ["sentence 1", "sentence 2"])
        XCTAssertEqual(contexts.last?.recentTranscripts, [])
        await gate.stop()
    }

    func testVisibleIdlePanelHandsOffOnlyAfterItsOwnVoiceRequest() async throws {
        let mic = TestMicrophone()
        let launched = Latch()
        await launched.open()
        let editor = ReceiptEditor(mic: mic, preparing: launched, voice: true)
        editor.confirm()
        let fixture = Fixture(editor: editor)
        let gate = fixture.gate
        var config = AppConfig.default
        config.vad = Fixture.vad
        config.skydive.voiceWithEditor = true
        await gate.updateConfig(config)
        await fixture.services.setState(.visible)
        try await gate.start(audioSource: mic)
        let start = Date()
        let event = await gate.evaluateSegment(Self.segment)
        XCTAssertEqual(event?.injected, true)
        let watermark = await gate.acceptLiveFramesAfter
        let poll = Double(CoreAudioInputActivity.pollIntervalMilliseconds) / 1_000
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(watermark), start.addingTimeInterval(poll))
        mic.setActivity(.targetOnly)
        try await eventually { await gate.currentSnapshot().status == .microphoneBusy }
        let blocked = await gate.evaluateSegment(Self.segment)
        XCTAssertNil(blocked)
        let contexts = await fixture.decision.contexts
        XCTAssertEqual(contexts.map(\.skydiveState), [.closed])
        XCTAssertEqual(editor.writes, 1)
        XCTAssertEqual(editor.actions, 1)
        XCTAssertEqual(editor.value, "sentence 1")
        await gate.stop()
    }

    func testIdleBarRevealIsOneShotAndCannotGrantMicAccess() async {
        let scope = SkydiveReceiptObservation()
        XCTAssertTrue(scope.beginIdleBarReveal())
        XCTAssertFalse(scope.beginIdleBarReveal())
        XCTAssertTrue(scope.failedBeforeWrite)
        XCTAssertFalse(scope.beginVoicePreparation())
        XCTAssertFalse(scope.observeVoiceCapture())
        XCTAssertFalse(scope.didBeginNewLaunch)
        XCTAssertTrue(scope.beginIdleVoicePreparation())
        XCTAssertFalse(scope.beginIdleBarReveal())
        XCTAssertFalse(scope.beginIdleVoicePreparation())
        XCTAssertTrue(scope.didRequestVoice)
        XCTAssertFalse(scope.beginVoicePreparation())
        XCTAssertFalse(scope.beginIdleBarReveal())

        let interrupted = SkydiveReceiptObservation()
        XCTAssertTrue(interrupted.beginIdleBarReveal())
        XCTAssertEqual(interrupted.interrupt(), .beforeSubmission)
        XCTAssertFalse(interrupted.beginIdleVoicePreparation())
        XCTAssertFalse(interrupted.beginIdleBarReveal())
        XCTAssertFalse(interrupted.failedBeforeWrite)

        let written = SkydiveReceiptObservation()
        written.beginWriteAttempt()
        XCTAssertFalse(written.beginIdleBarReveal())
        let cancelled = Task {
            let interruptedReveal = SkydiveReceiptObservation()
            XCTAssertTrue(interruptedReveal.beginIdleBarReveal())
            withUnsafeCurrentTask { $0?.cancel() }
            XCTAssertFalse(interruptedReveal.beginIdleVoicePreparation())
            XCTAssertFalse(SkydiveReceiptObservation().beginIdleBarReveal())
        }
        await cancelled.value
    }

    func testIdleVoiceRequestCannotRepeatAfterInterruptionCancellationOrWrite() throws {
        for cancel in [true, false] {
            let scope = SkydiveReceiptObservation()
            XCTAssertTrue(scope.beginIdleVoicePreparation())
            XCTAssertFalse(scope.beginIdleVoicePreparation())
            XCTAssertFalse(scope.didBeginNewLaunch)
            XCTAssertTrue(scope.observeVoiceCapture())
            XCTAssertTrue(scope.failedBeforeWrite)
            if cancel { scope.invalidate() } else { XCTAssertEqual(scope.interrupt(), .beforeSubmission) }
            XCTAssertFalse(scope.beginVoicePreparation())
            XCTAssertFalse(scope.didBeginNewLaunch)
            XCTAssertFalse(scope.failedBeforeWrite)
        }
        let attempted = SkydiveReceiptObservation()
        attempted.beginWriteAttempt()
        XCTAssertFalse(attempted.beginIdleVoicePreparation())
        XCTAssertFalse(attempted.beginVoicePreparation())
    }

    func testIdleVoiceWriteIsClaimedOnceAcrossConcurrentChecksWithinTheOriginalDeadline() async throws {
        let scope = SkydiveReceiptObservation()
        let start = ContinuousClock.now
        XCTAssertTrue(scope.beginIdleVoicePreparation())
        let deadline = try XCTUnwrap(scope.preparationDeadline)
        XCTAssertGreaterThanOrEqual(deadline, start + .seconds(5))
        XCTAssertLessThanOrEqual(deadline, ContinuousClock.now + .seconds(5))
        XCTAssertFalse(scope.beginWriteAttempt())
        XCTAssertFalse(scope.hasAttemptedWrite)
        try scope.authorizeVoiceDelivery()
        let claims = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<16 { group.addTask { scope.beginWriteAttempt() } }
            var successes = 0
            for await claimed in group where claimed { successes += 1 }
            return successes
        }
        XCTAssertEqual(claims, 1)
        XCTAssertTrue(scope.hasAttemptedWrite)
        XCTAssertFalse(scope.failedBeforeWrite)
        XCTAssertTrue(scope.observeVoiceCapture())
        XCTAssertEqual(scope.preparationDeadline, deadline)
        XCTAssertFalse(scope.beginWriteAttempt())
        XCTAssertFalse(scope.beginIdleVoicePreparation())
        XCTAssertThrowsError(try scope.beginSubmission())
        scope.acceptedWrite()
        XCTAssertFalse(scope.beginWriteAttempt())
        try scope.beginSubmission()
        XCTAssertThrowsError(try scope.beginSubmission())
    }

    func testVoiceWriteClaimCannotFollowCancellationInterruptionOrTimeout() async throws {
        let expired = SkydiveReceiptObservation()
        XCTAssertTrue(expired.beginIdleVoicePreparation())
        expired.finishEmptyConnectionTimeout(now: try XCTUnwrap(expired.preparationDeadline))
        XCTAssertFalse(expired.beginWriteAttempt())
        XCTAssertFalse(expired.hasAttemptedWrite)
        XCTAssertTrue(expired.failedBeforeWrite)
        let interrupted = SkydiveReceiptObservation()
        XCTAssertTrue(interrupted.beginIdleVoicePreparation())
        try interrupted.authorizeVoiceDelivery()
        XCTAssertEqual(interrupted.interrupt(), .beforeSubmission)
        XCTAssertFalse(interrupted.beginWriteAttempt())
        XCTAssertFalse(interrupted.hasAttemptedWrite)
        XCTAssertFalse(interrupted.failedBeforeWrite)
        let cancelled = Task {
            let scope = SkydiveReceiptObservation()
            XCTAssertTrue(scope.beginIdleVoicePreparation())
            try scope.authorizeVoiceDelivery()
            withUnsafeCurrentTask { $0?.cancel() }
            XCTAssertFalse(scope.beginWriteAttempt())
            XCTAssertFalse(scope.hasAttemptedWrite)
        }
        try await cancelled.value
    }

    func testVoicePreferenceDoesNotDelayAnOpenTextPanelOrOverrideDisabledSwitching() async throws {
        for state in [SkydiveState.visible, .closed] {
            let fixture = Fixture()
            let gate = fixture.gate
            var config = AppConfig.default
            config.vad = Fixture.vad
            config.skydive.voiceWithEditor = true
            config.skydive.autoSwitchFromVoiceMode = state == .visible
            await gate.updateConfig(config)
            await fixture.services.setState(state)
            try await gate.start(audioSource: TestMicrophone())
            let result = await gate.evaluateSegment(Self.segment)
            XCTAssertEqual(result?.injected, true)
            let watermark = await gate.acceptLiveFramesAfter
            XCTAssertLessThanOrEqual(try XCTUnwrap(watermark), Date())
            await gate.stop()
        }
    }

    func testWorkLayerDuringASRDoesNotSuppressJudgmentOrTakeOverTheTask() async throws {
        let mic = TestMicrophone()
        let latch = Latch()
        let fixture = Fixture(stage: .asr, latch: latch, autoPause: true)
        let gate = fixture.gate
        await fixture.services.setState(.visible)
        try await gate.start(audioSource: mic)
        await mic.emit(Self.tone)
        await mic.emit(Self.silence)
        try await eventually { await latch.waiting }
        let checksBeforeDecision = await fixture.services.stateChecks
        XCTAssertEqual(checksBeforeDecision, 0)
        await fixture.services.setState(.working)
        await latch.open()
        try await eventually { await gate.currentSnapshot().recentEvents.count == 1 }
        let first = await gate.currentSnapshot()
        let contexts = await fixture.decision.contexts
        let commands = await fixture.services.commands
        XCTAssertEqual(first.status, .listening)
        XCTAssertEqual(contexts.map(\.skydiveState), [.closed])
        XCTAssertTrue(commands.isEmpty)
        assertAnonymousFailure(first.recentEvents, "Skydive 正在使用，已跳过")
        await fixture.services.setState(.visible)
        await mic.emit(Self.tone)
        await mic.emit(Self.silence)
        try await eventually { await gate.currentSnapshot().recentEvents.count == 2 }
        let sent = await fixture.services.commands
        XCTAssertEqual(sent, ["sentence 2"])
        await gate.stop()
    }

    func testExistingRecordingOrUnknownDeviceBlocksEvenWithVisibleEmptyLauncher() async throws {
        for activity in [CoreAudioInputActivity.targetOnly, .systemCaptureBusy, .busy, .unavailable] {
            let mic = TestMicrophone(activity)
            let fixture = Fixture(autoPause: false)
            let gate = fixture.gate
            await fixture.services.setState(.visible)
            try await gate.start(audioSource: mic)
            let skipped = await gate.evaluateSegment(Self.segment)
            let state = await gate.currentSnapshot()
            let starts = await mic.starts
            let checks = await fixture.services.stateChecks
            let calls = await fixture.services.segments
            let contexts = await fixture.decision.contexts
            let sent = await fixture.services.commands
            XCTAssertNil(skipped)
            XCTAssertEqual(state.status, activity == .unavailable ? .microphoneUnavailable : .microphoneBusy)
            XCTAssertEqual(starts, 0)
            XCTAssertEqual(checks, 0)
            XCTAssertTrue(calls.isEmpty && contexts.isEmpty && sent.isEmpty)
            await gate.stop()
        }
    }

    func testNewWorkDuringDecisionBlocksOnlyDeliveryEvenWithLegacyPauseOff() async throws {
        let mic = TestMicrophone()
        let latch = Latch()
        let fixture = Fixture(stage: .decision, latch: latch, autoPause: false)
        let gate = fixture.gate
        await fixture.services.setState(.visible)
        try await gate.start(audioSource: mic)
        await mic.emit(Self.tone)
        await mic.emit(Self.silence)
        try await eventually { await latch.waiting }
        let checksBeforeDecision = await fixture.services.stateChecks
        XCTAssertEqual(checksBeforeDecision, 0)
        await fixture.services.setState(.working)
        await latch.open()
        try await eventually { await gate.currentSnapshot().recentEvents.count == 1 }
        let snapshot = await gate.currentSnapshot()
        let contexts = await fixture.decision.contexts
        let commands = await fixture.services.commands
        XCTAssertEqual(contexts.map(\.skydiveState), [.closed])
        XCTAssertEqual(snapshot.skydiveState, .working)
        XCTAssertEqual(snapshot.status, .listening)
        XCTAssertTrue(commands.isEmpty)
        assertAnonymousFailure(snapshot.recentEvents, "Skydive 正在使用，已跳过")
        await gate.stop()
    }

    func testMicClaimDuringASRWithoutAnObserverCallbackPreventsDecision() async throws {
        let mic = TestMicrophone()
        let latch = Latch()
        let fixture = Fixture(stage: .asr, latch: latch, autoPause: true)
        let gate = fixture.gate
        await fixture.services.setState(.visible)
        try await gate.start(audioSource: mic)
        let task = Task { await gate.evaluateSegment(Self.segment) }
        try await eventually { await latch.waiting }
        mic.setActivity(.targetOnly, notify: false)
        await latch.open()
        let event = await task.value
        let contexts = await fixture.decision.contexts
        let current = await gate.currentSnapshot()
        XCTAssertNil(event)
        XCTAssertTrue(contexts.isEmpty)
        XCTAssertEqual(current.status, .microphoneBusy)
        await gate.stop()
    }

    func testShortInterruptionInvalidatesEvenUncancellableASRAndDecisionResults() async throws {
        for stage in [Stage.asr, .decision] {
            let latch = Latch()
            let mic = TestMicrophone()
            let fixture = Fixture(stage: stage, latch: latch)
            let gate = fixture.gate
            try await gate.start(audioSource: mic)
            // Intentionally use an independent task: capture-task cancellation alone
            // cannot prevent this stale result from being used after the restart.
            let old = Task { await gate.evaluateSegment(Self.segment) }
            try await eventually { await latch.waiting }
            mic.setActivity(.busy)
            mic.setActivity(.idle)
            try await eventually {
                let status = await gate.currentSnapshot().status
                return await mic.starts == 2 && status == .listening
            }
            await latch.open()
            let event = await old.value
            XCTAssertNil(event)
            let commands = await fixture.services.commands
            XCTAssertTrue(commands.isEmpty)
            let snapshot = await gate.currentSnapshot()
            XCTAssertTrue(snapshot.recentEvents.isEmpty)
            XCTAssertEqual(snapshot.status, .listening)
            if stage == .asr {
                let contexts = await fixture.decision.contexts
                XCTAssertTrue(contexts.isEmpty)
            }
            await gate.stop()
        }
    }

    func testInterruptionDiscardsPendingPrefixContextAudioAndStaleFrames() async throws {
        let mic = TestMicrophone()
        let fixture = Fixture(routes: [.ignore, .waitMore, .triggerSkydive])
        let gate = fixture.gate
        try await gate.start(audioSource: mic)
        _ = await gate.evaluateSegment(Self.segment)
        _ = await gate.evaluateSegment(Self.segment)
        let pending = await gate.currentSnapshot().pendingWaitMoreTranscript
        XCTAssertEqual(pending, "sentence 2")
        await mic.emit(Self.tone)
        try await eventually { await gate.currentSnapshot().status == .speechDetected }
        mic.setActivity(.busy)
        try await eventually { await gate.currentSnapshot().status == .microphoneBusy }
        let held = await gate.currentSnapshot()
        XCTAssertNil(held.pendingWaitMoreTranscript)
        XCTAssertEqual(held.inputLevel, 0)
        let stale = Self.tone
        mic.setActivity(.idle)
        try await eventually { await gate.currentSnapshot().status == .listening }
        await mic.emit(stale)
        await mic.emit(Self.tone)
        await mic.emit(Self.silence)
        try await eventually { await fixture.services.commands.count == 1 }
        let contexts = await fixture.decision.contexts
        XCTAssertEqual(contexts.last?.transcript, "sentence 3")
        XCTAssertEqual(contexts.last?.recentTranscripts, [])
        let segments = await fixture.services.segments
        XCTAssertEqual(segments.last?.samples.count, 1_024)
        await gate.stop()
    }

    func testFinalSynchronousCheckBlocksCaptureThatStartsDuringPreflight() async throws {
        let mic = TestMicrophone()
        let latch = Latch()
        let fixture = Fixture(stage: .decision, latch: latch)
        let gate = fixture.gate
        try await gate.start(audioSource: mic)
        let task = Task { await gate.evaluateSegment(Self.segment) }
        try await eventually { await latch.waiting }
        await fixture.services.onNextStateCheck { mic.setActivity(.busy, notify: false) }
        await latch.open()
        let result = await task.value
        let snapshot = await gate.currentSnapshot()
        let commands = await fixture.services.commands
        XCTAssertNil(result)
        XCTAssertEqual(snapshot.status, .microphoneBusy)
        XCTAssertTrue(commands.isEmpty)
        await gate.stop()
    }

    func testSkydiveOpeningItsMicDuringAuthorizedDeliveryDoesNotCancelThatCommand() async throws {
        let mic = TestMicrophone()
        let latch = Latch()
        let fixture = Fixture(stage: .delivery, latch: latch, autoPause: true)
        let gate = fixture.gate
        try await gate.start(audioSource: mic)
        await mic.emit(Self.tone)
        await mic.emit(Self.silence)
        try await eventually { await latch.waiting }
        mic.setActivity(.targetOnly)
        try await eventually { await mic.stops > 0 }
        mic.setActivity(.idle, notify: false)
        await latch.open()
        try await eventually { await gate.currentSnapshot().status == .microphoneBusy }
        let snapshot = await gate.currentSnapshot()
        XCTAssertEqual(snapshot.recentEvents.map(\.injected), [true])
        try await eventually { await gate.currentSnapshot().status == .listening }
        let commands = await fixture.services.commands
        XCTAssertEqual(commands, ["sentence 1"])
        await gate.stop()
    }

    func testThirdPartyCaptureDuringDeliveryCancelsEvenAfterTargetHasStartedRecording() async throws {
        let latch = Latch()
        let mic = TestMicrophone()
        let fixture = Fixture(stage: .delivery, latch: latch)
        let gate = fixture.gate
        try await gate.start(audioSource: mic)
        await mic.emit(Self.tone)
        await mic.emit(Self.silence)
        try await eventually { await latch.waiting }
        let oldCapture = await gate.captureTask
        mic.setActivity(.targetOnly)
        try await eventually { await mic.stops > 0 }
        mic.setActivity(.busy)
        mic.setActivity(.idle)
        try await eventually {
            let status = await gate.currentSnapshot().status
            return await mic.starts == 2 && status == .listening
        }
        await latch.open()
        await oldCapture?.value
        let commands = await fixture.services.commands
        let snapshot = await gate.currentSnapshot()
        XCTAssertTrue(commands.isEmpty)
        assertAnonymousFailure(snapshot.recentEvents, "麦克风被占用，未发送")
        XCTAssertEqual(snapshot.status, .listening)
        await gate.stop()
    }

    func testManualPauseAndStopTakePrecedenceOverAutomaticResume() async throws {
        let mic = TestMicrophone(.busy)
        let gate = Fixture().gate
        try await gate.start(audioSource: mic)
        await gate.pause()
        mic.setActivity(.idle, notify: false)
        await gate.handleInputActivity(.idle)
        let paused = await gate.currentSnapshot()
        let noResume = await gate.microphoneResumeTask
        XCTAssertEqual(paused.status, .paused)
        XCTAssertNil(noResume)
        await gate.resume()
        let pendingResume = await gate.microphoneResumeTask
        XCTAssertNotNil(pendingResume)
        await gate.stop()
        await pendingResume?.value
        let stopped = await gate.currentSnapshot()
        let starts = await mic.starts
        XCTAssertEqual(stopped.status, .idle)
        XCTAssertEqual(starts, 0)
    }

    func testVoicePreparationStopsCaptureAndCannotStartNewJudgmentWhileWaitingForRelease() async throws {
        let latch = Latch()
        let mic = TestMicrophone()
        let editor = ReceiptEditor(mic: mic, preparing: latch)
        editor.confirm()
        let fixture = Fixture(editor: editor)
        let gate = fixture.gate
        try await gate.start(audioSource: mic)
        await mic.emit(Self.tone)
        await mic.emit(Self.silence)
        try await eventually { await latch.waiting }
        mic.setActivity(.systemCaptureBusy)
        mic.setActivity(.systemCaptureBusy)
        try await eventually { await mic.stops == 1 }
        let stopped = await mic.isCapturing
        XCTAssertFalse(stopped)
        let scope = await gate.receiptObservation
        XCTAssertEqual(scope?.sawVoiceCapture, true)
        XCTAssertEqual(scope?.isVoiceCaptureRecent, true)
        mic.setActivity(.idle)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(scope?.sawVoiceCapture, true)
        XCTAssertEqual(scope?.isVoiceCaptureRecent, false)
        let skipped = await gate.evaluateSegment(Self.segment)
        let starts = await mic.starts
        XCTAssertNil(skipped)
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(editor.writes, 0)
        XCTAssertEqual(editor.actions, 0)
        await latch.open()
        try await eventually { await gate.currentSnapshot().recentEvents.count == 1 }
        try await eventually { await gate.currentSnapshot().status == .listening }
        let contexts = await fixture.decision.contexts
        let restarted = await mic.starts
        XCTAssertEqual(contexts.count, 1)
        XCTAssertEqual(restarted, 2)
        XCTAssertEqual(editor.writes, 1)
        XCTAssertEqual(editor.actions, 1)
        XCTAssertEqual(scope?.sawVoiceCapture, false)
        await gate.stop()
    }

    func testFreshVoiceEditorDeliversOnceWhileRecordingAndResumesOnlyAfterRelease() async throws {
        for activity in [CoreAudioInputActivity.systemCaptureBusy, .targetOnly] {
            let launched = Latch()
            let writing = Latch()
            let mic = TestMicrophone()
            let editor = ReceiptEditor(mic: mic, preparing: launched, voice: true, writing: writing)
            editor.confirm()
            let fixture = Fixture(editor: editor)
            let gate = fixture.gate
            if activity == .targetOnly {
                await fixture.services.setState(.visible)
                var config = AppConfig.default
                config.vad = Fixture.vad
                config.skydive.voiceWithEditor = true
                await gate.updateConfig(config)
            }
            try await gate.start(audioSource: mic)
            await mic.emit(Self.tone)
            await mic.emit(Self.silence)
            try await eventually { await launched.waiting }
            mic.setActivity(activity)
            try await eventually { await mic.stops == 1 }
            await launched.open()
            try await eventually { await writing.waiting }
            let capturing = await mic.isCapturing
            XCTAssertFalse(capturing)
            XCTAssertEqual(editor.writes, 1)
            XCTAssertEqual(editor.actions, 0)
            mic.setActivity(activity)
            let ignored = await gate.evaluateSegment(Self.segment)
            XCTAssertNil(ignored)
            await writing.open()
            try await eventually { await gate.currentSnapshot().status == .microphoneBusy }
            let events = await gate.currentSnapshot().recentEvents
            XCTAssertEqual(events.map(\.injected), [true])
            XCTAssertEqual(events.first?.injectionResult?.submissionMethod, .targetedReturn)
            XCTAssertEqual(editor.writes, 1)
            XCTAssertEqual(editor.actions, 1)
            let starts = await mic.starts
            XCTAssertEqual(starts, 1)
            mic.setActivity(.idle)
            try await eventually { await gate.currentSnapshot().status == .listening }
            let resumed = await mic.starts
            let contexts = await fixture.decision.contexts
            XCTAssertEqual(resumed, 2)
            XCTAssertEqual(contexts.count, 1)
            await gate.stop()
        }
    }

    func testRecordingNeverAuthorizesAnotherCommandOrASecondSubmission() throws {
        let scope = SkydiveReceiptObservation()
        XCTAssertThrowsError(try scope.authorizeVoiceDelivery())
        try RealSkydiveBridge.beginPreparation(scope, initial: (.closed, 42), latest: (.closed, 42))
        let original = scope.preparationDeadline
        XCTAssertTrue(scope.observeVoiceCapture())
        try scope.authorizeVoiceDelivery()
        XCTAssertThrowsError(try scope.authorizeVoiceDelivery())
        XCTAssertThrowsError(try scope.beginSubmission())
        scope.acceptedWrite()
        XCTAssertEqual(scope.preparationDeadline, original)
        XCTAssertTrue(scope.observeVoiceCapture())
        try scope.beginSubmission()
        XCTAssertFalse(scope.observeVoiceCapture())
        XCTAssertThrowsError(try scope.beginSubmission())
        XCTAssertThrowsError(try scope.authorizeVoiceDelivery())
    }

    func testFreshVoiceDeliveryCannotOutliveAnotherRecorderOrManualPause() async throws {
        for competing in [CoreAudioInputActivity.busy, .unavailable, nil] {
            let mic = TestMicrophone()
            let launching = Latch()
            let writing = Latch()
            let editor = ReceiptEditor(mic: mic, preparing: launching, voice: true, writing: writing)
            let gate = Fixture(editor: editor).gate
            try await gate.start(audioSource: mic)
            await mic.emit(Self.tone)
            await mic.emit(Self.silence)
            try await eventually { await launching.waiting }
            let task = await gate.captureTask
            mic.setActivity(.systemCaptureBusy)
            try await eventually { await mic.stops == 1 }
            await launching.open()
            try await eventually { await writing.waiting }
            if let competing {
                mic.setActivity(competing)
                try await eventually { await gate.microphoneHold != nil }
            } else {
                await gate.pause()
            }
            await writing.open()
            await task?.value
            let events = await gate.currentSnapshot().recentEvents
            XCTAssertEqual(editor.writes, 1)
            XCTAssertEqual(editor.actions, 0)
            if let competing {
                let cause = competing == .busy ? "麦克风被占用" : "无法确认麦克风状态"
                assertAnonymousFailure(events, "\(cause)，未发送")
            } else {
                XCTAssertTrue(events.isEmpty)
            }
            await gate.stop()
        }
    }

    func testVoicePreparationRejectsExistingOrCompetingInputAndManualPause() async throws {
        let mic = TestMicrophone(.systemCaptureBusy)
        let initial = Fixture()
        try await initial.gate.start(audioSource: mic)
        let state = await initial.gate.currentSnapshot()
        let starts = await mic.starts
        XCTAssertEqual(state.status, .microphoneBusy)
        XCTAssertEqual(starts, 0)
        await initial.gate.stop()

        for competing in [CoreAudioInputActivity.busy, .unavailable, nil] {
            let mic = TestMicrophone()
            let latch = Latch()
            let editor = ReceiptEditor(mic: mic, preparing: latch)
            let gate = Fixture(editor: editor).gate
            try await gate.start(audioSource: mic)
            await mic.emit(Self.tone)
            await mic.emit(Self.silence)
            try await eventually { await latch.waiting }
            let oldTask = await gate.captureTask
            mic.setActivity(.systemCaptureBusy)
            try await eventually { await mic.stops > 0 }
            if let competing {
                mic.setActivity(competing)
                try await eventually { await gate.microphoneHold != nil }
            } else {
                await gate.pause()
            }
            mic.setActivity(.idle)
            await latch.open()
            await oldTask?.value
            if competing == nil {
                let paused = await gate.currentSnapshot().status
                XCTAssertEqual(paused, .paused)
                await gate.resume()
            }
            try await eventually { await gate.currentSnapshot().status == .listening }
            let events = await gate.currentSnapshot().recentEvents
            if let competing {
                let cause = competing == .busy ? "麦克风被占用" : "无法确认麦克风状态"
                assertAnonymousFailure(events, "\(cause)，未发送")
            } else {
                XCTAssertTrue(events.isEmpty)
            }
            XCTAssertEqual(editor.writes, 0)
            XCTAssertEqual(editor.actions, 0)
            await gate.stop()
        }
    }

    func testBusyBeforeWritingOrBeforeActionNeverBecomesAReceipt() async throws {
        for afterWrite in [false, true] {
            let mic = TestMicrophone()
            let latch = Latch()
            let editor = ReceiptEditor(mic: mic, writing: afterWrite ? latch : nil)
            let gate = Fixture(stage: afterWrite ? nil : .delivery, latch: latch, editor: editor).gate
            try await gate.start(audioSource: mic)
            await mic.emit(Self.tone)
            await mic.emit(Self.silence)
            try await eventually { await latch.waiting }
            let oldTask = await gate.captureTask
            mic.setActivity(.systemCaptureBusy)
            try await eventually { await gate.currentSnapshot().status == .microphoneBusy }
            mic.setActivity(.idle)
            await latch.open()
            await oldTask?.value
            let events = await gate.currentSnapshot().recentEvents
            assertAnonymousFailure(events, "麦克风被占用，未发送")
            XCTAssertEqual(editor.writes, afterWrite ? 1 : 0)
            XCTAssertEqual(editor.actions, 0)
            await gate.stop()
        }
    }

    func testVoicePreparationExpiresWithoutRetryAndOnlyResumesAfterRelease() async throws {
        let mic = TestMicrophone()
        let latch = Latch()
        let editor = ReceiptEditor(mic: mic, preparing: latch)
        let gate = Fixture(editor: editor).gate
        try await gate.start(audioSource: mic)
        await mic.emit(Self.tone)
        await mic.emit(Self.silence)
        try await eventually { await latch.waiting }
        let oldTask = await gate.captureTask
        mic.setActivity(.systemCaptureBusy)
        try await eventually { await mic.stops > 0 }
        try await Task.sleep(for: .milliseconds(5_020))
        // No new HAL callback. The command must still expire on its own.
        try await eventually { await gate.currentSnapshot().status == .microphoneBusy }
        await latch.open()
        await oldTask?.value
        let events = await gate.currentSnapshot().recentEvents
        assertAnonymousFailure(events, "语音面板准备超时，未发送")
        let capturing = await mic.isCapturing
        XCTAssertFalse(capturing)
        XCTAssertEqual(editor.writes, 0)
        XCTAssertEqual(editor.actions, 0)
        mic.setActivity(.idle)
        try await eventually { await gate.currentSnapshot().status == .listening }
        let starts = await mic.starts
        XCTAssertEqual(starts, 2)
        await gate.stop()
    }

    private func assertAnonymousFailure(
        _ events: [PipelineEvent], _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(events.count, 1, file: file, line: line)
        XCTAssertEqual(events.first?.note, "inject_error: " + message, file: file, line: line)
        XCTAssertEqual(events.first?.transcript, "", file: file, line: line)
        XCTAssertEqual(events.first?.injected, false, file: file, line: line)
        XCTAssertNil(events.first?.decision, file: file, line: line)
        XCTAssertNil(events.first?.injectionResult, file: file, line: line)
    }

    func testReceiptCannotBeReplayedOrAttachedToAnotherAction() throws {
        func outcome(_ method: SkydiveSubmissionMethod?, bytes: Int = 4) -> SkydiveInjectionResult {
            SkydiveInjectionResult(succeeded: true, latencyMs: 0, verificationPassed: true,
                                   injectedByteCount: bytes, deliveryMethod: .axValue, submissionMethod: method)
        }
        let missing = SkydiveReceiptObservation()
        missing.interrupt()
        missing.acceptedWrite()
        XCTAssertThrowsError(try missing.beginSubmission())
        missing.submitted(.axPress, method: .axValue, byteCount: 4)
        XCTAssertFalse(missing.consume(outcome(.axPress)))
        for result in [outcome(nil), outcome(.targetedReturn), outcome(.axPress, bytes: 3), outcome(.axPress)] {
            let token = SkydiveReceiptObservation()
            token.acceptedWrite()
            try token.beginSubmission()
            token.submitted(.axPress, method: .axValue, byteCount: 4)
            token.interrupt()
            XCTAssertEqual(token.consume(result), result == outcome(.axPress))
            XCTAssertFalse(token.consume(outcome(.axPress)))
        }
    }

    func testInterruptedWriteAndInFlightActionHaveDifferentOutcomes() throws {
        let written = SkydiveReceiptObservation()
        XCTAssertFalse(written.observeVoiceCapture())
        written.acceptedWrite()
        XCTAssertEqual(written.interrupt(), .afterWrite)
        XCTAssertNil(written.interrupt())
        XCTAssertThrowsError(try written.beginSubmission())
        let sending = SkydiveReceiptObservation()
        sending.acceptedWrite()
        try sending.beginSubmission()
        XCTAssertThrowsError(try sending.beginSubmission())
        XCTAssertNil(sending.interrupt())
        sending.submitted(.targetedReturn, method: .axValue, byteCount: 4)
        let result = SkydiveInjectionResult(
            succeeded: true, latencyMs: 0, verificationPassed: true,
            injectedByteCount: 4, deliveryMethod: .axValue, submissionMethod: .targetedReturn
        )
        XCTAssertTrue(sending.consume(result))
        XCTAssertFalse(sending.consume(result))
    }

    func testBlockedExpansionKeepsOnlyTheReasonAndCanBeCleared() async throws {
        let mic = TestMicrophone()
        let fixture = Fixture()
        await fixture.services.failNextExpansion()
        try await fixture.gate.start(audioSource: mic)
        _ = await fixture.gate.evaluateSegment(Self.segment)
        let snapshot = await fixture.gate.currentSnapshot()
        assertAnonymousFailure(snapshot.recentEvents, "无法确认唯一的语音展开按钮，未发送")
        let id = try XCTUnwrap(snapshot.unsentCommandEventID)
        XCTAssertEqual(id, snapshot.lastEvent?.id)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self).contains("sentence 1"))
        let commands = await fixture.services.commands
        XCTAssertTrue(commands.isEmpty)
        await fixture.gate.clearEvents()
        let cleared = await fixture.gate.currentSnapshot()
        XCTAssertTrue(cleared.recentEvents.isEmpty)
        XCTAssertNil(cleared.unsentCommandEventID)
        let old = await fixture.gate.takeUnsentCommand(for: id)
        XCTAssertNil(old)
        await fixture.gate.stop()
    }

    func testUnsentCommandCanBeTakenOnceOnlyForTheLatestMatchingFailure() async throws {
        let fixture = Fixture()
        let gate = fixture.gate
        try await gate.start(audioSource: TestMicrophone())
        await fixture.services.failNextExpansion()
        _ = await gate.evaluateSegment(Self.segment)
        let first = await gate.currentSnapshot()
        let oldID = try XCTUnwrap(first.unsentCommandEventID)
        await fixture.services.failNextExpansion()
        _ = await gate.evaluateSegment(Self.segment)
        let second = await gate.currentSnapshot()
        let newID = try XCTUnwrap(second.unsentCommandEventID)
        XCTAssertNotEqual(oldID, newID)
        await gate.expireUnsentCommand(oldID, now: .now + .seconds(121))
        let stale = await gate.takeUnsentCommand(for: oldID)
        let text = await gate.takeUnsentCommand(for: newID)
        let consumed = await gate.takeUnsentCommand(for: newID)
        XCTAssertNil(stale)
        XCTAssertEqual(text, "sentence 2")
        XCTAssertNil(consumed)
        let final = await gate.currentSnapshot()
        XCTAssertNil(final.unsentCommandEventID)
        XCTAssertTrue(final.recentEvents.allSatisfy { $0.transcript.isEmpty && $0.decision == nil })
        await gate.stop()
    }

    func testIdleBarFailuresOnlyOfferNewCommandNeverReplayUnconfirmedSubmission() async throws {
        let mic = TestMicrophone()
        let editor = ReceiptEditor(mic: mic)
        let fixture = Fixture(editor: editor)
        let gate = fixture.gate
        try await gate.start(audioSource: mic)
        let uncertain = await gate.evaluateSegment(Self.segment)
        XCTAssertEqual(uncertain?.injectionResult?.succeeded, false)
        XCTAssertEqual(uncertain?.injectionResult?.submissionMethod, .targetedReturn)
        let first = await gate.currentSnapshot()
        XCTAssertNil(first.unsentCommandEventID)
        await fixture.services.setState(.visible)
        let cases: [(SkydiveBridgeError, Services.FailureStage)] = [
            (SkydiveIdleBar.draft, .preflight), (SkydiveIdleBar.unavailable, .preflight),
            (SkydiveIdleBar.revealFailed, .reveal),
            (SkydiveIdleBar.voicePending, .voiceRequest), (SkydiveIdleBar.voiceChanged, .voiceRequest),
            (SkydiveIdleBar.focusUnavailable, .voiceRequest),
            (SkydiveIdleBar.voiceTimeout, .connectionTimeout)
        ]
        for (index, item) in cases.enumerated() {
            let (error, stage) = item
            await fixture.services.failNextDelivery(error, at: stage)
            let event = await gate.evaluateSegment(SpeechSegment(samples: [0.2]))
            let failure = try XCTUnwrap(event)
            assertAnonymousFailure([failure], try XCTUnwrap(error.errorDescription))
            let copy = await gate.takeUnsentCommand(for: failure.id)
            XCTAssertEqual(copy, "sentence \(index + 2)")
            let duplicate = await gate.takeUnsentCommand(for: failure.id)
            XCTAssertNil(duplicate)
            XCTAssertEqual(editor.writes, 1)
            XCTAssertEqual(editor.actions, 1)
            XCTAssertEqual(editor.value, "sentence 1")
        }
        await gate.stop()
    }

    func testVoiceTakeoverAmbiguityAndAttemptedWritesNeverOfferManualRecovery() async throws {
        let fixture = Fixture()
        let gate = fixture.gate
        await fixture.services.setState(.visible)
        try await gate.start(audioSource: TestMicrophone())
        let failures: [(SkydiveBridgeError, Services.FailureStage)] = [
            (SkydiveIdleBar.userControl, .voiceRequest),
            (SkydiveIdleBar.otherWindow, .voiceRequest),
            (SkydiveIdleBar.taskActive, .voiceRequest),
            (SkydiveIdleBar.outputActive, .voiceRequest),
            (SkydiveIdleBar.controlConflict, .voiceRequest),
            (SkydiveIdleBar.waitTimeout(.editor, history: [.backdrop]), .voiceRequest),
            (SkydiveIdleBar.voiceChanged, .writeAttempt)
        ]
        for (error, stage) in failures {
            await fixture.services.failNextDelivery(error, at: stage)
            let result = await gate.evaluateSegment(Self.segment)
            let event = try XCTUnwrap(result)
            assertAnonymousFailure([event], try XCTUnwrap(error.errorDescription))
            let snapshot = await gate.currentSnapshot()
            XCTAssertNil(snapshot.unsentCommandEventID)
            let copy = await gate.takeUnsentCommand(for: event.id)
            XCTAssertNil(copy)
        }
        let submissions = await fixture.services.commands
        XCTAssertTrue(submissions.isEmpty)
        await gate.stop()
    }

    func testLateIdleBarErrorCannotOfferCopyAfterAnActualSubmission() async throws {
        let mic = TestMicrophone()
        let editor = ReceiptEditor(mic: mic)
        editor.confirm()
        let fixture = Fixture(editor: editor)
        await fixture.services.failNextDelivery(SkydiveIdleBar.voiceChanged, at: .submitted)
        try await fixture.gate.start(audioSource: mic)
        let event = await fixture.gate.evaluateSegment(Self.segment)
        let id = try XCTUnwrap(event?.id)
        let snapshot = await fixture.gate.currentSnapshot()
        XCTAssertNil(snapshot.unsentCommandEventID)
        let recovered = await fixture.gate.takeUnsentCommand(for: id)
        XCTAssertNil(recovered)
        XCTAssertEqual(editor.writes, 1)
        XCTAssertEqual(editor.actions, 1)
        await fixture.gate.stop()
    }

    func testUnsentCommandIsDiscardedOnExpiryPauseStopOrMicrophoneInterruption() async throws {
        enum End: CaseIterable { case expiry, pause, stop, interruption }
        for end in End.allCases {
            let mic = TestMicrophone()
            let fixture = Fixture()
            let gate = fixture.gate
            try await gate.start(audioSource: mic)
            await fixture.services.failNextExpansion()
            _ = await gate.evaluateSegment(Self.segment)
            let before = await gate.currentSnapshot()
            let id = try XCTUnwrap(before.unsentCommandEventID)
            switch end {
            case .expiry: await gate.expireUnsentCommand(id, now: .now + .seconds(121))
            case .pause: await gate.pause()
            case .stop: await gate.stop()
            case .interruption:
                mic.setActivity(.busy)
                try await eventually { await gate.currentSnapshot().status == .microphoneBusy }
            }
            let after = await gate.currentSnapshot()
            XCTAssertNil(after.unsentCommandEventID)
            let text = await gate.takeUnsentCommand(for: id)
            XCTAssertNil(text)
            await gate.stop()
        }
    }

    func testWriteAttemptSubmissionAndCancellationNeverOfferRecovery() throws {
        let scope = SkydiveReceiptObservation()
        XCTAssertTrue(scope.failedBeforeWrite)
        scope.beginWriteAttempt()
        XCTAssertFalse(scope.failedBeforeWrite)
        scope.acceptedWrite()
        XCTAssertFalse(scope.failedBeforeWrite)
        try scope.beginSubmission()
        XCTAssertFalse(scope.failedBeforeWrite)
        let cancelled = SkydiveReceiptObservation()
        cancelled.interrupt()
        XCTAssertFalse(cancelled.failedBeforeWrite)
    }

    func testOnlySubmittedActionCanFinishItsReadOnlyReceiptDuringMicrophoneHold() async throws {
        for confirmed in [true, false] {
            let mic = TestMicrophone()
            let editor = ReceiptEditor(mic: mic, method: confirmed ? .axPress : .targetedReturn)
            let gate = Fixture(autoPause: true, editor: editor).gate
            try await gate.start(audioSource: mic)
            await mic.emit(Self.tone)
            await mic.emit(Self.silence)
            try await eventually { editor.reads > 0 }
            let oldTask = await gate.captureTask
            mic.setActivity(.busy)
            try await eventually { await gate.currentSnapshot().status == .microphoneBusy }
            try await eventually { await mic.stops > 0 }
            if confirmed {
                editor.confirm()
            } else {
                mic.setActivity(.idle)
                try await Task.sleep(for: .milliseconds(430))
                let starts = await mic.starts
                XCTAssertEqual(starts, 1)
            }
            await oldTask?.value
            let snapshot = await gate.currentSnapshot()
            XCTAssertEqual(snapshot.status, .microphoneBusy)
            XCTAssertEqual(snapshot.recentEvents.map(\.injected), [confirmed])
            XCTAssertEqual(snapshot.lastEvent?.injectionResult?.submissionMethod, editor.method)
            XCTAssertEqual(editor.writes, 1)
            XCTAssertEqual(editor.actions, 1)
            XCTAssertGreaterThan(editor.reads, 1)
            mic.setActivity(.idle)
            try await eventually { await gate.currentSnapshot().status == .listening }
            await gate.stop()
        }
    }

    func testStopPauseAndClearInvalidateAReceiptAlreadyBeingObserved() async throws {
        for operation in ["stop", "pause", "clear"] {
            let mic = TestMicrophone()
            let editor = ReceiptEditor(mic: mic)
            let gate = Fixture(editor: editor).gate
            try await gate.start(audioSource: mic)
            await mic.emit(Self.tone)
            await mic.emit(Self.silence)
            try await eventually { editor.reads > 0 }
            let oldTask = await gate.captureTask
            mic.setActivity(.busy)
            try await eventually { await gate.currentSnapshot().status == .microphoneBusy }
            switch operation {
            case "stop": await gate.stop()
            case "pause": await gate.pause()
            default: await gate.clearEvents()
            }
            editor.confirm()
            await oldTask?.value
            let snapshot = await gate.currentSnapshot()
            XCTAssertEqual(snapshot.status, operation == "stop" ? .idle : (operation == "pause" ? .paused : .microphoneBusy))
            XCTAssertTrue(snapshot.recentEvents.isEmpty)
            XCTAssertEqual(editor.actions, 1)
            await gate.stop()
        }
    }

    func testReacquiringMicDuringDelayedRestartCannotCloseTheNextSession() async throws {
        let mic = TestMicrophone(.busy)
        let fixture = Fixture()
        let gate = fixture.gate
        try await gate.start(audioSource: mic)
        let permission = Latch()
        await mic.delayNextStart(until: permission)
        mic.setActivity(.idle, notify: false)
        await gate.handleInputActivity(.idle)
        let oldStart = await gate.microphoneResumeTask
        try await eventually { await permission.waiting }
        mic.setActivity(.busy)
        mic.setActivity(.idle)
        try await eventually { await gate.currentSnapshot().status == .listening }
        await permission.open()
        await oldStart?.value
        let starts = await mic.starts
        XCTAssertEqual(starts, 2)
        await mic.emit(Self.tone)
        await mic.emit(Self.silence)
        try await eventually { await fixture.services.commands.count == 1 }
        await gate.stop()
    }

    func testPauseAndStopWhileReopeningReleaseTheEngineAndRespectTheUserChoice() async throws {
        for shouldStop in [true, false] {
            let mic = TestMicrophone(.busy)
            let fixture = Fixture()
            let gate = fixture.gate
            try await gate.start(audioSource: mic)
            let opening = Latch()
            await mic.delayNextStart(until: opening)
            mic.setActivity(.idle, notify: false)
            await gate.handleInputActivity(.idle)
            let interruptedStart = await gate.microphoneResumeTask
            try await eventually { await opening.waiting }

            if shouldStop {
                await gate.stop()
            } else {
                await gate.pause()
            }
            await opening.open()
            await interruptedStart?.value
            let snapshot = await gate.currentSnapshot()
            let capturing = await mic.isCapturing
            XCTAssertEqual(snapshot.status, shouldStop ? .idle : .paused)
            XCTAssertFalse(capturing)
            await gate.resume()
            if shouldStop {
                let stopped = await gate.currentSnapshot()
                XCTAssertEqual(stopped.status, .idle)
            } else {
                try await eventually { await gate.currentSnapshot().status == .listening }
                await mic.emit(Self.tone)
                await mic.emit(Self.silence)
                try await eventually { await fixture.services.commands.count == 1 }
                await gate.stop()
            }
        }
    }

    func testStartFailureFromConcurrentAcquisitionKeepsObserverArmed() async throws {
        let mic = TestMicrophone()
        let gate = Fixture().gate
        await mic.simulateDeviceBusyOnNextStart()
        try await gate.start(audioSource: mic)
        let held = await gate.currentSnapshot()
        XCTAssertEqual(held.status, .microphoneBusy)
        mic.setActivity(.idle)
        try await eventually { await gate.currentSnapshot().status == .listening }
        let starts = await mic.starts
        XCTAssertEqual(starts, 2)
        await gate.stop()
    }

    func testSuccessiveInterruptionsResumeOncePerRelease() async throws {
        let mic = TestMicrophone()
        let gate = Fixture().gate
        try await gate.start(audioSource: mic)
        for activity in [CoreAudioInputActivity.busy, .targetOnly, .busy] {
            mic.setActivity(activity)
            mic.setActivity(activity)
            try await eventually { await gate.currentSnapshot().status == .microphoneBusy }
            mic.setActivity(.idle)
            mic.setActivity(.idle)
            try await eventually { await gate.currentSnapshot().status == .listening }
        }
        let starts = await mic.starts
        XCTAssertEqual(starts, 4)
        await gate.stop()
    }

    func testLateExternalVADResultCannotEraseSpeechFromResumedCapture() async throws {
        let latch = Latch()
        let vad = VoiceActivityDetector(config: Fixture.vad) { _ in
            await latch.wait()
            return true
        }
        _ = try await vad.process(Self.tone)
        let previous = Task { try await vad.process(Self.silence) }
        try await eventually { await latch.waiting }
        await vad.reset()
        _ = try await vad.process(Self.tone)
        await latch.open()
        _ = try await previous.value
        let current = try await vad.process(Self.silence)
        XCTAssertEqual(current.completedSegment?.samples.count, 1_024)
    }

    private static let segment = SpeechSegment(samples: [0.2])
    private static var tone: AudioFrame {
        AudioFrame(samples: (0..<512).map { $0 % 32 < 16 ? 0.25 : -0.25 }, capturedAt: Date())
    }
    private static var silence: AudioFrame {
        AudioFrame(samples: Array(repeating: 0, count: 512), capturedAt: Date())
    }
}

private struct TestTimeout: Error {}

private actor ActivityRecorder {
    private(set) var last: CoreAudioInputActivity?
    func record(_ value: CoreAudioInputActivity) { last = value }
}

private func eventually(
    file: StaticString = #filePath, line: UInt = #line, _ predicate: () async -> Bool
) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !(await predicate()) {
        guard ContinuousClock.now < deadline else {
            XCTFail("Timed out waiting for the microphone pipeline", file: file, line: line)
            throw TestTimeout()
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}

private final class AudioClient: AudioHardwareProcess, @unchecked Sendable {
    private let processID: pid_t
    private let bundle: String?
    private let input: Bool?
    private let output: Bool
    private let deviceCount: Int?

    init(pid: pid_t = getpid() + 1, bundle: String? = nil, runningInput: Bool? = true,
         output: Bool = false, inputDeviceCount: Int? = 1) {
        processID = pid
        self.bundle = bundle
        input = runningInput
        self.output = output
        deviceCount = inputDeviceCount
        super.init(id: AudioObjectID(kAudioObjectUnknown))
    }

    override var pid: pid_t { processID }
    override var bundleID: String? { bundle }
    override var isRunningInput: Bool {
        get throws {
            guard let input else { throw CocoaError(.fileReadUnknown) }
            return input
        }
    }
    override var isRunningOutput: Bool { input == false || output }
    override func propertyDataSize(address: AudioObjectPropertyAddress, qualifier: Data? = nil) throws -> Int {
        XCTAssertEqual(address.mSelector, kAudioProcessPropertyDevices)
        XCTAssertEqual(address.mScope, kAudioObjectPropertyScopeInput)
        guard let deviceCount else { throw CocoaError(.fileReadUnknown) }
        return deviceCount * MemoryLayout<AudioDeviceID>.size
    }
}

private actor TestMicrophone: MonitoredMicrophoneSource {
    nonisolated let sourceName = "synthetic microphone"
    nonisolated let sampleRate = 16_000
    nonisolated private let activity: Mutex<CoreAudioInputActivity>
    nonisolated private let updates = AsyncStream<CoreAudioInputActivity>.makeStream()
    private var frames: AsyncThrowingStream<AudioFrame, Error>.Continuation?
    var isCapturing: Bool { frames != nil }
    private var startLatch: Latch?
    private var failStart = false
    private(set) var starts = 0
    private(set) var stops = 0

    init(_ initial: CoreAudioInputActivity = .idle) { activity = Mutex(initial) }

    nonisolated func inputActivity() -> CoreAudioInputActivity { activity.withLock { $0 } }
    nonisolated func inputActivityUpdates(targetBundleIDs: Set<String>) -> AsyncStream<CoreAudioInputActivity> {
        updates.stream
    }

    nonisolated func setActivity(_ state: CoreAudioInputActivity, notify: Bool = true) {
        activity.withLock { $0 = state }
        if notify { updates.continuation.yield(state) }
    }

    func delayNextStart(until latch: Latch) { startLatch = latch }
    func simulateDeviceBusyOnNextStart() { failStart = true }

    func start() async throws -> AsyncThrowingStream<AudioFrame, Error> {
        starts += 1
        if failStart {
            failStart = false
            setActivity(.busy, notify: false)
            throw AudioCaptureError.engineStartFailed("in use")
        }
        let pair = AsyncThrowingStream<AudioFrame, Error>.makeStream()
        frames = pair.continuation
        let latch = startLatch
        startLatch = nil
        await latch?.wait()
        return pair.stream
    }

    func emit(_ frame: AudioFrame) { frames?.yield(frame) }

    func stop() async {
        stops += 1
        frames?.finish()
        frames = nil
    }
}

private enum Stage { case asr, decision, delivery }

/// A deliberately non-cancellable suspended provider.
private actor Latch {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    var waiting: Bool { continuation != nil }

    func wait() async {
        if !opened { await withCheckedContinuation { continuation = $0 } }
    }

    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}

/// Drive the production submission and receipt loops without GUI or audio I/O.
private final class ReceiptEditor: SkydiveCommandEditor, Sendable {
    private struct State {
        var value = ""
        var writes = 0
        var actions = 0
        var reads = 0
        var confirmed = false
    }
    private let state = Mutex(State())
    private let mic: TestMicrophone
    private let preparing: Latch?
    private let voice: Bool
    private let writing: Latch?
    let method: SkydiveSubmissionMethod

    init(mic: TestMicrophone, method: SkydiveSubmissionMethod = .targetedReturn,
         preparing: Latch? = nil, voice: Bool = false, writing: Latch? = nil) {
        self.mic = mic
        self.method = method
        self.preparing = preparing
        self.voice = voice
        self.writing = writing
    }

    var value: String? { state.withLock { $0.value } }
    var writes: Int { state.withLock { $0.writes } }
    var actions: Int { state.withLock { $0.actions } }
    var reads: Int { state.withLock { $0.reads } }
    func confirm() { state.withLock { $0.confirmed = true } }
    var readRejection: SkydiveSubmissionBlock { .unreadableText }
    var returnFocusBlock: SkydiveSubmissionBlock? { nil }
    var didConsumeText: Bool {
        state.withLock {
            $0.reads += 1
            return $0.confirmed
        }
    }

    func write(_ text: String, via method: SkydiveDeliveryMethod, beforeSetting: () throws -> Void) async throws -> Bool {
        try beforeSetting()
        state.withLock {
            $0.value = text
            $0.writes += 1
        }
        await writing?.wait()
        return true
    }

    func sendAction(returnState: SkydiveReturnState) -> Result<SkydiveSubmitAction, SkydiveSubmissionBlock> {
        guard method == .axPress || returnState == .ready else { return .failure(.sendMissing) }
        return .success { [self] expected, recheck in
            try recheck()
            guard expected == value else { throw SkydiveSubmissionBlock.changedText }
            try SkydiveReceiptObservation.current?.beginSubmission()
            state.withLock { $0.actions += 1 }
            return method
        }
    }

    func deliver(_ text: String, visible: Bool) async throws -> SkydiveInjectionResult {
        if let preparing {
            let operation = try XCTUnwrap(SkydiveReceiptObservation.current)
            if visible {
                XCTAssertTrue(operation.beginIdleVoicePreparation())
                XCTAssertFalse(operation.didBeginNewLaunch)
                XCTAssertTrue(operation.didRequestVoice)
            } else {
                try RealSkydiveBridge.beginPreparation(operation, initial: (.closed, 42), latest: (.closed, 42))
                XCTAssertTrue(operation.didBeginNewLaunch)
            }
            XCTAssertFalse(operation.beginVoicePreparation())
            await preparing.wait()
            guard operation.canPrepareVoice else { throw CancellationError() }
            if voice {
                try operation.authorizeVoiceDelivery()
            } else {
                operation.endVoicePreparation()
            }
        }
        let receipt = try await SkydiveCommandDelivery.send(
            text, to: self, timeout: .milliseconds(670), directOnly: true, allowFocusedReturn: true
        ) { [mic, voice] in
            try Task.checkCancellation()
            let input = mic.inputActivity()
            if voice {
                try RealSkydiveBridge.checkNewVoiceInput(
                    input, mode: .speaking, authorized: SkydiveReceiptObservation.current?.canPrepareVoice == true
                )
                return
            }
            guard input == .idle else { throw SkydiveSubmissionBlock.microphoneBusy }
        }
        return SkydiveInjectionResult(
            succeeded: receipt.confirmed, latencyMs: 0, verificationPassed: true,
            errorMessage: receipt.confirmed ? nil : "未确认", injectedByteCount: text.utf8.count,
            deliveryMethod: receipt.method, submissionMethod: receipt.submissionMethod
        )
    }
}

private struct Fixture {
    static let vad = VADConfig(minSpeechMs: 24, silenceHangoverMs: 24)
    let services: Services
    let decision: Decision
    let gate: VoiceGateCoordinator

    init(stage: Stage? = nil, latch: Latch? = nil, autoPause: Bool = false, routes: [DecisionRoute] = [],
         editor: ReceiptEditor? = nil) {
        var config = AppConfig.default
        config.vad = Self.vad
        config.autoPauseWhileSkydiveActive = autoPause
        config.skydive.cooldownAfterClosedSeconds = 0.05
        services = Services(asr: stage == .asr ? latch : nil, delivery: stage == .delivery ? latch : nil, editor: editor)
        decision = Decision(latch: stage == .decision ? latch : nil, routes: routes)
        gate = VoiceGateCoordinator(
            config: config, asrProvider: services, decisionProvider: decision,
            skydiveBridge: services, foregroundAppProvider: { nil }
        )
    }
}

private actor Services: ASRProvider, SkydiveBridgeProtocol {
    nonisolated let providerName = "Test ASR"
    nonisolated let protocolKind: ASRProtocolKind = .openAIREST
    private let asr: Latch?
    private let delivery: Latch?
    private let editor: ReceiptEditor?
    private var beforeState: (@Sendable () -> Void)?
    enum FailureStage { case preflight, reveal, voiceRequest, connectionTimeout, writeAttempt, submitted }
    private var deliveryFailure: (error: SkydiveBridgeError, stage: FailureStage)?
    private var state: SkydiveState = .closed
    private(set) var stateChecks = 0
    private(set) var segments: [SpeechSegment] = []
    private(set) var commands: [String] = []

    init(asr: Latch?, delivery: Latch?, editor: ReceiptEditor?) {
        self.asr = asr
        self.delivery = delivery
        self.editor = editor
    }

    func transcribe(_ segment: SpeechSegment) async throws -> ASRResult {
        segments.append(segment)
        await asr?.wait()
        return ASRResult(text: "sentence \(segments.count)", latencyMs: 0, providerName: providerName)
    }

    func onNextStateCheck(_ action: @escaping @Sendable () -> Void) { beforeState = action }
    func setState(_ state: SkydiveState) { self.state = state }
    func failNextExpansion() { failNextDelivery(.expansionAmbiguous) }
    func failNextDelivery(_ error: SkydiveBridgeError, at stage: FailureStage = .preflight) {
        deliveryFailure = (error, stage)
    }
    func detectState() async -> SkydiveState {
        stateChecks += 1
        beforeState?()
        beforeState = nil
        return state
    }
    func diagnostics() async -> SkydiveDiagnostics {
        SkydiveDiagnostics(isInstalled: true, accessibilityGranted: true, microphoneGranted: true, state: state)
    }
    func wake() async throws {}
    func stopSession() async throws {}
    func injectCommand(_ text: String) async throws -> SkydiveInjectionResult {
        let failure = deliveryFailure
        deliveryFailure = nil
        if let failure, failure.stage != .submitted {
            if failure.stage == .reveal {
                let scope = try XCTUnwrap(SkydiveReceiptObservation.current)
                XCTAssertTrue(scope.beginIdleBarReveal())
            }
            if failure.stage == .voiceRequest || failure.stage == .connectionTimeout || failure.stage == .writeAttempt {
                let scope = try XCTUnwrap(SkydiveReceiptObservation.current)
                XCTAssertTrue(scope.beginIdleVoicePreparation())
                if failure.stage == .connectionTimeout {
                    scope.finishEmptyConnectionTimeout(now: try XCTUnwrap(scope.preparationDeadline))
                    scope.endVoicePreparation()
                }
                if failure.stage == .writeAttempt {
                    try scope.authorizeVoiceDelivery()
                    XCTAssertTrue(scope.beginWriteAttempt())
                }
            }
            throw failure.error
        }
        let preparing = delivery != nil && editor == nil ? SkydiveReceiptObservation.current : nil
        preparing?.beginVoicePreparation()
        await delivery?.wait()
        while preparing?.isVoiceCaptureRecent == true { try await Task.sleep(for: .milliseconds(20)) }
        preparing?.endVoicePreparation()
        if let editor {
            let receipt = try await editor.deliver(text, visible: state == .visible)
            if let failure { throw failure.error }
            return receipt
        }
        try Task.checkCancellation()
        commands.append(text)
        return SkydiveInjectionResult(succeeded: true, latencyMs: 1)
    }
}

private actor Decision: DecisionProvider {
    nonisolated let providerName = "Test Decision"
    nonisolated let protocolKind: DecisionProtocolKind = .openAIDecisions
    private let latch: Latch?
    private var routes: [DecisionRoute]
    private(set) var contexts: [DecisionContext] = []
    init(latch: Latch?, routes: [DecisionRoute]) { self.latch = latch; self.routes = routes }

    func decide(_ context: DecisionContext) async throws -> DecisionResult {
        contexts.append(context)
        await latch?.wait()
        return DecisionResult(
            route: routes.isEmpty ? .triggerSkydive : routes.removeFirst(),
            triggerProbability: 1, confidence: 1, cleanedCommand: "", latencyMs: 0, providerName: providerName
        )
    }
}
