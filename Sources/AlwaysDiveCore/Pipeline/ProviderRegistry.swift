import Foundation

/// Clean dependency-injection container constructing audio, ASR, Decision, and Skydive components.
public struct ProviderRegistry: Sendable {
    public let asrBuilder: any ASRProviderBuilding
    public let decisionBuilder: any DecisionProviderBuilding
    public let skydiveBuilder: any SkydiveBridgeBuilding
    public let secrets: any SecretStoreProtocol

    public init(
        asrBuilder: any ASRProviderBuilding,
        decisionBuilder: any DecisionProviderBuilding,
        skydiveBuilder: any SkydiveBridgeBuilding,
        secrets: any SecretStoreProtocol = KeychainStore()
    ) {
        self.asrBuilder = asrBuilder
        self.decisionBuilder = decisionBuilder
        self.skydiveBuilder = skydiveBuilder
        self.secrets = secrets
    }

    /// Standard production registry wired to concrete ASR, Decision, and Skydive factories.
    public static func live(
        secrets: any SecretStoreProtocol = KeychainStore(),
        session: URLSession = .shared,
        localASRSupervisor: LocalASRSupervisor? = nil
    ) -> ProviderRegistry {
        ProviderRegistry(
            asrBuilder: ASRProviderFactory(
                session: session,
                localSupervisor: localASRSupervisor
            ),
            decisionBuilder: DecisionProviderFactory(session: session),
            skydiveBuilder: SkydiveBridgeFactory(),
            secrets: secrets
        )
    }

    public func makeASRProvider(config: ASRConfig) throws -> any ASRProvider {
        try asrBuilder.makeProvider(config: config, secrets: secrets)
    }

    public func makeDecisionProvider(config: DecisionConfig) throws -> any DecisionProvider {
        try decisionBuilder.makeProvider(config: config, secrets: secrets)
    }

    public func makeSkydiveBridge(config: SkydiveBridgeConfig) -> any SkydiveBridgeProtocol {
        skydiveBuilder.makeBridge(config: config)
    }

    public func makeAudioSource(
        config: AppConfig,
        fileOverride: URL? = nil,
        paceMultiplier: Double = 0.0
    ) -> any AudioSourceProtocol {
        if let fileOverride {
            return FileAudioSource(
                fileURL: fileOverride,
                sampleRate: 16_000,
                frameDurationMs: 32,
                paceMultiplier: paceMultiplier
            )
        }
        return CoreAudioMicrophoneSource(
            deviceUID: config.audioInputDeviceUID,
            sampleRate: 16_000,
            frameDurationMs: 32
        )
    }

    public func makeCoordinator(
        config: AppConfig,
        foregroundAppProvider: ForegroundAppProvider? = nil,
        externalVADVerifier: ExternalVADVerifier? = nil
    ) throws -> VoiceGateCoordinator {
        let asr = try makeASRProvider(config: config.asr)
        let decision = try makeDecisionProvider(config: config.decision)
        let skydive = makeSkydiveBridge(config: config.skydive)
        return VoiceGateCoordinator(
            config: config,
            asrProvider: asr,
            decisionProvider: decision,
            skydiveBridge: skydive,
            foregroundAppProvider: foregroundAppProvider,
            externalVADVerifier: externalVADVerifier
        )
    }
}
