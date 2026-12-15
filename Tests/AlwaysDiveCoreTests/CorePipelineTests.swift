import Foundation
import XCTest
@testable import AlwaysDiveCore

final class CorePipelineTests: XCTestCase {
    // MARK: - Audio & WAV Tests

    func testWAVEncoderRoundTripAndExtraChunks() throws {
        let sampleRate = 16_000
        let count = 1600
        let sine: [Float] = (0..<count).map { i in
            sinf(2.0 * Float.pi * 440.0 * Float(i) / Float(sampleRate)) * 0.4
        }

        let wav = WAVEncoder.encode(samples: sine, sampleRate: sampleRate, channels: 1)
        let decoded = try WAVEncoder.decode(wav)

        XCTAssertEqual(decoded.sampleRate, sampleRate)
        XCTAssertEqual(decoded.originalChannels, 1)
        XCTAssertEqual(decoded.bitsPerSample, 16)
        XCTAssertEqual(decoded.samples.count, count)
        for i in stride(from: 0, to: count, by: 50) {
            XCTAssertEqual(decoded.samples[i], sine[i], accuracy: 0.001)
        }

        // Verify extra RIFF subchunk (such as macOS afconvert FLLR) is skipped cleanly
        let fllrPayload = Data(repeating: 0x00, count: 12)
        var mutated = Data()
        mutated.append(wav.subdata(in: 0..<36)) // RIFF header + fmt chunk
        mutated.append(contentsOf: [0x46, 0x4C, 0x4C, 0x52]) // "FLLR"
        var fllrSize = UInt32(fllrPayload.count).littleEndian
        withUnsafeBytes(of: &fllrSize) { mutated.append(contentsOf: $0) }
        mutated.append(fllrPayload)
        mutated.append(wav.subdata(in: 36..<wav.count)) // data chunk
        // Update RIFF chunk size
        var newRiffSize = UInt32(mutated.count - 8).littleEndian
        withUnsafeBytes(of: &newRiffSize) { bytes in
            mutated.replaceSubrange(4..<8, with: bytes)
        }

        let decodedWithExtra = try WAVEncoder.decode(mutated)
        XCTAssertEqual(decodedWithExtra.samples.count, count)
        XCTAssertEqual(decodedWithExtra.samples[100], sine[100], accuracy: 0.001)

        // Verify 16 kHz -> 24 kHz linear resampling for OpenAI Realtime WS
        let segment = SpeechSegment(samples: sine, sampleRate: 16_000)
        let pcm24k = segment.resampledPCM16Data(to: 24_000)
        XCTAssertEqual(pcm24k.count, 2400 * 2)
    }

    func testAudioRingBufferPreRollOrdering() {
        var buffer = AudioRingBuffer(capacity: 4)
        buffer.append([1, 2])
        XCTAssertEqual(buffer.snapshot(), [1, 2])

        buffer.append([3, 4, 5])
        XCTAssertEqual(buffer.snapshot(), [2, 3, 4, 5])

        let drained = buffer.drain()
        XCTAssertEqual(drained, [2, 3, 4, 5])
        XCTAssertTrue(buffer.isEmpty)

        buffer.append([10, 11, 12, 13, 14, 15])
        XCTAssertEqual(buffer.snapshot(), [12, 13, 14, 15])
    }

    func testVoiceActivityDetectorPreservesPreRollAndSegmentsSpeech() async throws {
        let config = VADConfig(
            energyThresholdRMS: 0.02,
            adaptiveNoiseFloorMultiplier: 2.0,
            preRollMs: 300,
            minSpeechMs: 200,
            silenceHangoverMs: 320,
            maxSegmentMs: 5000
        )
        let vad = VoiceActivityDetector(config: config, sampleRate: 16_000)

        let silentFrameSamples = [Float](repeating: 0.0, count: 512) // 32 ms
        let toneSamples: [Float] = (0..<512).map { i in
            sinf(2.0 * Float.pi * 500.0 * Float(i) / 16_000.0) * 0.25
        }

        var segments: [SpeechSegment] = []

        // 400 ms leading silence
        for i in 0..<13 {
            let res = try await vad.process(AudioFrame(samples: silentFrameSamples, timestamp: Double(i) * 0.032))
            XCTAssertFalse(res.isSpeechActive)
            XCTAssertNil(res.completedSegment)
        }

        // 448 ms voiced speech (14 frames)
        for i in 0..<14 {
            let res = try await vad.process(AudioFrame(samples: toneSamples, timestamp: 0.5 + Double(i) * 0.032))
            XCTAssertTrue(res.isSpeechActive)
            if let seg = res.completedSegment {
                segments.append(seg)
            }
        }

        // 512 ms trailing silence (16 frames > 320 ms hangover)
        for i in 0..<16 {
            let res = try await vad.process(AudioFrame(samples: silentFrameSamples, timestamp: 1.0 + Double(i) * 0.032))
            if let seg = res.completedSegment {
                segments.append(seg)
            }
        }

        XCTAssertEqual(segments.count, 1)
        if let segment = segments.first {
            // Segment must include ~300 ms pre-roll + 448 ms speech + ~320 ms hangover
            XCTAssertGreaterThan(segment.durationSeconds, 0.95)
            XCTAssertEqual(segment.sampleRate, 16_000)
        }
    }

