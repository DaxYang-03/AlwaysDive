import Foundation

/// OpenAI Decisions API provider (`POST /v1/decisions`, single-predicate confidence score).
public struct OpenAIDecisionProvider: DecisionProvider, Sendable {
    public let config: DecisionConfig
    public let protocolKind: DecisionProtocolKind = .openAIDecisions
    private let secrets: any SecretStoreProtocol
    private let session: URLSession

    public var providerName: String {
        "OpenAI Decisions (\(config.modelID))"
    }

    public init(
        config: DecisionConfig,
        secrets: any SecretStoreProtocol,
        session: URLSession = .shared
    ) {
        self.config = config
        self.secrets = secrets
        self.session = session
    }

    public func decide(_ context: DecisionContext) async throws -> DecisionResult {
        let apiKey = try DecisionHTTPHelpers.resolveSecret(
            primaryAccount: config.keychainAccount,
            fallbackAccount: "OPENAI_API_KEY",
            secrets: secrets
        )
        let url = try DecisionHTTPHelpers.buildURL(
            config.endpoint.isEmpty ? "https://api.openai.com/v1/decisions" : config.endpoint
        )
        let start = DispatchTime.now()

        let requestBody = try Self.encodeRequestBody(config: config, context: context)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        DecisionHTTPHelpers.applyCustomHeaders(config.customHeaders, to: &request)
        request.httpBody = requestBody

        let (data, _) = try await DecisionHTTPHelpers.perform(request, session: session)
        let latencyMs = DecisionHTTPHelpers.elapsedMilliseconds(since: start)

        return try Self.decodeResponse(
            data: data,
            context: context,
            config: config,
            latencyMs: latencyMs,
            providerName: providerName
        )
    }

    // MARK: - Wire Serialization

    static func encodeRequestBody(config: DecisionConfig, context: DecisionContext) throws -> Data {
        let inputText = DecisionPromptBuilder.buildStateText(context: context)
        let instruction = DecisionPromptBuilder.resolvedInstruction(customPrompt: config.customSystemPrompt)

        let payload: [String: Any] = [
            "model": config.modelID.isEmpty ? "gpt-6-luna" : config.modelID,
            "input": inputText,
            "questions": [
                [
                    "type": "predicate",
                    "name": "is_computer_command",
                    "instructions": instruction,
                ],
            ],
        ]

        return try JSONSerialization.data(withJSONObject: payload)
    }

    /// Parses OpenAI `/v1/decisions` single-predicate response and gates on `probability >= triggerThreshold`.
    static func decodeResponse(
        data: Data,
        context: DecisionContext,
        config: DecisionConfig,
        latencyMs: Double,
        providerName: String
    ) throws -> DecisionResult {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = root["answers"] as? [[String: Any]]
        else {
            throw DecisionProviderError.decodingFailed("Expected top-level 'answers' array from OpenAI /v1/decisions")
        }

        var probability: Double?
        for answer in answers {
            let name = answer["name"] as? String ?? ""
            let type = answer["type"] as? String ?? ""
            if name == "is_computer_command" || (type == "predicate" && probability == nil) {
                if let p = answer["probability"] as? Double {
                    probability = p
                    if name == "is_computer_command" { break }
                }
            }
        }

        guard let rawProb = probability else {
            throw DecisionProviderError.decodingFailed("Missing predicate probability from OpenAI /v1/decisions")
        }

        let clampedProb = max(0.0, min(1.0, rawProb))
        let finalRoute = DecisionPromptBuilder.route(for: clampedProb, threshold: config.triggerThreshold)
        let confidence = max(clampedProb, 1.0 - clampedProb)
        let cleaned = DecisionPromptBuilder.cleanCommand(context.transcript)
        let summary = String(
            format: "prob=%.2f thr=%.2f route=%@",
            clampedProb,
            config.triggerThreshold,
            finalRoute.rawValue
        )

        return DecisionResult(
            route: finalRoute,
            triggerProbability: clampedProb,
            confidence: confidence,
            cleanedCommand: cleaned,
            latencyMs: latencyMs,
            rawSummary: summary,
            providerName: providerName
        )
    }
}
