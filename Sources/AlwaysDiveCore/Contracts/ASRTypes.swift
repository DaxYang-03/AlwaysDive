import Foundation

/// High-level execution locality for speech recognition.
public enum ASRMode: String, Sendable, Codable, CaseIterable, Equatable, Hashable {
    case local
    case online
}

/// Supported speech recognition wire protocols and local runtimes.
public enum ASRProtocolKind: String, Sendable, Codable, CaseIterable, Equatable, Hashable {
    case localSherpaSenseVoice
    case localQwen3ASR
    case localFunASRNano
    case localWhisperTurbo
    case openAIREST
    case openAIRealtimeWS
    case volcengineFlashREST
    case volcengineStreamingWS
    case dashScopeREST
    case dashScopeRealtimeWS
    case geminiTranscribeREST
    case mistralVoxtralREST
    case customOpenAIREST
    case customRealtimeWS

    public var mode: ASRMode {
        switch self {
        case .localSherpaSenseVoice, .localQwen3ASR, .localFunASRNano, .localWhisperTurbo:
            return .local
        default:
            return .online
        }
    }

    public var isStreaming: Bool {
        switch self {
        case .openAIRealtimeWS, .volcengineStreamingWS, .dashScopeRealtimeWS, .customRealtimeWS:
            return true
        default:
            return false
        }
    }

    public var defaultSampleRate: Int {
        switch self {
        case .openAIRealtimeWS:
            return 24_000
        default:
            return 16_000
        }
    }
}

/// Curated ASR preset definition exposed in Settings and CLI.
public struct ASRPreset: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let id: String
    public let displayName: String
    public let mode: ASRMode
    public let protocolKind: ASRProtocolKind
    public let modelID: String
    public let defaultEndpoint: String
    public let resourceID: String?
    public let keychainKeyName: String?
    public let secondaryKeychainKeyName: String?
    public let sampleRate: Int
    public let estimatedMemoryMB: Int?
    public let summary: String
    public let recommended: Bool

    public init(
        id: String,
        displayName: String,
        mode: ASRMode,
        protocolKind: ASRProtocolKind,
        modelID: String,
        defaultEndpoint: String,
        resourceID: String? = nil,
        keychainKeyName: String? = nil,
        secondaryKeychainKeyName: String? = nil,
        sampleRate: Int = 16_000,
        estimatedMemoryMB: Int? = nil,
        summary: String,
        recommended: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.mode = mode
        self.protocolKind = protocolKind
        self.modelID = modelID
        self.defaultEndpoint = defaultEndpoint
        self.resourceID = resourceID
        self.keychainKeyName = keychainKeyName
        self.secondaryKeychainKeyName = secondaryKeychainKeyName
        self.sampleRate = sampleRate
        self.estimatedMemoryMB = estimatedMemoryMB
        self.summary = summary
        self.recommended = recommended
    }
}

/// Active ASR engine configuration persisted in AppConfig (never stores raw API keys).
public struct ASRConfig: Sendable, Codable, Equatable, Hashable {
    public var presetID: String
    public var mode: ASRMode
    public var protocolKind: ASRProtocolKind
    public var endpoint: String
    public var modelID: String
    public var languageHint: String?
    public var hotwordsPrompt: String?
    public var resourceID: String?
    public var workspaceID: String?
    public var sampleRate: Int
    public var customHeaders: [String: String]
    public var timeoutSeconds: TimeInterval
    public var localRuntimeURL: String
    public var autoManageLocalRuntime: Bool
    public var keychainAccount: String?
    public var secondaryKeychainAccount: String?