    func testVoiceActivityDetectorExternalSileroMultipartWireFormat() async throws {
        let recorder = VADRequestRecorder()
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MockVADURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        MockVADURLProtocol.setHandler { request in
            let bodyData = CorePipelineTests.extractBody(from: request)
            recorder.record(
                contentType: request.value(forHTTPHeaderField: "Content-Type") ?? "",
                body: bodyData
            )
            let url = request.url ?? URL(fileURLWithPath: "/")
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            ) else {
                throw URLError(.badServerResponse)
            }
            let payload = Data("{\"has_speech\": false, \"speech_ratio\": 0.0}".utf8)
            return (response, payload)
        }
        defer { MockVADURLProtocol.clearHandler() }

        let config = VADConfig(
            energyThresholdRMS: 0.02,
            adaptiveNoiseFloorMultiplier: 2.0,
            preRollMs: 100,
            minSpeechMs: 160,
            silenceHangoverMs: 160,
            maxSegmentMs: 5000,
            useExternalSileroVAD: true,
            sileroVADEndpoint: "http://127.0.0.1:8765/v1/vad",
            sileroSpeechThreshold: 0.65
        )
        let vad = VoiceActivityDetector(config: config, sampleRate: 16_000, session: session)

        let tone: [Float] = (0..<512).map { i in
            sinf(2.0 * Float.pi * 440.0 * Float(i) / 16_000.0) * 0.25
        }
        for i in 0..<8 {
            _ = try await vad.process(AudioFrame(samples: tone, timestamp: Double(i) * 0.032))
        }

        // Mock server returns has_speech = false, so flush must suppress the segment
        let segment = try await vad.flush()
        XCTAssertNil(segment)

