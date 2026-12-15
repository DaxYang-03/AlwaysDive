import Foundation

/// ASR provider communicating with the local AlwaysDive sidecar or any local OpenAI-compatible ASR HTTP server.
public struct LocalASRProvider: ASRProvider, Sendable {
    public let config: ASRConfig
    public let protocolKind: ASRProtocolKind
    private let supervisor: LocalASRSupervisor?
    private let session: URLSession

    public var providerName: String {
        "Local ASR (\(config.modelID))"
    }

    public init(
        config: ASRConfig,
        supervisor: LocalASRSupervisor? = nil,
        session: URLSession = .shared
    ) {
        self.config = config
        self.protocolKind = config.protocolKind
        self.supervisor = supervisor
        self.session = session
    }

    public func healthCheck() async -> Bool {
        if let supervisor {
            return await supervisor.isHealthy()
        }
        let base = resolvedBaseURL()
        guard let url = URL(string: "\(base)/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2.0
        do {
            let (data, _) = try await ASRHTTPHelpers.perform(request, session: session)
            let health = try JSONDecoder().decode(LocalRuntimeHealth.self, from: data)
            return health.isHealthy
        } catch {
            return false
        }
    }

    public func transcribe(_ segment: SpeechSegment) async throws -> ASRResult {
        let modelID = resolvedLocalModelID()
        if config.autoManageLocalRuntime, let supervisor {
            try await supervisor.ensureReadyForTranscription(modelID: modelID)
        }

        let endpointURL = try await resolvedTranscriptionURL(activeSupervisor: supervisor)
        let start = DispatchTime.now()

        let wavData = segment.sampleRate == 16_000
            ? segment.wavData()
            : segment.resampledWAVData(to: 16_000)

        var multipart = MultipartFormDataBuilder()
        multipart.addFile(name: "file", filename: "segment.wav", mimeType: "audio/wav", data: wavData)
        multipart.addField(name: "model", value: modelID)
        if let language = config.languageHint, !language.isEmpty {
            multipart.addField(name: "language", value: language)
        }
        if let prompt = config.hotwordsPrompt, !prompt.isEmpty {
            multipart.addField(name: "prompt", value: prompt)
        }
        multipart.addField(name: "response_format", value: "json")

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        request.setValue(multipart.contentTypeHeader, forHTTPHeaderField: "Content-Type")
        ASRHTTPHelpers.applyCustomHeaders(config.customHeaders, to: &request)
        request.httpBody = multipart.finalize()

        let (data, _) = try await ASRHTTPHelpers.perform(request, session: session)
        let latencyMs = ASRHTTPHelpers.elapsedMilliseconds(since: start)

        struct LocalTranscriptionResponse: Decodable {
            let text: String
            let language: String?
            let audioTags: [String]?

            enum CodingKeys: String, CodingKey {
                case text
                case language
                case audioTags = "audio_tags"
            }
        }

        do {
            let decoded = try JSONDecoder().decode(LocalTranscriptionResponse.self, from: data)
            return ASRResult(
                text: decoded.text.trimmingCharacters(in: .whitespacesAndNewlines),
                language: decoded.language,
                latencyMs: latencyMs,
                audioTags: decoded.audioTags ?? [],
                providerName: providerName,
                isFinal: true
            )
        } catch {
            throw ASRProviderError.decodingFailed("Local ASR JSON: \(error.localizedDescription)")
        }
    }

    private func resolvedBaseURL() -> String {
        let base = config.localRuntimeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.isEmpty {
            return base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return "http://127.0.0.1:8765"
    }

    func resolvedTranscriptionURL(activeSupervisor: LocalASRSupervisor?) async throws -> URL {
        let defaultPresetEndpoint = "http://127.0.0.1:8765/v1/audio/transcriptions"
        let runtimeDefaultEndpoint = "\(resolvedBaseURL())/v1/audio/transcriptions"
        let endpoint = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)

        let usesManagedEndpoint = endpoint.isEmpty
            || endpoint == defaultPresetEndpoint
            || endpoint == runtimeDefaultEndpoint

        if usesManagedEndpoint, let activeSupervisor {
            let liveBase = await activeSupervisor.activeBaseURL()
            let baseString = liveBase.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return try ASRHTTPHelpers.buildURL("\(baseString)/v1/audio/transcriptions")
        }
        return try resolvedTranscriptionURL()
    }

    func resolvedTranscriptionURL() throws -> URL {
        let defaultPresetEndpoint = "http://127.0.0.1:8765/v1/audio/transcriptions"
        let endpoint = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !endpoint.isEmpty,
           endpoint != defaultPresetEndpoint,
           (endpoint.hasPrefix("http://") || endpoint.hasPrefix("https://"))
        {
            return try ASRHTTPHelpers.buildURL(endpoint)
        }
        return try ASRHTTPHelpers.buildURL("\(resolvedBaseURL())/v1/audio/transcriptions")
    }

    private func resolvedLocalModelID() -> String {
        let trimmed = config.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        switch protocolKind {
        case .localSherpaSenseVoice:
            return "sensevoice-small"
        case .localQwen3ASR:
            return "qwen3-asr-0.6b"
        case .localFunASRNano:
            return "fun-asr-nano"
        case .localWhisperTurbo:
            return "whisper-large-v3-turbo"
        default:
            return "sensevoice-small"
        }
    }
}
