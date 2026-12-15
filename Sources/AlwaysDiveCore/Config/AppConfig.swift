import Foundation

/// Top-level persisted user configuration for AlwaysDive.
/// Sensitive API keys are never stored in this struct; they live in KeychainStore.
public struct AppConfig: Sendable, Codable, Equatable {
    public var schemaVersion: Int
    /// Optional CoreAudio device UID; nil means follow system default input device.
    public var audioInputDeviceUID: String?
    /// Legacy configuration only. Actual input activity always gates live capture.
    public var autoPauseWhileSkydiveActive: Bool
    /// Start listening automatically when AlwaysDive launches.
    public var enableGateOnLaunch: Bool
    /// Maximum number of recent events retained in memory for UI inspection.
    public var maxRecentEvents: Int
    public var vad: VADConfig
    public var asr: ASRConfig
    public var decision: DecisionConfig
    public var skydive: SkydiveBridgeConfig

    public init(
        schemaVersion: Int = 1,
        audioInputDeviceUID: String? = nil,
        autoPauseWhileSkydiveActive: Bool = true,
        enableGateOnLaunch: Bool = false,
        maxRecentEvents: Int = 50,
        vad: VADConfig = VADConfig(),
        asr: ASRConfig = PresetCatalog.asrPreset(id: "openai-gpt-transcribe")
            .map(PresetCatalog.makeASRConfig(from:)) ?? ASRConfig(),
        decision: DecisionConfig = PresetCatalog.decisionPreset(id: "openai-gpt-6-luna")
            .map(PresetCatalog.makeDecisionConfig(from:)) ?? DecisionConfig(),
        skydive: SkydiveBridgeConfig = SkydiveBridgeConfig()
    ) {
        self.schemaVersion = schemaVersion
        self.audioInputDeviceUID = audioInputDeviceUID
        self.autoPauseWhileSkydiveActive = autoPauseWhileSkydiveActive
        self.enableGateOnLaunch = enableGateOnLaunch
        self.maxRecentEvents = max(1, maxRecentEvents)
        self.vad = vad
        self.asr = asr
        self.decision = decision
        self.skydive = skydive
    }

    /// Default low-cost cloud utterance-gated configuration (OpenAI gpt-transcribe + gpt-6-luna).
    public static let `default` = AppConfig()

    /// Offline lightweight configuration sized to fit inside 8 GiB Macs (SenseVoice-Small + qwen3.5:0.8b).
    public static var localLightweight: AppConfig {
        let localASR = PresetCatalog.asrPreset(id: "local-sensevoice-small")
            .map(PresetCatalog.makeASRConfig(from:)) ?? ASRConfig(
                presetID: "local-sensevoice-small",
                mode: .local,
                protocolKind: .localSherpaSenseVoice,
                endpoint: "http://127.0.0.1:8765/v1/audio/transcriptions",
                modelID: "sensevoice-small",
                keychainAccount: nil
            )
        let localDecision = PresetCatalog.decisionPreset(id: "local-qwen3.5-0.8b")
            .map(PresetCatalog.makeDecisionConfig(from:)) ?? DecisionConfig(
                presetID: "local-qwen3.5-0.8b",
                mode: .local,
                protocolKind: .localChatGate,
                endpoint: "http://127.0.0.1:11434/api/chat",
                modelID: "qwen3.5:0.8b",
                keychainAccount: nil
            )
        return AppConfig(
            vad: VADConfig(),
            asr: localASR,
            decision: localDecision,
            skydive: SkydiveBridgeConfig()
        )
    }
}
