import Foundation

/// Default factory instantiating concrete cloud and local Jev / Decision providers.
public struct DecisionProviderFactory: DecisionProviderBuilding, Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func makeProvider(
        config: DecisionConfig,
        secrets: any SecretStoreProtocol
    ) throws -> any DecisionProvider {
        switch config.protocolKind {
        case .openAIDecisions:
            return OpenAIDecisionProvider(
                config: config,
                secrets: secrets,
                session: session
            )

        case .geminiDecisions:
            return GeminiDecisionProvider(
                config: config,
                secrets: secrets,
                session: session
            )

        case .typeSafeJev, .cloudflareClef, .ollamaSystemOne, .customSystemOne:
            return SystemOneDecisionProvider(
                config: config,
                secrets: secrets,
                session: session
            )

        case .localChatGate:
            return LocalChatDecisionProvider(
                config: config,
                secrets: secrets,
                session: session
            )
        }
    }
}
