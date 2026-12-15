import Foundation

/// Alibaba Cloud DashScope provider supporting `qwen3-asr-flash` REST and `qwen3-asr-flash-realtime` 16 kHz WS.
public struct DashScopeASRProvider: ASRProvider, Sendable {
    public let config: ASRConfig
    public let protocolKind: ASRProtocolKind
    private let secrets: any SecretStoreProtocol
    private let session: URLSession

    public var providerName: String {
        "DashScope ASR (\(config.modelID))"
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
        switch protocolKind {
        case .dashScopeRealtimeWS:
            return try await transcribeOverRealtimeWS(segment)
        default:
            return try await transcribeOverREST(segment)
        }
    }

    public func openStreamingSession() async throws -> (any StreamingASRSession)? {
        guard protocolKind == .dashScopeRealtimeWS else { return nil }
        let apiKey = try ASRHTTPHelpers.resolveSecret(
            primaryAccount: config.keychainAccount,
            fallbackAccount: "DASHSCOPE_API_KEY",
            secrets: secrets
        )
        let modelID = config.modelID.isEmpty ? "qwen3-asr-flash-realtime" : config.modelID
        let wsURL = try Self.resolveEndpointURL(
            raw: config.endpoint.isEmpty
                ? "wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=\(modelID)"
                : config.endpoint,
            workspaceID: config.workspaceID,
            modelID: modelID
        )
        let streaming = DashScopeRealtimeSession(
            url: wsURL,
            apiKey: apiKey,
            workspaceID: config.workspaceID,
            modelID: modelID,
            sampleRate: config.sampleRate > 0 ? config.sampleRate : 16_000,
            customHeaders: config.customHeaders,
            providerName: providerName,
            session: session
        )
        try await streaming.connect()
        return streaming
    }

    // MARK: - REST (`qwen3-asr-flash`)

    private func transcribeOverREST(_ segment: SpeechSegment) async throws -> ASRResult {
        let apiKey = try ASRHTTPHelpers.resolveSecret(
            primaryAccount: config.keychainAccount,
            fallbackAccount: "DASHSCOPE_API_KEY",
            secrets: secrets
        )
        let modelID = config.modelID.isEmpty ? "qwen3-asr-flash" : config.modelID
        let url = try Self.resolveEndpointURL(
            raw: config.endpoint.isEmpty
                ? "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation"
                : config.endpoint,
            workspaceID: config.workspaceID,
            modelID: modelID
        )
        let start = DispatchTime.now()

        let wavData = segment.sampleRate == 16_000
            ? segment.wavData()
            : segment.resampledWAVData(to: 16_000)

        var messages: [[String: Any]] = []
        if let prompt = config.hotwordsPrompt, !prompt.isEmpty {
            messages.append([
                "role": "system",
                "content": [["text": prompt]],
            ])
        }
        messages.append([
            "role": "user",
            "content": [["audio": "data:audio/wav;base64,\(wavData.base64EncodedString())"]],
        ])

        let payload: [String: Any] = [
            "model": modelID,
            "input": ["messages": messages],
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let wsID = config.workspaceID, !wsID.isEmpty {
            request.setValue(wsID, forHTTPHeaderField: "X-DashScope-WorkSpace")
        }
        ASRHTTPHelpers.applyCustomHeaders(config.customHeaders, to: &request)
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, _) = try await ASRHTTPHelpers.perform(request, session: session)
        let latencyMs = ASRHTTPHelpers.elapsedMilliseconds(since: start)
        let text = try Self.extractTextFromRESTResponse(data)

        return ASRResult(
            text: text,
            latencyMs: latencyMs,
            providerName: providerName,
            isFinal: true
        )
    }

    // MARK: - One-shot over Realtime WS

    private func transcribeOverRealtimeWS(_ segment: SpeechSegment) async throws -> ASRResult {
        guard let streaming = try await openStreamingSession() else {
            throw ASRProviderError.unsupportedProtocol(protocolKind)
        }
        let targetRate = config.sampleRate > 0 ? config.sampleRate : 16_000
        return try await ASRHTTPHelpers.transcribeSegmentOverStream(
            segment,
            session: streaming,
            targetSampleRate: targetRate,
            providerName: providerName,
            accumulateDeltas: false
        )
    }

    // MARK: - Helpers (Internal for Contract Tests)

    static func resolveEndpointURL(raw: String, workspaceID: String?, modelID: String) throws -> URL {
        var resolved = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolved.contains("{WorkspaceId}") {
            if let wsID = workspaceID?.trimmingCharacters(in: .whitespacesAndNewlines), !wsID.isEmpty {
                resolved = resolved.replacingOccurrences(of: "{WorkspaceId}", with: wsID)
            } else {
                resolved = resolved
                    .replacingOccurrences(of: "{WorkspaceId}.cn-beijing.maas.aliyuncs.com", with: "dashscope.aliyuncs.com")
                    .replacingOccurrences(of: "{WorkspaceId}.ap-southeast-1.maas.aliyuncs.com", with: "dashscope-intl.aliyuncs.com")
            }
        }
        if resolved.contains("{model}") {
            resolved = resolved.replacingOccurrences(of: "{model}", with: modelID)
        }
        return try ASRHTTPHelpers.buildURL(resolved)
    }

    static func extractTextFromRESTResponse(_ data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ASRProviderError.decodingFailed("DashScope response is not a JSON object")
        }
        if let output = root["output"] as? [String: Any] {
            if let text = output["text"] as? String {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let choices = output["choices"] as? [[String: Any]],
               let message = choices.first?["message"] as? [String: Any]
            {
                if let contentText = message["content"] as? String {
                    return contentText.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if let contentBlocks = message["content"] as? [[String: Any]] {
                    let joined = contentBlocks.compactMap { $0["text"] as? String }.joined()
                    return joined.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        if let text = root["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        throw ASRProviderError.decodingFailed("Missing transcript text in DashScope response")
    }

    static func parseRealtimeEvent(_ jsonString: String, providerName: String) throws -> ASRResult? {
        guard let data = jsonString.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let eventType = root["type"] as? String
        else {
            return nil
        }

        switch eventType {
        case "conversation.item.input_audio_transcription.text",
             "conversation.item.input_audio_transcription.delta":
            let text = (root["text"] as? String) ?? (root["stash"] as? String) ?? (root["delta"] as? String) ?? ""
            guard !text.isEmpty else { return nil }
            return ASRResult(text: text, latencyMs: 0, providerName: providerName, isFinal: false)

        case "conversation.item.input_audio_transcription.completed":
            let transcript = (root["transcript"] as? String) ?? (root["text"] as? String) ?? ""
            return ASRResult(text: transcript, latencyMs: 0, providerName: providerName, isFinal: true)

        case "error":
            let errObj = root["error"] as? [String: Any]
            let msg = (errObj?["message"] as? String) ?? "DashScope realtime error"
            throw ASRProviderError.webSocketError(msg)

        default:
            return nil
        }
    }
}