        let captured = recorder.snapshot()
        XCTAssertEqual(captured.count, 1)
        let first = try XCTUnwrap(captured.first)
        XCTAssertTrue(first.contentType.hasPrefix("multipart/form-data; boundary="))
        let bodyLatin = String(decoding: first.body, as: UTF8.self)
        XCTAssertTrue(bodyLatin.contains("name=\"file\"; filename=\"segment.wav\""))
        XCTAssertTrue(bodyLatin.contains("Content-Type: audio/wav"))
        XCTAssertTrue(bodyLatin.contains("name=\"threshold\"\r\n\r\n0.650"))
        XCTAssertTrue(bodyLatin.contains("name=\"min_silence_duration\""))
        XCTAssertTrue(bodyLatin.contains("name=\"min_speech_duration\""))
        XCTAssertTrue(first.body.range(of: Data("RIFF".utf8)) != nil)
    }

    func testVoiceActivityDetectorBypassesSystemProxyForLoopbackURLs() throws {
        XCTAssertTrue(VoiceActivityDetector.isLoopbackHost("127.0.0.1"))
        XCTAssertTrue(VoiceActivityDetector.isLoopbackHost("localhost"))
        XCTAssertTrue(VoiceActivityDetector.isLoopbackHost("::1"))
        XCTAssertFalse(VoiceActivityDetector.isLoopbackHost("api.openai.com"))

        let loopbackURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/v1/vad"))
        let loopbackSession = VoiceActivityDetector.resolveSession(injected: nil, for: loopbackURL)
        let proxyDict = try XCTUnwrap(loopbackSession.configuration.connectionProxyDictionary)
        XCTAssertTrue(proxyDict.isEmpty)

        let remoteURL = try XCTUnwrap(URL(string: "https://example.com/v1/vad"))
        let remoteSession = VoiceActivityDetector.resolveSession(injected: nil, for: remoteURL)
        XCTAssertTrue(remoteSession === URLSession.shared)

        let injected = URLSession(configuration: .ephemeral)
        let resolvedInjected = VoiceActivityDetector.resolveSession(injected: injected, for: loopbackURL)
        XCTAssertTrue(resolvedInjected === injected)
    }

    func testFileAudioSourceDeterministicPlayback() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("alwaysdive-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let samples = makeSyntheticUtteranceSamples(
            leadingSilenceSeconds: 0.4,
            speechSeconds: 0.5,
            trailingSilenceSeconds: 0.5
        )
        let wav = WAVEncoder.encode(samples: samples, sampleRate: 16_000)
        try wav.write(to: tempURL)

        let source = FileAudioSource(
            fileURL: tempURL,
            sampleRate: 16_000,
            frameDurationMs: 32,
            paceMultiplier: 0.0,
            trailingSilenceMs: 400
        )

        let stream = try await source.start()
        var totalSamples = 0
        for try await frame in stream {
            XCTAssertEqual(frame.sampleRate, 16_000)
            totalSamples += frame.samples.count
        }
        XCTAssertEqual(totalSamples, samples.count + (400 * 16))
    }

    // MARK: - Config, Presets, and Secrets Tests

    func testLegacyConfigKeepsTextPreferenceUntilVoiceWithEditorIsExplicitlySelected() throws {
        var original = AppConfig.default
        original.enableGateOnLaunch = true
        original.skydive.wakeTimeoutMs = 2_250
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let legacy = try encoder.encode(original)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("\"voiceWithEditor\""))
        var decoded = try decoder.decode(AppConfig.self, from: legacy)
        XCTAssertEqual(decoded, original)
        XCTAssertNil(decoded.skydive.voiceWithEditor)
        XCTAssertFalse(decoded.skydive.prefersVoiceWithEditor)

        for enabled in [true, false] {
            for choice in [true, false] {
                decoded.skydive.autoSwitchFromVoiceMode = enabled
                decoded.skydive.voiceWithEditor = choice
                let restored = try decoder.decode(AppConfig.self, from: encoder.encode(decoded))
                XCTAssertEqual(restored, decoded)
                XCTAssertEqual(restored.skydive.prefersVoiceWithEditor, enabled && choice)
            }
        }
    }

    func testConfigStorePersistenceAndSecretIsolation() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alwaysdive-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = ConfigStore(fileURL: configURL)

        // Missing file returns default cleanly
        XCTAssertEqual(store.load(), AppConfig.default)

        var custom = AppConfig.localLightweight
        custom.audioInputDeviceUID = "BlackHole2ch_UID"
        custom.decision.triggerThreshold = 0.82
        custom.skydive.targetMode = .mock
        custom.skydive.bundleIdentifier = SkydiveTargetMode.mock.defaultBundleIdentifier

        try store.save(custom)
        let reloaded = try store.loadOrThrow()
        XCTAssertEqual(reloaded, custom)

        // Ensure JSON never contains secret key values
        let rawJSON = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertFalse(rawJSON.contains("sk-"))

        // Verify PresetCatalog coverage
        XCTAssertGreaterThanOrEqual(PresetCatalog.asrPresets.count, 14)
        XCTAssertGreaterThanOrEqual(PresetCatalog.decisionPresets.count, 10)
        XCTAssertNotNil(PresetCatalog.asrPreset(id: "local-sensevoice-small"))
        XCTAssertNotNil(PresetCatalog.asrPreset(id: "openai-gpt-transcribe"))
        XCTAssertNotNil(PresetCatalog.asrPreset(id: "volcengine-flash"))
        XCTAssertNotNil(PresetCatalog.decisionPreset(id: "openai-gpt-6-luna"))
        XCTAssertNotNil(PresetCatalog.decisionPreset(id: "local-qwen3.5-0.8b"))

        // Verify KeychainStore environment fallback without touching login Keychain
        let envStore = KeychainStore(
            environmentOnly: true,
            environment: ["OPENAI_API_KEY": "test-ephemeral-token"]
        )
        XCTAssertEqual(envStore.secret(for: "OPENAI_API_KEY"), "test-ephemeral-token")
        XCTAssertEqual(envStore.source(for: "OPENAI_API_KEY"), .environment)
        XCTAssertEqual(envStore.source(for: "GEMINI_API_KEY"), .missing)

        // Verify InMemorySecretStore
        let memStore = InMemorySecretStore()
        try memStore.setSecret("abc123", for: "TYPESAFE_API_KEY")
        XCTAssertEqual(memStore.secret(for: "TYPESAFE_API_KEY"), "abc123")
        try memStore.deleteSecret(for: "TYPESAFE_API_KEY")
        XCTAssertNil(memStore.secret(for: "TYPESAFE_API_KEY"))
    }

    // MARK: - VoiceGateCoordinator Pipeline Tests

    func testCoordinatorTriggerIgnoreAndThresholdEnforcement() async {
        let asr = StubASRProvider(responses: [
            "Hey Skydive, open Safari",
            "I told Sarah yesterday about the meeting",
            "Maybe open something",
        ])
        let decision = StubDecisionProvider(results: [
            DecisionResult(
                route: .triggerSkydive,
                triggerProbability: 0.94,
                confidence: 0.96,
                cleanedCommand: "open Safari",
                latencyMs: 42,
                providerName: "StubDecision"
            ),
            DecisionResult(
                route: .ignore,
                triggerProbability: 0.04,
                confidence: 0.98,
                cleanedCommand: "",
                latencyMs: 35,
                providerName: "StubDecision"
            ),
            DecisionResult(
                route: .triggerSkydive,
                triggerProbability: 0.62,
                confidence: 0.65,
                cleanedCommand: "Maybe open something",
                latencyMs: 38,
                providerName: "StubDecision"
            ),
        ])
        let skydive = StubSkydiveBridge(state: .closed)

        var config = AppConfig.default
        config.autoPauseWhileSkydiveActive = false
        config.decision.triggerThreshold = 0.75

        let coordinator = VoiceGateCoordinator(
            config: config,
            asrProvider: asr,
            decisionProvider: decision,
            skydiveBridge: skydive,
            foregroundAppProvider: { "Safari" }
        )

        let dummySegment = SpeechSegment(samples: [Float](repeating: 0.1, count: 1600), sampleRate: 16_000)

        let event1 = await coordinator.evaluateSegment(dummySegment, startMonitorOnInject: false)
        XCTAssertEqual(event1?.injected, true)
        XCTAssertEqual(event1?.decision?.route, .triggerSkydive)

        let event2 = await coordinator.evaluateSegment(dummySegment, startMonitorOnInject: false)
        XCTAssertEqual(event2?.injected, false)
        XCTAssertEqual(event2?.decision?.route, .ignore)

        let event3 = await coordinator.evaluateSegment(dummySegment, startMonitorOnInject: false)
        XCTAssertEqual(event3?.injected, false)
        XCTAssertEqual(event3?.note, "below_threshold")

        let injectedCommands = await skydive.injectedCommands
        XCTAssertEqual(injectedCommands, ["open Safari"])

        // Verify rolling context was passed into decision calls
        let recordedContexts = await decision.receivedContexts
        XCTAssertEqual(recordedContexts.count, 3)
        XCTAssertEqual(recordedContexts[0].foregroundAppName, "Safari")
        XCTAssertTrue(recordedContexts[2].recentTranscripts.contains("I told Sarah yesterday about the meeting"))
    }

    func testCoordinatorWaitMoreConcatenationAndExpiry() async throws {
        let asr = StubASRProvider(responses: [
            "帮我把浏览器里",
            "刚才那个PDF保存到桌面",
            "等一下",
            "明天天气怎么样",
        ])
        let decision = StubDecisionProvider(results: [
            DecisionResult(
                route: .waitMore,
                triggerProbability: 0.45,
                confidence: 0.80,
                cleanedCommand: "",
                latencyMs: 25,
                providerName: "StubDecision"
            ),
            DecisionResult(
                route: .triggerSkydive,
                triggerProbability: 0.91,
                confidence: 0.93,
                cleanedCommand: "",
                latencyMs: 30,
                providerName: "StubDecision"
            ),
            DecisionResult(
                route: .waitMore,
                triggerProbability: 0.40,
                confidence: 0.70,
                cleanedCommand: "",
                latencyMs: 20,
                providerName: "StubDecision"
            ),
            DecisionResult(
                route: .ignore,
                triggerProbability: 0.12,
                confidence: 0.88,
                cleanedCommand: "",
                latencyMs: 22,
                providerName: "StubDecision"
            ),
        ])
        let skydive = StubSkydiveBridge(state: .closed)

        var config = AppConfig.default
        config.autoPauseWhileSkydiveActive = false
        config.decision.waitMoreTimeoutSeconds = 0.25

        let coordinator = VoiceGateCoordinator(
            config: config,
            asrProvider: asr,
            decisionProvider: decision,
            skydiveBridge: skydive,
            foregroundAppProvider: { "Google Chrome" }
        )

        let seg = SpeechSegment(samples: [Float](repeating: 0.1, count: 1600), sampleRate: 16_000)

        let e1 = await coordinator.evaluateSegment(seg, startMonitorOnInject: false)
        XCTAssertEqual(e1?.note, "wait_more")
        XCTAssertEqual(e1?.injected, false)

        let e2 = await coordinator.evaluateSegment(seg, startMonitorOnInject: false)
        XCTAssertEqual(e2?.injected, true)
        XCTAssertEqual(e2?.transcript, "帮我把浏览器里刚才那个PDF保存到桌面")

        // Trigger a new wait_more and allow it to expire past 0.25s
        _ = await coordinator.evaluateSegment(seg, startMonitorOnInject: false)
        try await Task.sleep(nanoseconds: 350_000_000)
        let e4 = await coordinator.evaluateSegment(seg, startMonitorOnInject: false)
        XCTAssertEqual(e4?.transcript, "明天天气怎么样")

        let injected = await skydive.injectedCommands
        XCTAssertEqual(injected, ["帮我把浏览器里刚才那个PDF保存到桌面"])
        XCTAssertEqual(VoiceGateCoordinator.joinUtterances("Hey Skydive", "open Safari"), "Hey Skydive open Safari")
        XCTAssertEqual(VoiceGateCoordinator.joinUtterances("帮我打开", "浏览器"), "帮我打开浏览器")
    }

    func testWorkingSessionStillRunsDecisionButBlocksDeliveryAndSupportsDryRun() async throws {
        let asr = StubASRProvider(responses: ["Open Terminal"])
        let trigger = DecisionResult(
            route: .triggerSkydive, triggerProbability: 0.95, confidence: 0.95,
            cleanedCommand: "Open Terminal", latencyMs: 20, providerName: "StubDecision"
        )
        let decision = StubDecisionProvider(results: [trigger, trigger])
        let skydive = StubSkydiveBridge(state: .working)

        var config = AppConfig.default
        config.autoPauseWhileSkydiveActive = true

        let coordinator = VoiceGateCoordinator(
            config: config,
            asrProvider: asr,
            decisionProvider: decision,
            skydiveBridge: skydive,
            foregroundAppProvider: { "Terminal" }
        )

        let seg = SpeechSegment(samples: [Float](repeating: 0.1, count: 1600), sampleRate: 16_000)
        let skipped = await coordinator.evaluateSegment(seg, startMonitorOnInject: false)
        XCTAssertEqual(skipped?.injected, false)
        XCTAssertEqual(skipped?.transcript, "")
        XCTAssertEqual(skipped?.note, "inject_error: Skydive 正在使用，已跳过")
        let contexts = await decision.receivedContexts
        XCTAssertEqual(contexts.map(\.skydiveState), [.closed])
        let snapshot = await coordinator.currentSnapshot()
        XCTAssertEqual(snapshot.status, .idle)
        let injected = await skydive.injectedCommands
        XCTAssertTrue(injected.isEmpty)

        // Dry run works without injecting
        let dryResult = try await coordinator.dryRunDecision(transcript: "Open Terminal", foregroundAppName: "Finder")
        XCTAssertEqual(dryResult.route, .triggerSkydive)
        let injectedAfterDryRun = await skydive.injectedCommands
        XCTAssertTrue(injectedAfterDryRun.isEmpty)
    }

    func testRunUntilExhaustedEndToEndWithFileAudioSource() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("alwaysdive-e2e-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let samples = makeSyntheticUtteranceSamples(
            leadingSilenceSeconds: 0.4,
            speechSeconds: 0.5,
            trailingSilenceSeconds: 0.8
        )
        try WAVEncoder.encode(samples: samples, sampleRate: 16_000).write(to: tempURL)

        let asr = StubASRProvider(responses: ["Hey Skydive, summarize this page"])
        let decision = StubDecisionProvider(results: [
            DecisionResult(
                route: .triggerSkydive,
                triggerProbability: 0.96,
                confidence: 0.97,
                cleanedCommand: "summarize this page",
                latencyMs: 18,
                providerName: "StubDecision"
            ),
        ])
        let skydive = StubSkydiveBridge(state: .closed)

        var config = AppConfig.default
        config.vad.energyThresholdRMS = 0.02
        config.vad.silenceHangoverMs = 350

        let coordinator = VoiceGateCoordinator(
            config: config,
            asrProvider: asr,
            decisionProvider: decision,
            skydiveBridge: skydive,
            foregroundAppProvider: { "Safari" }
        )

        let source = FileAudioSource(fileURL: tempURL, paceMultiplier: 0.0, trailingSilenceMs: 500)
        let events = try await coordinator.runUntilExhausted(audioSource: source)

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].injected, true)
        let injected = await skydive.injectedCommands
        XCTAssertEqual(injected, ["summarize this page"])
    }

    func testCoordinatorStopMidASRCancelsCleanlyWithoutFakeError() async throws {
        let slowASR = SlowCancellableASRProvider()
        let decision = StubDecisionProvider(results: [])
        let skydive = StubSkydiveBridge(state: .closed)

        var config = AppConfig.default
        config.vad.energyThresholdRMS = 0.02
        config.vad.minSpeechMs = 128
        config.vad.silenceHangoverMs = 128

        let coordinator = VoiceGateCoordinator(
            config: config,
            asrProvider: slowASR,
            decisionProvider: decision,
            skydiveBridge: skydive,
            foregroundAppProvider: { "Finder" }
        )

        let source = BurstSpeechAudioSource()
        try await coordinator.start(audioSource: source)
        await slowASR.waitUntilStarted()

        // Stopping mid-ASR must transition cleanly to .idle without logging a fake asr_error
        await coordinator.stop()
        try await Task.sleep(nanoseconds: 50_000_000)

        let snapshot = await coordinator.currentSnapshot()
        XCTAssertEqual(snapshot.status, .idle)
        XCTAssertTrue(snapshot.recentEvents.isEmpty)
    }

    func testRunUntilExhaustedCleansUpOnThrow() async {
        let asr = StubASRProvider(responses: [])
        let decision = StubDecisionProvider(results: [])
        let skydive = StubSkydiveBridge(state: .closed)

        let coordinator = VoiceGateCoordinator(
            config: AppConfig.default,
            asrProvider: asr,
            decisionProvider: decision,
            skydiveBridge: skydive,
            foregroundAppProvider: { "Finder" }
        )

        let failingSource = FailingAudioSource()
        do {
            _ = try await coordinator.runUntilExhausted(audioSource: failingSource)
            XCTFail("Expected FailingAudioSource error")
        } catch {
            // Expected failure
        }

        let stopped = await failingSource.wasStopped
        let snapshot = await coordinator.currentSnapshot()
        XCTAssertTrue(stopped)
        XCTAssertEqual(snapshot.status, .idle)
    }

    func testWindowTransitionsDoNotDiscardSpeechOrRequireClosingThePanel() async {
        let asr = StubASRProvider(responses: ["First", "Second"])
        let decision = StubDecisionProvider(results: ["First", "Second"].map { text in
            DecisionResult(
                route: .triggerSkydive, triggerProbability: 0.96, confidence: 0.98,
                cleanedCommand: text, latencyMs: 12, providerName: "StubDecision"
            )
        })
        let skydive = MutableStubSkydiveBridge(state: .working)
        var config = AppConfig.default
        config.skydive.cooldownAfterClosedSeconds = 30
        let coordinator = VoiceGateCoordinator(
            config: config, asrProvider: asr, decisionProvider: decision,
            skydiveBridge: skydive, foregroundAppProvider: { "Safari" }
        )

        let began = Date()
        let first = await coordinator.evaluateSegment(SpeechSegment(samples: [0.1]))
        XCTAssertEqual(first?.injected, false)
        await skydive.setState(.visible)
        let second = await coordinator.evaluateSegment(SpeechSegment(samples: [0.1], startedAt: began))
        XCTAssertEqual(second?.injected, true)
        let contexts = await decision.receivedContexts
        XCTAssertEqual(contexts.map(\.skydiveState), [.closed, .closed])
        XCTAssertEqual(contexts.last?.recentTranscripts, [])
        let injected = await skydive.injectedCommands
        XCTAssertEqual(injected, ["Second"])
    }

    func testSameSpeechProducesIdenticalDecisionInputForAllLauncherStates() {
        let states: [SkydiveState] = [.closed, .visible, .working, .notRunning, .notInstalled]
        let prompts = states.map {
            DecisionPromptBuilder.buildStateText(context: .init(
                transcript: "打开日历", recentTranscripts: ["明天"], foregroundAppName: "Editor", skydiveState: $0
            ))
        }
        XCTAssertEqual(Set(prompts).count, 1)
        XCTAssertFalse(prompts[0].contains("session state"))
        XCTAssertTrue(prompts[0].contains("打开日历"))
    }

    func testSessionStateIsOnlySampledWhenRequested() async throws {
        let skydive = MutableStubSkydiveBridge(state: .working)
        let coordinator = VoiceGateCoordinator(
            config: .default, asrProvider: StubASRProvider(responses: []),
            decisionProvider: StubDecisionProvider(results: []),
            skydiveBridge: skydive, foregroundAppProvider: { nil }
        )
        try await coordinator.start(audioSource: SilentLiveAudioSource())
        let initial = await coordinator.currentSnapshot()
        XCTAssertEqual(initial.status, .listening)
        XCTAssertEqual(initial.skydiveState, .notInstalled)
        await coordinator.pause()
        await skydive.setState(.visible)
        await coordinator.resume()
        let resumed = await coordinator.currentSnapshot()
        XCTAssertEqual(resumed.status, .listening)
        XCTAssertEqual(resumed.skydiveState, .notInstalled)
        let diagnostic = await coordinator.refreshSkydiveState()
        XCTAssertEqual(diagnostic, .visible)
        await coordinator.stop()
    }

    func testCoordinatorDropsStaleLiveFramesCapturedInThePast() async {
        let asr = StubASRProvider(responses: ["Open Terminal"])
        let decision = StubDecisionProvider(results: [
            DecisionResult(
                route: .triggerSkydive,
                triggerProbability: 0.99,
                confidence: 0.99,
                cleanedCommand: "Open Terminal",
                latencyMs: 5,
                providerName: "StubDecision"
            ),
        ])
        let skydive = MutableStubSkydiveBridge(state: .closed)

        let coordinator = VoiceGateCoordinator(
            config: AppConfig.default,
            asrProvider: asr,
            decisionProvider: decision,
            skydiveBridge: skydive,
            foregroundAppProvider: { "Finder" }
        )

        let now = Date()
        let staleDropped = await coordinator.shouldDropLiveFrame(
            capturedAt: now.addingTimeInterval(-2.0),
            now: now
        )
        let freshDropped = await coordinator.shouldDropLiveFrame(
            capturedAt: now.addingTimeInterval(-0.05),
            now: now
        )
        XCTAssertTrue(staleDropped)
        XCTAssertFalse(freshDropped)
    }

    // MARK: - Helpers & Test Doubles

    static func extractBody(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 {
                data.append(buffer, count: count)
            } else {
                break
            }
        }
        return data
    }

    private func makeSyntheticUtteranceSamples(
        leadingSilenceSeconds: Double,
        speechSeconds: Double,
        trailingSilenceSeconds: Double,
        sampleRate: Int = 16_000
    ) -> [Float] {
        let lead = [Float](repeating: 0, count: Int(leadingSilenceSeconds * Double(sampleRate)))
        let speechCount = Int(speechSeconds * Double(sampleRate))
        let speech: [Float] = (0..<speechCount).map { i in
            sinf(2.0 * Float.pi * 440.0 * Float(i) / Float(sampleRate)) * 0.3
        }
        let trail = [Float](repeating: 0, count: Int(trailingSilenceSeconds * Double(sampleRate)))
        return lead + speech + trail
    }
}