    public init(
        presetID: String = "openai-gpt-transcribe",
        mode: ASRMode = .online,
        protocolKind: ASRProtocolKind = .openAIREST,
        endpoint: String = "https://api.openai.com/v1/audio/transcriptions",
        modelID: String = "gpt-transcribe",
        languageHint: String? = nil,
        hotwordsPrompt: String? = "Skydive, ChatGPT, AlwaysDive, Safari, Terminal",
        resourceID: String? = nil,
        workspaceID: String? = nil,
        sampleRate: Int = 16_000,
        customHeaders: [String: String] = [:],
        timeoutSeconds: TimeInterval = 15.0,
        localRuntimeURL: String = "http://127.0.0.1:8765",
        autoManageLocalRuntime: Bool = true,
        keychainAccount: String? = "OPENAI_API_KEY",
        secondaryKeychainAccount: String? = nil
    ) {
        self.presetID = presetID
        self.mode = mode
        self.protocolKind = protocolKind
        self.endpoint = endpoint
        self.modelID = modelID
        self.languageHint = languageHint
        self.hotwordsPrompt = hotwordsPrompt
        self.resourceID = resourceID
        self.workspaceID = workspaceID
        self.sampleRate = sampleRate
        self.customHeaders = customHeaders
        self.timeoutSeconds = timeoutSeconds
        self.localRuntimeURL = localRuntimeURL
        self.autoManageLocalRuntime = autoManageLocalRuntime
        self.keychainAccount = keychainAccount
        self.secondaryKeychainAccount = secondaryKeychainAccount
    }
}

/// Output produced by an ASR provider for a speech segment.
public struct ASRResult: Sendable, Codable, Equatable, Hashable {
    public let text: String
    public let language: String?
    public let latencyMs: Double
    public let audioTags: [String]
    public let providerName: String
    public let isFinal: Bool

    public init(
        text: String,
        language: String? = nil,
        latencyMs: Double,
        audioTags: [String] = [],
        providerName: String,
        isFinal: Bool = true
    ) {
        self.text = text
        self.language = language
        self.latencyMs = latencyMs
        self.audioTags = audioTags
        self.providerName = providerName
        self.isFinal = isFinal
    }

    /// True if transcription is empty or tagged purely as non-speech background audio.
    public var isEffectivelyEmpty: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let nonSpeechTags: Set<String> = ["BGM", "LAUGHTER", "APPLAUSE", "CRY", "SNEEZE", "COUGH"]
        if !audioTags.isEmpty {
            let normalized = Set(audioTags.map { $0.uppercased() })
            if !normalized.isDisjoint(with: nonSpeechTags) && trimmed.count <= 2 {
                return true
            }
        }
        return false
    }
}

/// Standardized error surface for ASR providers.
public enum ASRProviderError: Error, LocalizedError, Sendable, Equatable {
    case missingAPIKey(String)
    case invalidEndpoint(String)
    case httpError(statusCode: Int, message: String)
    case decodingFailed(String)
    case localRuntimeUnavailable(String)
    case webSocketError(String)
    case timeout
    case unsupportedProtocol(ASRProtocolKind)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let key):
            return "Missing API key for \(key)"
        case .invalidEndpoint(let endpoint):
            return "Invalid ASR endpoint: \(endpoint)"
        case .httpError(let statusCode, let message):
            return "ASR HTTP \(statusCode): \(message)"
        case .decodingFailed(let detail):
            return "Failed to decode ASR response: \(detail)"
        case .localRuntimeUnavailable(let detail):
            return "Local ASR runtime unavailable: \(detail)"
        case .webSocketError(let detail):
            return "ASR WebSocket error: \(detail)"
        case .timeout:
            return "ASR request timed out"
        case .unsupportedProtocol(let kind):
            return "Unsupported ASR protocol: \(kind.rawValue)"
        }
    }
}

/// Optional bidirectional streaming session interface for realtime ASR providers.
public protocol StreamingASRSession: Sendable {
    var events: AsyncThrowingStream<ASRResult, Error> { get }
    func sendAudio(_ pcm16Data: Data, sampleRate: Int) async throws
    func commit() async throws
    func close() async
}

/// Unified ASR provider contract implemented by local and online engines.
public protocol ASRProvider: Sendable {
    var providerName: String { get }
    var protocolKind: ASRProtocolKind { get }
    func transcribe(_ segment: SpeechSegment) async throws -> ASRResult
    func healthCheck() async -> Bool
    func openStreamingSession() async throws -> (any StreamingASRSession)?
}

public extension ASRProvider {
    func healthCheck() async -> Bool { true }
    func openStreamingSession() async throws -> (any StreamingASRSession)? { nil }
}
