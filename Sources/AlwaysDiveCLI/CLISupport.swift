import AlwaysDiveCore
import Foundation

/// Preset alias resolution, local runtime URL sync, JSON formatting, and dry-run helpers for AlwaysDiveCLI.
enum CLISupport {
    static func resolveASRConfig(_ raw: String) throws -> ASRConfig {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let aliases: [String: String] = [
            "sensevoice": "local-sensevoice-small",
            "local": "local-sensevoice-small",
            "qwen3-asr": "local-qwen3-asr-0.6b",
            "fun-asr": "local-fun-asr-nano",
            "whisper": "local-whisper-turbo",
            "openai": "openai-gpt-transcribe",
            "openai-rest": "openai-gpt-transcribe",
            "openai-ws": "openai-gpt-live-transcribe",
            "volcengine": "volcengine-flash",
            "volcengine-ws": "volcengine-streaming",
            "dashscope": "dashscope-qwen3-asr-flash",
            "dashscope-ws": "dashscope-qwen3-asr-realtime",
            "gemini": "gemini-3.5-transcribe",
            "mistral": "mistral-voxtral-mini",
            "custom": "custom-openai-rest",
        ]
        let presetID = aliases[normalized] ?? raw
        guard let preset = PresetCatalog.asrPreset(id: presetID) else {
            throw CLIError.unknownPreset(kind: "ASR", value: raw)
        }
        return PresetCatalog.makeASRConfig(from: preset)
    }

    static func resolveDecisionConfig(_ raw: String) throws -> DecisionConfig {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let aliases: [String: String] = [
            "openai": "openai-gpt-6-luna",
            "luna": "openai-gpt-6-luna",
            "gemini": "gemini-decision-1",
            "jev": "typesafe-jev-latest",
            "typesafe": "typesafe-jev-latest",
            "cloudflare": "cloudflare-clef-flash",
            "clef": "ollama-clef-flash",
            "ollama": "local-qwen3.5-0.8b",
            "local": "local-qwen3.5-0.8b",
            "qwen": "local-qwen3.5-0.8b",
            "qwen2b": "local-qwen3.5-2b",
            "functiongemma": "local-functiongemma-270m",
            "gemma4": "local-gemma4-4b",
            "custom": "custom-systemone",
        ]
        let presetID = aliases[normalized] ?? raw
        guard let preset = PresetCatalog.decisionPreset(id: presetID) else {
            throw CLIError.unknownPreset(kind: "Decision", value: raw)
        }
        return PresetCatalog.makeDecisionConfig(from: preset)
    }

    /// Updates localRuntimeURL and keeps local endpoint / Silero VAD endpoint synchronized
    /// whenever an explicit endpoint override was not passed.
    static func applyLocalRuntimeURL(
        _ rawURL: String,
        explicitEndpoint: String?,
        to asrConfig: inout ASRConfig,
        vadConfig: inout VADConfig?
    ) {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return }

        asrConfig.localRuntimeURL = trimmed
        if explicitEndpoint == nil && asrConfig.mode == .local {
            asrConfig.endpoint = "\(trimmed)/v1/audio/transcriptions"
        }
        if var vad = vadConfig {
            vad.sileroVADEndpoint = "\(trimmed)/v1/vad"
            vadConfig = vad
        }
    }

    static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        if let string = String(data: data, encoding: .utf8) {
            print(string)
        }
    }

    static func printUsage() {
        print("""
        AlwaysDiveCLI - Headless diagnostics and voice gate pipeline runner

        Commands:
          doctor [--target real|mock] [--local-url <url>] [--json]
              Inspect permissions, Skydive state, CoreAudio input devices, local ASR runtime, and API credential sources.

          list-presets [--json]
              List all curated local and online ASR and Decision presets.

          test-decision --text "<utterance>" [--provider <preset-id>] [--model <id>] [--endpoint <url>] [--app <name>] [--threshold <0-1>]
              Evaluate a single transcript against a Decision provider and output JSON.

          test-asr --audio <file.wav> [--provider <preset-id>] [--model <id>] [--endpoint <url>] [--local-url <url>] [--language <lang>]
              Transcribe a WAV file using the specified ASR provider and output JSON.

          run-pipeline --audio <file.wav> --target mock|real [--asr <preset>] [--decision <preset>] [--local-url <url>] [--threshold 0.75] [--pace 0.0] [--dry-run]
              Run Audio -> VAD -> ASR -> Decision -> Skydive Wake/Inject end-to-end and output JSON report.
        """)
    }
}

/// Non-intrusive bridge used only when --dry-run is explicitly requested on the CLI.
struct DryRunSkydiveBridge: SkydiveBridgeProtocol {
    let targetMode: SkydiveTargetMode

    func detectState() async -> SkydiveState { .closed }

    func diagnostics() async -> SkydiveDiagnostics {
        SkydiveDiagnostics(
            isInstalled: true,
            appPath: nil,
            pid: nil,
            launcherInputSetting: "text",
            opensWithVoiceSetting: false,
            onboardingStep: "complete",
            accessibilityGranted: true,
            microphoneGranted: true,
            coreAudioInputActive: false,
            coreAudioOutputActive: false,
            bundleIdentifier: targetMode.defaultBundleIdentifier,
            state: .closed
        )
    }

    func wake() async throws {}

    func injectCommand(_ text: String) async throws -> SkydiveInjectionResult {
        SkydiveInjectionResult(
            succeeded: true,
            latencyMs: 0,
            switchedFromVoiceMode: false,
            verificationPassed: true,
            errorMessage: nil,
            injectedByteCount: text.utf8.count
        )
    }

    func stopSession() async throws {}
}