private actor StubASRProvider: ASRProvider {
    nonisolated let providerName: String = "StubASR"
    nonisolated let protocolKind: ASRProtocolKind = .openAIREST
    private var queue: [String]

    init(responses: [String]) {
        self.queue = responses
    }

    func transcribe(_ segment: SpeechSegment) async throws -> ASRResult {
        let next = queue.isEmpty ? "" : queue.removeFirst()
        return ASRResult(
            text: next,
            language: "en",
            latencyMs: 15,
            audioTags: [],
            providerName: providerName
        )
    }
}

private actor StubDecisionProvider: DecisionProvider {
    nonisolated let providerName: String = "StubDecision"
    nonisolated let protocolKind: DecisionProtocolKind = .openAIDecisions
    private var queue: [DecisionResult]
    private(set) var receivedContexts: [DecisionContext] = []

    init(results: [DecisionResult]) {
        self.queue = results
    }

    func decide(_ context: DecisionContext) async throws -> DecisionResult {
        receivedContexts.append(context)
        if queue.isEmpty {
            return DecisionResult(
                route: .ignore,
                triggerProbability: 0,
                confidence: 1,
                cleanedCommand: "",
                latencyMs: 5,
                providerName: providerName
            )
        }
        return queue.removeFirst()
    }
}

