import Foundation

/// OpenAI LLM-ASR provider supporting `gpt-transcribe` REST and `gpt-live-transcribe` Realtime WebSocket.
public struct OpenAIASRProvider: ASRProvider, Sendable {
    public let config: ASRConfig
    public let protocolKind: ASRProtocolKind
    private let secrets: any SecretStoreProtocol
    private let session: URLSession

    public var providerName: String {
        "OpenAI ASR (\(config.modelID))"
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
        case .openAIRealtimeWS, .customRealtimeWS:
            return try await transcribeOverRealtimeWS(segment)
        default:
            return try await transcribeOverREST(segment)
        }
    }

    public func openStreamingSession() async throws -> (any StreamingASRSession)? {
        guard protocolKind == .openAIRealtimeWS || protocolKind == .customRealtimeWS else {
            return nil
        }
        let apiKey = try ASRHTTPHelpers.resolveSecret(
            primaryAccount: config.keychainAccount,
            fallbackAccount: "OPENAI_API_KEY",
            secrets: secrets
        )
        let wsURL = try Self.validatedRealtimeURL(from: config.endpoint)
        let targetRate = config.sampleRate > 0 ? config.sampleRate : 24_000
        let realtimeSession = OpenAIRealtimeTranscriptionSession(
            url: wsURL,
            apiKey: apiKey,
            modelID: config.modelID.isEmpty ? "gpt-live-transcribe" : config.modelID,
            sampleRate: targetRate,
            languageHint: config.languageHint,
            prompt: config.hotwordsPrompt,
            customHeaders: config.customHeaders,
            providerName: providerName,
            session: session
        )
        try await realtimeSession.connect()
        return realtimeSession
    }

    // MARK: - REST (`gpt-transcribe`)

    private func transcribeOverREST(_ segment: SpeechSegment) async throws -> ASRResult {
        let apiKey = try ASRHTTPHelpers.resolveSecret(
            primaryAccount: config.keychainAccount,
            fallbackAccount: "OPENAI_API_KEY",
            secrets: secrets
        )
        let url = try ASRHTTPHelpers.buildURL(
            config.endpoint.isEmpty ? "https://api.openai.com/v1/audio/transcriptions" : config.endpoint
        )
        let start = DispatchTime.now()

        let wavData = segment.wavData()
        var multipart = MultipartFormDataBuilder()
        multipart.addFile(name: "file", filename: "audio.wav", mimeType: "audio/wav", data: wavData)
        multipart.addField(name: "model", value: config.modelID.isEmpty ? "gpt-transcribe" : config.modelID)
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
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(multipart.contentTypeHeader, forHTTPHeaderField: "Content-Type")
        ASRHTTPHelpers.applyCustomHeaders(config.customHeaders, to: &request)
        request.httpBody = multipart.finalize()

        let (data, _) = try await ASRHTTPHelpers.perform(request, session: session)
        let latencyMs = ASRHTTPHelpers.elapsedMilliseconds(since: start)

        struct LanguageEntry: Decodable {
            let code: String?

            init(from decoder: any Decoder) throws {
                if let single = try? decoder.singleValueContainer(),
                   let str = try? single.decode(String.self)
                {
                    self.code = str
                    return
                }
                if let keyed = try? decoder.container(keyedBy: CodingKeys.self) {
                    self.code = (try? keyed.decodeIfPresent(String.self, forKey: .code))
                        ?? (try? keyed.decodeIfPresent(String.self, forKey: .language))
                    return
                }
                self.code = nil
            }

            enum CodingKeys: String, CodingKey {
                case code
                case language
            }
        }

        struct OpenAIRESTResponse: Decodable {
            let text: String
            let language: String?
            let languages: [LanguageEntry]?
        }

        do {
            let decoded = try JSONDecoder().decode(OpenAIRESTResponse.self, from: data)
            let detectedLanguage = decoded.language
                ?? decoded.languages?.compactMap(\.code).first(where: { !$0.isEmpty })
            return ASRResult(
                text: decoded.text.trimmingCharacters(in: .whitespacesAndNewlines),
                language: detectedLanguage,
                latencyMs: latencyMs,
                providerName: providerName,
                isFinal: true
            )
        } catch {
            throw ASRProviderError.decodingFailed("OpenAI transcription JSON: \(error.localizedDescription)")
        }
    }

    // MARK: - One-shot over Realtime WS (`gpt-live-transcribe`)

    private func transcribeOverRealtimeWS(_ segment: SpeechSegment) async throws -> ASRResult {
        guard let streaming = try await openStreamingSession() else {
            throw ASRProviderError.unsupportedProtocol(protocolKind)
        }
        let targetRate = config.sampleRate > 0 ? config.sampleRate : 24_000
        return try await ASRHTTPHelpers.transcribeSegmentOverStream(
            segment,
            session: streaming,
            targetSampleRate: targetRate,
            providerName: providerName,
            accumulateDeltas: true
        )
    }

    // MARK: - Verified Wire Helpers (Public for Contract Tests)

    /// Validates that OpenAI Realtime transcription URLs use `?intent=transcription` and never `?model=`.
    public static func validatedRealtimeURL(from raw: String) throws -> URL {
        let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = candidate.isEmpty ? "wss://api.openai.com/v1/realtime?intent=transcription" : candidate
        guard var components = URLComponents(string: resolved),
              let scheme = components.scheme?.lowercased(),
              scheme == "wss" || scheme == "ws"
        else {
            throw ASRProviderError.invalidEndpoint(raw)
        }

        var items = components.queryItems ?? []
        if components.host?.contains("openai.com") == true {
            items.removeAll { $0.name == "model" }
            if !items.contains(where: { $0.name == "intent" }) {
                items.append(URLQueryItem(name: "intent", value: "transcription"))
            }
            components.queryItems = items
        }

        guard let finalURL = components.url else {
            throw ASRProviderError.invalidEndpoint(raw)
        }
        return finalURL
    }

    /// Builds the OpenAI Realtime `session.update` JSON payload for `gpt-live-transcribe`.
    public static func makeRealtimeSessionUpdateJSON(
        modelID: String,
        sampleRate: Int = 24_000,
        languageHint: String? = nil,
        prompt: String? = nil
    ) throws -> String {
        var transcription: [String: Any] = ["model": modelID]
        if let languageHint, !languageHint.isEmpty {
            transcription["language"] = languageHint
        }
        if let prompt, !prompt.isEmpty {
            transcription["prompt"] = prompt
        }

        let payload: [String: Any] = [
            "type": "session.update",
            "session": [
                "type": "transcription",
                "audio": [
                    "input": [
                        "format": [
                            "type": "audio/pcm",
                            "rate": sampleRate,
                        ],
                        "transcription": transcription,
                        "turn_detection": NSNull(),
                    ],
                ],
            ],
        ]

        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else {
            throw ASRProviderError.decodingFailed("Unable to UTF-8 encode session.update")
        }
        return text
    }

    public static func makeAudioAppendJSON(pcmData: Data) throws -> String {
        let payload: [String: Any] = [
            "type": "input_audio_buffer.append",
            "audio": pcmData.base64EncodedString(),
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else {
            throw ASRProviderError.decodingFailed("Unable to encode input_audio_buffer.append")
        }
        return text
    }

    /// Parses an OpenAI Realtime server event JSON string into an `ASRResult` if it carries transcription output.
    public static func parseRealtimeServerEvent(
        _ jsonString: String,
        providerName: String
    ) throws -> ASRResult? {
        guard let data = jsonString.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let eventType = object["type"] as? String
        else {
            return nil
        }

        switch eventType {
        case "conversation.item.input_audio_transcription.delta":
            let delta = object["delta"] as? String ?? ""
            guard !delta.isEmpty else { return nil }
            return ASRResult(text: delta, latencyMs: 0, providerName: providerName, isFinal: false)

        case "conversation.item.input_audio_transcription.completed":
            let transcript = object["transcript"] as? String ?? ""
            return ASRResult(text: transcript, latencyMs: 0, providerName: providerName, isFinal: true)

        case "error":
            let errObj = object["error"] as? [String: Any]
            let msg = (errObj?["message"] as? String) ?? "Realtime transcription error"
            throw ASRProviderError.webSocketError(msg)

        default:
            return nil
        }
    }
}
