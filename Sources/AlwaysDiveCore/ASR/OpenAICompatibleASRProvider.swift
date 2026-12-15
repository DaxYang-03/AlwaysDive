import Foundation

/// Generic OpenAI-compatible LLM-ASR provider covering Mistral Voxtral and custom REST/WS endpoints.
public struct OpenAICompatibleASRProvider: ASRProvider, Sendable {
    public let config: ASRConfig
    public let protocolKind: ASRProtocolKind
    private let secrets: any SecretStoreProtocol
    private let session: URLSession

    public var providerName: String {
        switch protocolKind {
        case .mistralVoxtralREST:
            return "Mistral Voxtral (\(config.modelID))"
        case .customRealtimeWS:
            return "Custom Realtime ASR (\(config.modelID))"
        default:
            return "OpenAI-Compatible ASR (\(config.modelID))"
        }
    }

    public init(
        config: ASRConfig,
        secrets: any SecretStoreProtocol,
        session: URLSession = .shared
    ) {
        self.config = config
        self.protocolKind = config.protocolKind
        self.secrets = secrets
        self.session = session
    }

    public func transcribe(_ segment: SpeechSegment) async throws -> ASRResult {
        if protocolKind == .customRealtimeWS {
            let delegated = OpenAIASRProvider(config: config, secrets: secrets, session: session)
            return try await delegated.transcribe(segment)
        }

        let fallbackEndpoint = protocolKind == .mistralVoxtralREST
            ? "https://api.mistral.ai/v1/audio/transcriptions"
            : ""
        let rawEndpoint = config.endpoint.isEmpty ? fallbackEndpoint : config.endpoint
        let url = try ASRHTTPHelpers.buildURL(rawEndpoint)

        let apiKey: String?
        if protocolKind == .mistralVoxtralREST {
            apiKey = try ASRHTTPHelpers.resolveSecret(
                primaryAccount: config.keychainAccount,
                fallbackAccount: "MISTRAL_API_KEY",
                secrets: secrets
            )
        } else {
            apiKey = ASRHTTPHelpers.optionalSecret(
                account: config.keychainAccount,
                fallbackAccount: nil,
                secrets: secrets
            )
        }

        let start = DispatchTime.now()
        let wavData = segment.wavData()

        var multipart = MultipartFormDataBuilder()
        multipart.addFile(name: "file", filename: "audio.wav", mimeType: "audio/wav", data: wavData)
        multipart.addField(
            name: "model",
            value: config.modelID.isEmpty ? "voxtral-mini-latest" : config.modelID
        )
        multipart.addField(name: "response_format", value: "json")
        if let language = config.languageHint, !language.isEmpty {
            multipart.addField(name: "language", value: language)
        }
        if let prompt = config.hotwordsPrompt, !prompt.isEmpty {
            multipart.addField(name: "prompt", value: prompt)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue(multipart.contentTypeHeader, forHTTPHeaderField: "Content-Type")
        ASRHTTPHelpers.applyCustomHeaders(config.customHeaders, to: &request)
        request.httpBody = multipart.finalize()

        let (data, _) = try await ASRHTTPHelpers.perform(request, session: session)
        let latencyMs = ASRHTTPHelpers.elapsedMilliseconds(since: start)

        struct CompatibleResponse: Decodable {
            let text: String
            let language: String?
        }

        do {
            let decoded = try JSONDecoder().decode(CompatibleResponse.self, from: data)
            return ASRResult(
                text: decoded.text.trimmingCharacters(in: .whitespacesAndNewlines),
                language: decoded.language,
                latencyMs: latencyMs,
                providerName: providerName,
                isFinal: true
            )
        } catch {
            throw ASRProviderError.decodingFailed("OpenAI-compatible ASR JSON: \(error.localizedDescription)")
        }
    }

    public func openStreamingSession() async throws -> (any StreamingASRSession)? {
        guard protocolKind == .customRealtimeWS else { return nil }
        let delegated = OpenAIASRProvider(config: config, secrets: secrets, session: session)
        return try await delegated.openStreamingSession()
    }
}
