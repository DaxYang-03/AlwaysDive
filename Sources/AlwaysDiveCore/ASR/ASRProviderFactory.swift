import Foundation

/// Default factory instantiating concrete local and online LLM-ASR providers.
public struct ASRProviderFactory: ASRProviderBuilding, Sendable {
    private let session: URLSession
    private let localSupervisor: LocalASRSupervisor?

    public init(
        session: URLSession = .shared,
        localSupervisor: LocalASRSupervisor? = nil
    ) {
        self.session = session
        self.localSupervisor = localSupervisor
    }

    public func makeProvider(
        config: ASRConfig,
        secrets: any SecretStoreProtocol
    ) throws -> any ASRProvider {
        switch config.protocolKind {
        case .localSherpaSenseVoice, .localQwen3ASR, .localFunASRNano, .localWhisperTurbo:
            return LocalASRProvider(
                config: config,
                supervisor: localSupervisor,
                session: session
            )

        case .openAIREST, .openAIRealtimeWS:
            return OpenAIASRProvider(
                config: config,
                secrets: secrets,
                session: session
            )

        case .volcengineFlashREST, .volcengineStreamingWS:
            return VolcengineASRProvider(
                config: config,
                secrets: secrets,
                session: session
            )

        case .dashScopeREST, .dashScopeRealtimeWS:
            return DashScopeASRProvider(
                config: config,
                secrets: secrets,
                session: session
            )

        case .geminiTranscribeREST:
            return GeminiTranscribeProvider(
                config: config,
                secrets: secrets,
                session: session
            )

        case .mistralVoxtralREST, .customOpenAIREST, .customRealtimeWS:
            return OpenAICompatibleASRProvider(
                config: config,
                secrets: secrets,
                session: session
            )
        }
    }
}