private actor StubSkydiveBridge: SkydiveBridgeProtocol {
    private var state: SkydiveState
    private(set) var injectedCommands: [String] = []

    init(state: SkydiveState) {
        self.state = state
    }

    func detectState() async -> SkydiveState {
        state
    }

    func diagnostics() async -> SkydiveDiagnostics {
        SkydiveDiagnostics(
            isInstalled: true,
            appPath: "/Applications/MockSkydive.app",
            pid: 9999,
            launcherInputSetting: "text",
            opensWithVoiceSetting: false,
            onboardingStep: "complete",
            accessibilityGranted: true,
            microphoneGranted: true,
            coreAudioInputActive: false,
            coreAudioOutputActive: false,
            bundleIdentifier: SkydiveTargetMode.mock.defaultBundleIdentifier,
            state: state
        )
    }

    func wake() async throws {}

    func injectCommand(_ text: String) async throws -> SkydiveInjectionResult {
        injectedCommands.append(text)
        return SkydiveInjectionResult(
            succeeded: true,
            latencyMs: 25,
            switchedFromVoiceMode: false,
            verificationPassed: true,
            injectedByteCount: text.utf8.count
        )
    }

    func stopSession() async throws {
        state = .closed
    }
}

private final class VADRequestRecorder: @unchecked Sendable {
    struct Entry: Sendable {
        let contentType: String
        let body: Data
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    func record(contentType: String, body: Data) {
        lock.lock()
        entries.append(Entry(contentType: contentType, body: body))
        lock.unlock()
    }

