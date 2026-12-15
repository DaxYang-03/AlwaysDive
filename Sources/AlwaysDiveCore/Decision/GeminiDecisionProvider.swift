import Foundation

/// Google Gemini Decisions API provider (`POST /v1beta/decisions`, single `noul` confidence score).
public struct GeminiDecisionProvider: DecisionProvider, Sendable {
    public let config: DecisionConfig
    public let protocolKind: DecisionProtocolKind = .geminiDecisions
    private let secrets: any SecretStoreProtocol
    private let session: URLSession

    public var providerName: String {
        "Gemini Decisions (\(config.modelID))"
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
            fallbackAccount: "GEMINI_API_KEY",
            secrets: secrets
        )
        let url = try DecisionHTTPHelpers.buildURL(
            config.endpoint.isEmpty
                ? "https://generativelanguage.googleapis.com/v1beta/decisions"
                : config.endpoint
        )
        let start = DispatchTime.now()

        let requestBody = try Self.encodeRequestBody(config: config, context: context)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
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

    static func encodeRequestBody(config: DecisionConfig, context: DecisionContext) throws -> Data {
        let inputText = DecisionPromptBuilder.buildStateText(context: context)
        let instruction = DecisionPromptBuilder.resolvedInstruction(customPrompt: config.customSystemPrompt)

        let payload: [String: Any] = [
            "model": config.modelID.isEmpty ? "gemini-decision-1" : config.modelID,
            "input": inputText,
            "questions": [
                "is_computer_command": [
                    "type": "noul",
                    "instructions": instruction,
                ],
            ],
        ]

        return try JSONSerialization.data(withJSONObject: payload)
    }

    static func decodeResponse(
        data: Data,
        context: DecisionContext,
        config: DecisionConfig,
        latencyMs: Double,
        providerName: String
    ) throws -> DecisionResult {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = root["answers"] as? [String: Any]
        else {
            throw DecisionProviderError.decodingFailed("Expected 'answers' object from Gemini /v1beta/decisions")
        }

        let answer = (answers["is_computer_command"] as? [String: Any])
            ?? (answers.values.compactMap { $0 as? [String: Any] }.first)
        let rawProb = (answer?["noul"] as? Double) ?? (answer?["probability"] as? Double)

        guard let rawProb else {
            throw DecisionProviderError.decodingFailed("Missing 'noul' probability in Gemini decision response")
        }

        let clampedProb = max(0.0, min(1.0, rawProb))
        let finalRoute = DecisionPromptBuilder.route(for: clampedProb, threshold: config.triggerThreshold)
        let confidence = (answer?["confidence"] as? Double) ?? max(clampedProb, 1.0 - clampedProb)
        let cleaned = DecisionPromptBuilder.cleanCommand(context.transcript)
        let summary = String(
            format: "noul=%.2f thr=%.2f route=%@",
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
