import Foundation

/// Google Gemini Transcribe provider (`gemini-3.5-transcribe` via `/v1beta/interactions`).
public struct GeminiTranscribeProvider: ASRProvider, Sendable {
    public let config: ASRConfig
    public let protocolKind: ASRProtocolKind = .geminiTranscribeREST
    private let secrets: any SecretStoreProtocol
    private let session: URLSession

    public var providerName: String {
        "Gemini Transcribe (\(config.modelID))"
    }

    public init(
        config: ASRConfig,
        secrets: any SecretStoreProtocol,
        session: URLSession = .shared
    ) {
        self.config = config
        self.secrets = secrets
        self.session = session
    }

    public func transcribe(_ segment: SpeechSegment) async throws -> ASRResult {
        let apiKey = try ASRHTTPHelpers.resolveSecret(
            primaryAccount: config.keychainAccount,
            fallbackAccount: "GEMINI_API_KEY",
            secrets: secrets
        )
        let url = try ASRHTTPHelpers.buildURL(
            config.endpoint.isEmpty
                ? "https://generativelanguage.googleapis.com/v1beta/interactions"
                : config.endpoint
        )
        let start = DispatchTime.now()

        let wavData = segment.wavData()
        var inputBlocks: [[String: Any]] = []
        if let prompt = config.hotwordsPrompt, !prompt.isEmpty {
            inputBlocks.append([
                "type": "text",
                "text": "Transcribe verbatim. Context vocabulary: \(prompt)",
            ])
        }
        inputBlocks.append([
            "type": "audio",
            "data": wavData.base64EncodedString(),
            "mime_type": "audio/wav",
        ])

        let payload: [String: Any] = [
            "model": config.modelID.isEmpty ? "gemini-3.5-transcribe" : config.modelID,
            "input": inputBlocks,
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        ASRHTTPHelpers.applyCustomHeaders(config.customHeaders, to: &request)
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, _) = try await ASRHTTPHelpers.perform(request, session: session)
        let latencyMs = ASRHTTPHelpers.elapsedMilliseconds(since: start)
        let text = try Self.extractTranscript(from: data)

        return ASRResult(
            text: text,
            latencyMs: latencyMs,
            providerName: providerName,
            isFinal: true
        )
    }

    static func extractTranscript(from data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ASRProviderError.decodingFailed("Gemini transcribe response is not a JSON object")
        }

        // Interactions API format: { "outputs": [ { "type": "text", "text": "..." } ] }
        if let outputs = root["outputs"] as? [[String: Any]] {
            let texts = outputs.compactMap { $0["text"] as? String }
            if !texts.isEmpty {
                return texts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Fallback generateContent format: { "candidates": [ { "content": { "parts": [ { "text": "..." } ] } } ] }
        if let candidates = root["candidates"] as? [[String: Any]],
           let content = candidates.first?["content"] as? [String: Any],
           let parts = content["parts"] as? [[String: Any]]
        {
            let texts = parts.compactMap { $0["text"] as? String }
            if !texts.isEmpty {
                return texts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if let text = root["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        throw ASRProviderError.decodingFailed("No transcript text found in Gemini response")
    }
}
