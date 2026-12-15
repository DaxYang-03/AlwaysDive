import Foundation

/// Unified System One decision provider supporting TypeSafe AI Jev, Cloudflare Clef, Ollama `/v1/systemone`, and custom System One servers.
public struct SystemOneDecisionProvider: DecisionProvider, Sendable {
    public let config: DecisionConfig
    public let protocolKind: DecisionProtocolKind
    private let secrets: any SecretStoreProtocol
    private let session: URLSession

    public var providerName: String {
        switch protocolKind {
        case .typeSafeJev:
            return "TypeSafe Jev (\(config.modelID))"
        case .cloudflareClef:
            return "Cloudflare Clef (\(config.modelID))"
        case .ollamaSystemOne:
            return "Ollama System One (\(config.modelID))"
        default:
            return "System One (\(config.modelID))"
        }
    }

    public init(
        config: DecisionConfig,
        secrets: any SecretStoreProtocol,
        session: URLSession = .shared
    ) {
        self.config = config
        self.protocolKind = config.protocolKind
        self.secrets = secrets
        self.session = session
    }

    public func healthCheck() async -> Bool {
        guard protocolKind == .ollamaSystemOne else { return true }
        guard let url = URL(string: config.endpoint),
              let scheme = url.scheme,
              let host = url.host
        else {
            return false
        }
        let portSegment = url.port.map { ":\($0)" } ?? ""
        guard let healthURL = URL(string: "\(scheme)://\(host)\(portSegment)/api/version") else {
            return false
        }
        var request = URLRequest(url: healthURL)
        request.timeoutInterval = 2.0
        do {
            _ = try await DecisionHTTPHelpers.perform(request, session: session)
            return true
        } catch {
            return false
        }
    }

    public func decide(_ context: DecisionContext) async throws -> DecisionResult {
        let endpointURL = try resolvedEndpointURL()
        let authToken = try resolvedAuthToken()
        let start = DispatchTime.now()

        let requestBody = try Self.encodeRequestBody(config: config, context: context)
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let authToken, !authToken.isEmpty {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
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

    private func resolvedEndpointURL() throws -> URL {
        var raw = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            switch protocolKind {
            case .typeSafeJev:
                raw = "https://api.typesafe.ai/v1/systemone"
            case .ollamaSystemOne:
                raw = "http://127.0.0.1:11434/v1/systemone"
            case .cloudflareClef:
                guard let account = config.cloudflareAccountID?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !account.isEmpty
                else {
                    throw DecisionProviderError.invalidEndpoint("Missing Cloudflare account ID for Clef endpoint")
                }
                let modelPath = config.modelID.hasPrefix("@cf/") ? config.modelID : "@cf/cloudflare/\(config.modelID.isEmpty ? "clef-flash" : config.modelID)"
                raw = "https://api.cloudflare.com/client/v4/accounts/\(account)/ai/run/\(modelPath)"
            default:
                break
            }
        }

        if raw.contains("{ACCOUNT_ID}") {
            guard let account = config.cloudflareAccountID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !account.isEmpty
            else {
                throw DecisionProviderError.invalidEndpoint("Missing Cloudflare account ID for endpoint template")
            }
            raw = raw.replacingOccurrences(of: "{ACCOUNT_ID}", with: account)
        }

        return try DecisionHTTPHelpers.buildURL(raw)
    }

    private func resolvedAuthToken() throws -> String? {
        switch protocolKind {
        case .typeSafeJev:
            return try DecisionHTTPHelpers.resolveSecret(
                primaryAccount: config.keychainAccount,
                fallbackAccount: "TYPESAFE_API_KEY",
                secrets: secrets
            )
        case .cloudflareClef:
            return try DecisionHTTPHelpers.resolveSecret(
                primaryAccount: config.keychainAccount,
                fallbackAccount: "CLOUDFLARE_AUTH_TOKEN",
                secrets: secrets
            )
        case .ollamaSystemOne, .customSystemOne:
            return DecisionHTTPHelpers.optionalSecret(
                account: config.keychainAccount,
                secrets: secrets
            )
        default:
            return nil
        }
    }

    static func encodeRequestBody(config: DecisionConfig, context: DecisionContext) throws -> Data {
        let stateText = DecisionPromptBuilder.buildStateText(context: context)
        let instruction = DecisionPromptBuilder.resolvedInstruction(customPrompt: config.customSystemPrompt)

        let defaultModel: String
        switch config.protocolKind {
        case .typeSafeJev:
            defaultModel = "jev-latest"
        case .cloudflareClef, .ollamaSystemOne:
            defaultModel = "clef-flash"
        default:
            defaultModel = "jev-latest"
        }

        let rawModel = config.modelID.isEmpty ? defaultModel : config.modelID
        let modelName = rawModel.hasPrefix("@cf/cloudflare/")
            ? String(rawModel.dropFirst("@cf/cloudflare/".count))
            : rawModel

        let payload: [String: Any] = [
            "model": modelName,
            "state": stateText,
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
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecisionProviderError.decodingFailed("System One response is not a JSON object")
        }

        // Cloudflare Workers AI wraps payload inside `result`; TypeSafe Jev & Ollama place `answers` at top level.
        let answersContainer: [String: Any]?
        if let direct = root["answers"] as? [String: Any] {
            answersContainer = direct
        } else if let resultObj = root["result"] as? [String: Any],
                  let nested = resultObj["answers"] as? [String: Any]
        {
            answersContainer = nested
        } else {
            answersContainer = nil
        }

        guard let answers = answersContainer else {
            throw DecisionProviderError.decodingFailed("Missing 'answers' map in System One response")
        }

        let answer = (answers["is_computer_command"] as? [String: Any])
            ?? (answers.values.compactMap { $0 as? [String: Any] }.first)
        let rawProb = (answer?["noul"] as? Double) ?? (answer?["probability"] as? Double)

        guard let rawProb else {
            throw DecisionProviderError.decodingFailed("Missing decision probability in System One response")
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
