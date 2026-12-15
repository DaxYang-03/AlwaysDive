import Foundation

/// Volcengine Doubao BigModel / Seed-ASR v3 provider supporting Flash REST and Binary Streaming WebSocket.
public struct VolcengineASRProvider: ASRProvider, Sendable {
    public let config: ASRConfig
    public let protocolKind: ASRProtocolKind
    private let secrets: any SecretStoreProtocol
    private let session: URLSession

    public var providerName: String {
        let resource = resolvedResourceID()
        return "Volcengine ASR (\(resource))"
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
        case .volcengineStreamingWS:
            return try await transcribeOverStreamingWS(segment)
        default:
            return try await transcribeOverFlashREST(segment)
        }
    }

    public func openStreamingSession() async throws -> (any StreamingASRSession)? {
        guard protocolKind == .volcengineStreamingWS else { return nil }
        let wsURL = try ASRHTTPHelpers.buildURL(
            config.endpoint.isEmpty
                ? "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel"
                : config.endpoint
        )
        let headers = try buildAuthHeaders(resourceID: resolvedResourceID())
        let streaming = VolcengineStreamingASRSession(
            url: wsURL,
            headers: headers,
            customHeaders: config.customHeaders,
            modelName: config.modelID.isEmpty ? "bigmodel" : config.modelID,
            sampleRate: config.sampleRate > 0 ? config.sampleRate : 16_000,
            providerName: providerName,
            session: session
        )
        try await streaming.connect()
        return streaming
    }

    // MARK: - Flash One-Shot REST

    private func transcribeOverFlashREST(_ segment: SpeechSegment) async throws -> ASRResult {
        let url = try ASRHTTPHelpers.buildURL(
            config.endpoint.isEmpty
                ? "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash"
                : config.endpoint
        )
        let headers = try buildAuthHeaders(resourceID: resolvedResourceID())
        let start = DispatchTime.now()

        let wavData = segment.sampleRate == 16_000
            ? segment.wavData()
            : segment.resampledWAVData(to: 16_000)

        let bodyObject: [String: Any] = [
            "user": ["uid": "alwaysdive-desktop"],
            "audio": [
                "data": wavData.base64EncodedString(),
                "format": "wav",
                "codec": "raw",
                "rate": 16_000,
            ],
            "request": [
                "model_name": config.modelID.isEmpty ? "bigmodel" : config.modelID,
                "enable_itn": true,
                "enable_punc": true,
                "show_utterances": true,
            ],
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        ASRHTTPHelpers.applyCustomHeaders(config.customHeaders, to: &request)
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyObject)

        let (data, http) = try await ASRHTTPHelpers.perform(request, session: session)
        let latencyMs = ASRHTTPHelpers.elapsedMilliseconds(since: start)

        if let statusCode = http.value(forHTTPHeaderField: "X-Api-Status-Code"),
           !statusCode.isEmpty,
           statusCode != "20000000"
        {
            let apiMessage = http.value(forHTTPHeaderField: "X-Api-Message") ?? "Volcengine status \(statusCode)"
            throw ASRProviderError.httpError(statusCode: http.statusCode, message: "\(statusCode): \(apiMessage)")
        }

        let parsed = try Self.parseRecognitionPayload(data)
        return ASRResult(
            text: parsed.text,
            latencyMs: latencyMs,
            providerName: providerName,
            isFinal: true
        )
    }

    // MARK: - One-shot over Streaming WS

    private func transcribeOverStreamingWS(_ segment: SpeechSegment) async throws -> ASRResult {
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

    // MARK: - Auth & Payload Helpers

    /// Supports both single `X-Api-Key` and dual `X-Api-App-Key` + `X-Api-Access-Key` auth modes.
    func buildAuthHeaders(resourceID: String, requestID: String = UUID().uuidString) throws -> [String: String] {
        var headers: [String: String] = [
            "X-Api-Resource-Id": resourceID,
            "X-Api-Request-Id": requestID,
            "X-Api-Sequence": "-1",
        ]

        let explicitAppKey = ASRHTTPHelpers.optionalSecret(
            account: "VOLCENGINE_APP_KEY",
            fallbackAccount: nil,
            secrets: secrets
        )
        let primarySecret = ASRHTTPHelpers.optionalSecret(
            account: config.keychainAccount,
            fallbackAccount: "VOLCENGINE_API_KEY",
            secrets: secrets
        )
        let accessKey = ASRHTTPHelpers.optionalSecret(
            account: config.secondaryKeychainAccount,
            fallbackAccount: "VOLCENGINE_ACCESS_KEY",
            secrets: secrets
        )

        // Legacy dual-key mode: explicit VOLCENGINE_APP_KEY + Access Key, or both primary + secondary filled.
        if let appKey = explicitAppKey, let accessKey {
            headers["X-Api-App-Key"] = appKey
            headers["X-Api-Access-Key"] = accessKey
            return headers
        }
        if let primarySecret, let accessKey, config.secondaryKeychainAccount != nil {
            headers["X-Api-App-Key"] = primarySecret
            headers["X-Api-Access-Key"] = accessKey
            return headers
        }

        // Single-key console mode: X-Api-Key only.
        if let primarySecret {
            headers["X-Api-Key"] = primarySecret
            return headers
        }

        throw ASRProviderError.missingAPIKey(config.keychainAccount ?? "VOLCENGINE_API_KEY")
    }

    func resolvedResourceID() -> String {
        if let configured = config.resourceID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !configured.isEmpty
        {
            return configured
        }
        return protocolKind == .volcengineStreamingWS
            ? "volc.seedasr.sauc.duration"
            : "volc.bigasr.auc_turbo"
    }

    struct ParsedVolcengineResult: Sendable, Equatable {
        let text: String
        let hasDefiniteUtterance: Bool
    }

    static func parseRecognitionPayload(_ data: Data) throws -> ParsedVolcengineResult {
        struct Utterance: Decodable {
            let text: String?
            let definite: Bool?
        }
        struct ResultBody: Decodable {
            let text: String?
            let utterances: [Utterance]?
        }
        struct ResponseEnvelope: Decodable {
            let result: ResultBody?
        }

        do {
            let decoded = try JSONDecoder().decode(ResponseEnvelope.self, from: data)
            let utterances = decoded.result?.utterances ?? []
            let definiteTexts = utterances
                .filter { $0.definite == true }
                .compactMap { $0.text?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let combined = (decoded.result?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let finalText = combined.isEmpty ? definiteTexts.joined() : combined
            return ParsedVolcengineResult(
                text: finalText,
                hasDefiniteUtterance: utterances.contains(where: { $0.definite == true })
            )
        } catch {
            throw ASRProviderError.decodingFailed("Volcengine JSON payload: \(error.localizedDescription)")
        }
    }
}