    func snapshot() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

private final class MockVADURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    static func setHandler(_ block: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.lock()
        handler = block
        lock.unlock()
    }

    static func clearHandler() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let activeHandler = Self.handler
        Self.lock.unlock()

        guard let activeHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try activeHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private actor SlowCancellableASRProvider: ASRProvider {
    nonisolated let providerName: String = "SlowASR"
    nonisolated let protocolKind: ASRProtocolKind = .openAIREST
    private var started = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func transcribe(_ segment: SpeechSegment) async throws -> ASRResult {
        started = true
        for waiter in waiters {
            waiter.resume()
        }
        waiters.removeAll()
        try await Task.sleep(nanoseconds: 5_000_000_000)
        return ASRResult(text: "late", latencyMs: 5000, providerName: providerName)
    }
}

private actor BurstSpeechAudioSource: AudioSourceProtocol {
    nonisolated let sourceName: String = "BurstSpeech"
    nonisolated let sampleRate: Int = 16_000
    private var task: Task<Void, Never>?

    func start() async throws -> AsyncThrowingStream<AudioFrame, Error> {
        let (stream, continuation) = AsyncThrowingStream<AudioFrame, Error>.makeStream()
        let tone: [Float] = (0..<512).map { i in
            sinf(2.0 * Float.pi * 440.0 * Float(i) / 16_000.0) * 0.3
        }
        let silence = [Float](repeating: 0, count: 512)

        task = Task {
            for i in 0..<6 {
                continuation.yield(AudioFrame(samples: tone, timestamp: Double(i) * 0.032, sourceTag: "burst"))
            }
            for i in 0..<8 {
                continuation.yield(AudioFrame(samples: silence, timestamp: 0.2 + Double(i) * 0.032, sourceTag: "burst"))
            }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            continuation.finish()
        }
        return stream
    }

    func stop() async {
        task?.cancel()
        task = nil
    }
}

private actor FailingAudioSource: AudioSourceProtocol {
    nonisolated let sourceName: String = "FailingSource"
    nonisolated let sampleRate: Int = 16_000
    private(set) var wasStopped = false

    func start() async throws -> AsyncThrowingStream<AudioFrame, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: AudioCaptureError.invalidHardwareFormat)
        }
    }

    func stop() async {
        wasStopped = true
    }
}

