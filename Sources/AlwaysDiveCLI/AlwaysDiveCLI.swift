import AlwaysDiveCore
import Foundation

@main
struct AlwaysDiveCLI {
    static func main() async {
        let parsed = CLIArguments.parse(CommandLine.arguments)
        guard let command = parsed.command, command != "help", !parsed.hasFlag("help") else {
            CLISupport.printUsage()
            return
        }

        do {
            switch command {
            case "doctor":
                try await CLIDiagnosticsCommands.runDoctor(parsed)
            case "list-presets":
                try CLIDiagnosticsCommands.runListPresets(parsed)
            case "test-decision":
                try await runTestDecision(parsed)
            case "test-asr":
                try await runTestASR(parsed)
            case "run-pipeline":
                try await runPipeline(parsed)
            default:
                throw CLIError.invalidUsage("Unknown command '\(command)'. Run with --help for usage.")
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    // MARK: - test-decision

    private static func runTestDecision(_ args: CLIArguments) async throws {
        guard let text = args.value(for: "text"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CLIError.invalidUsage("Usage: AlwaysDiveCLI test-decision --text \"...\" [--provider <preset-id>] [--model <id>] [--endpoint <url>] [--app <name>]")
        }

        let providerArg = args.value(for: "provider") ?? "openai-gpt-6-luna"
        var config = try CLISupport.resolveDecisionConfig(providerArg)
        if let model = args.value(for: "model") {
            config.modelID = model
        }
        if let endpoint = args.value(for: "endpoint") {
            config.endpoint = endpoint
        }
        if let thresholdStr = args.value(for: "threshold"), let threshold = Double(thresholdStr) {
            config.triggerThreshold = threshold
        }

        let secrets = KeychainStore(preferEnvironment: true)
        let registry = ProviderRegistry.live(secrets: secrets)
        let provider = try registry.makeDecisionProvider(config: config)

        let context = DecisionContext(
            transcript: text,
            recentTranscripts: [],
            foregroundAppName: args.value(for: "app"),
            skydiveState: .closed,
            secondsSinceLastTrigger: nil
        )
        let result = try await provider.decide(context)
        try CLISupport.printJSON(result)
    }

    // MARK: - test-asr

    private struct ASRTestOutput: Encodable {
        let audioFile: String
        let audioDurationSeconds: Double
        let presetID: String
        let result: ASRResult
    }

    private static func runTestASR(_ args: CLIArguments) async throws {
        guard let audioPath = args.value(for: "audio") else {
            throw CLIError.invalidUsage("Usage: AlwaysDiveCLI test-asr --audio <file.wav> [--provider <preset-id>] [--model <id>] [--endpoint <url>] [--local-url <url>]")
        }

        let audioURL = URL(fileURLWithPath: audioPath)
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            throw CLIError.fileNotFound(audioURL.path)
        }

        let providerArg = args.value(for: "provider") ?? "openai-gpt-transcribe"
        var config = try CLISupport.resolveASRConfig(providerArg)
        let explicitEndpoint = args.value(for: "endpoint")

        if let model = args.value(for: "model") {
            config.modelID = model
        }
        if let explicitEndpoint {
            config.endpoint = explicitEndpoint
        }
        if let language = args.value(for: "language") {
            config.languageHint = language
        }
        if let localURL = args.value(for: "local-url") {
            var unusedVAD: VADConfig?
            CLISupport.applyLocalRuntimeURL(
                localURL,
                explicitEndpoint: explicitEndpoint,
                to: &config,
                vadConfig: &unusedVAD
            )
        }

        let decoded = try WAVEncoder.readFile(at: audioURL, targetSampleRate: 16_000)
        let segment = SpeechSegment(
            samples: decoded.samples,
            sampleRate: decoded.sampleRate,
            channels: 1,
            sourceTag: audioURL.lastPathComponent
        )

        let secrets = KeychainStore(preferEnvironment: true)
        let supervisor = config.mode == .local
            ? LocalASRSupervisor(baseURL: config.localRuntimeURL)
            : nil

        do {
            let registry = ProviderRegistry.live(
                secrets: secrets,
                localASRSupervisor: supervisor
            )
            let provider = try registry.makeASRProvider(config: config)
            let result = try await provider.transcribe(segment)
            await supervisor?.stop()

            try CLISupport.printJSON(
                ASRTestOutput(
                    audioFile: audioURL.path,
                    audioDurationSeconds: decoded.durationSeconds,
                    presetID: config.presetID,
                    result: result
                )
            )
        } catch {
            await supervisor?.stop()
            throw error
        }
    }

    // MARK: - run-pipeline

    private struct PipelineRunReport: Encodable {
        let audioFile: String
        let target: String
        let dryRun: Bool
        let asrPreset: String
        let asrModel: String
        let decisionPreset: String
        let decisionModel: String
        let triggerThreshold: Double
        let skydiveInitialState: SkydiveState
        let segmentsEvaluated: Int
        let triggeredCount: Int
        let injectedCount: Int
        let totalWallMs: Double
        let events: [PipelineEvent]
    }

    private static func runPipeline(_ args: CLIArguments) async throws {
        guard let audioPath = args.value(for: "audio") else {
            throw CLIError.invalidUsage("Usage: AlwaysDiveCLI run-pipeline --audio <file.wav> --target mock|real [--asr <preset>] [--decision <preset>] [--local-url <url>] [--threshold 0.75] [--pace 0.0] [--dry-run]")
        }

        let audioURL = URL(fileURLWithPath: audioPath)
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            throw CLIError.fileNotFound(audioURL.path)
        }

        let targetRaw = (args.value(for: "target") ?? "mock").lowercased()
        let targetMode: SkydiveTargetMode = (targetRaw == "real") ? .real : .mock
        let dryRun = args.hasFlag("dry-run")

        var appConfig = ConfigStore().load()
        let asrPresetArg = args.value(for: "asr") ?? appConfig.asr.presetID
        let decisionPresetArg = args.value(for: "decision") ?? appConfig.decision.presetID
        let explicitASREndpoint = args.value(for: "asr-endpoint")

        appConfig.asr = try CLISupport.resolveASRConfig(asrPresetArg)
        appConfig.decision = try CLISupport.resolveDecisionConfig(decisionPresetArg)
        appConfig.skydive.targetMode = targetMode
        appConfig.skydive.bundleIdentifier = targetMode.defaultBundleIdentifier

        if let asrModel = args.value(for: "asr-model") {
            appConfig.asr.modelID = asrModel
        }
        if let explicitASREndpoint {
            appConfig.asr.endpoint = explicitASREndpoint
        }
        if let localURL = args.value(for: "local-url") {
            var vadCopy: VADConfig? = appConfig.vad
            CLISupport.applyLocalRuntimeURL(
                localURL,
                explicitEndpoint: explicitASREndpoint,
                to: &appConfig.asr,
                vadConfig: &vadCopy
            )
            if let updatedVAD = vadCopy {
                appConfig.vad = updatedVAD
            }
        }
        if let decModel = args.value(for: "decision-model") {
            appConfig.decision.modelID = decModel
        }
        if let decEndpoint = args.value(for: "decision-endpoint") {
            appConfig.decision.endpoint = decEndpoint
        }
        if let thresholdStr = args.value(for: "threshold"), let threshold = Double(thresholdStr) {
            appConfig.decision.triggerThreshold = threshold
        }
        if let vadStr = args.value(for: "vad-threshold"), let vadRMS = Float(vadStr) {
            appConfig.vad.energyThresholdRMS = vadRMS
        }
        if let hangoverStr = args.value(for: "vad-hangover-ms"), let hangover = Int(hangoverStr) {
            appConfig.vad.silenceHangoverMs = hangover
        }

        let pace = Double(args.value(for: "pace") ?? "0.0") ?? 0.0
        let foregroundApp = args.value(for: "app")

        let secrets = KeychainStore(preferEnvironment: true)
        let supervisor = appConfig.asr.mode == .local
            ? LocalASRSupervisor(baseURL: appConfig.asr.localRuntimeURL)
            : nil

        do {
            let registry = ProviderRegistry.live(
                secrets: secrets,
                localASRSupervisor: supervisor
            )
            let asrProvider = try registry.makeASRProvider(config: appConfig.asr)
            let decisionProvider = try registry.makeDecisionProvider(config: appConfig.decision)
            let skydiveBridge: any SkydiveBridgeProtocol = dryRun
                ? DryRunSkydiveBridge(targetMode: targetMode)
                : registry.makeSkydiveBridge(config: appConfig.skydive)

            let initialState = await skydiveBridge.detectState()
            let foregroundProvider: ForegroundAppProvider? = foregroundApp.map { name in
                let capturedName = name
                return { @Sendable () async -> String? in capturedName }
            }

            let coordinator = VoiceGateCoordinator(
                config: appConfig,
                asrProvider: asrProvider,
                decisionProvider: decisionProvider,
                skydiveBridge: skydiveBridge,
                foregroundAppProvider: foregroundProvider
            )

            let source = FileAudioSource(
                fileURL: audioURL,
                sampleRate: 16_000,
                frameDurationMs: 32,
                paceMultiplier: pace,
                trailingSilenceMs: max(800, appConfig.vad.silenceHangoverMs + 200)
            )

            let wallStart = ContinuousClock.now
            let events = try await coordinator.runUntilExhausted(audioSource: source)
            let duration = ContinuousClock.now - wallStart
            let totalWallMs = (Double(duration.components.seconds)
                + Double(duration.components.attoseconds) / 1e18) * 1000.0

            await supervisor?.stop()

            let triggeredCount = events.filter {
                $0.decision?.route == .triggerSkydive
                    && ($0.decision?.triggerProbability ?? 0) >= appConfig.decision.triggerThreshold
            }.count
            let injectedCount = events.filter(\.injected).count

            let report = PipelineRunReport(
                audioFile: audioURL.path,
                target: targetMode.rawValue,
                dryRun: dryRun,
                asrPreset: appConfig.asr.presetID,
                asrModel: appConfig.asr.modelID,
                decisionPreset: appConfig.decision.presetID,
                decisionModel: appConfig.decision.modelID,
                triggerThreshold: appConfig.decision.triggerThreshold,
                skydiveInitialState: initialState,
                segmentsEvaluated: events.count,
                triggeredCount: triggeredCount,
                injectedCount: injectedCount,
                totalWallMs: totalWallMs,
                events: events
            )
            try CLISupport.printJSON(report)
        } catch {
            await supervisor?.stop()
            throw error
        }
    }
}