private actor MutableStubSkydiveBridge: SkydiveBridgeProtocol {
    private var state: SkydiveState
    private(set) var injectedCommands: [String] = []

    init(state: SkydiveState) {
        self.state = state
    }

    func setState(_ newState: SkydiveState) {
        state = newState
    }

    func detectState() async -> SkydiveState { state }

    func diagnostics() async -> SkydiveDiagnostics {
        SkydiveDiagnostics(
            isInstalled: true,
            accessibilityGranted: true,
            microphoneGranted: true,
            bundleIdentifier: SkydiveTargetMode.mock.defaultBundleIdentifier,
            state: state
        )
    }

    func wake() async throws {}

    func injectCommand(_ text: String) async throws -> SkydiveInjectionResult {
        injectedCommands.append(text)
        return SkydiveInjectionResult(
            succeeded: true,
            latencyMs: 10,
            verificationPassed: true,
            injectedByteCount: text.utf8.count
        )
    }

    func stopSession() async throws {
        state = .closed
    }
}

private actor SilentLiveAudioSource: AudioSourceProtocol {
    nonisolated let sourceName: String = "SilentLive"
    nonisolated let sampleRate: Int = 16_000
    private var task: Task<Void, Never>?

    func start() async throws -> AsyncThrowingStream<AudioFrame, Error> {
        let (stream, continuation) = AsyncThrowingStream<AudioFrame, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(16)
        )
        let silence = [Float](repeating: 0, count: 512)
        task = Task {
            var idx = 0
            while !Task.isCancelled {
                continuation.yield(
                    AudioFrame(
                        samples: silence,
                        sampleRate: 16_000,
                        timestamp: Double(idx) * 0.032,
                        capturedAt: Date(),
                        sourceTag: "silent-live"
                    )
                )
                idx += 1
                try? await Task.sleep(nanoseconds: 32_000_000)
            }
            continuation.finish()
        }
        return stream
    }

    func stop() async {
        task?.cancel()
        task = nil
    }
}
