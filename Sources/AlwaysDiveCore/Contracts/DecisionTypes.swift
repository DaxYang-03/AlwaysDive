import Foundation

/// Execution locality for the intent gating decision model.
public enum DecisionMode: String, Sendable, Codable, CaseIterable, Equatable, Hashable {
    case cloud
    case local
}

/// Supported Jev / Decision / lightweight local gating protocols.
public enum DecisionProtocolKind: String, Sendable, Codable, CaseIterable, Equatable, Hashable {
    case openAIDecisions
    case geminiDecisions
    case typeSafeJev
    case cloudflareClef
    case ollamaSystemOne
    case localChatGate
    case customSystemOne

    public var mode: DecisionMode {
        switch self {
        case .openAIDecisions, .geminiDecisions, .typeSafeJev, .cloudflareClef:
            return .cloud
        case .ollamaSystemOne, .localChatGate, .customSystemOne:
            return .local
        }
    }
}

/// Curated Decision model preset exposed in Settings and CLI.
public struct DecisionPreset: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let id: String
    public let displayName: String
    public let mode: DecisionMode
    public let protocolKind: DecisionProtocolKind
    public let modelID: String
    public let defaultEndpoint: String
    public let keychainKeyName: String?
    public let estimatedMemoryMB: Int?
    public let summary: String
    public let recommended: Bool

    public init(
        id: String,
        displayName: String,
        mode: DecisionMode,
        protocolKind: DecisionProtocolKind,
        modelID: String,
        defaultEndpoint: String,
        keychainKeyName: String? = nil,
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
        self.keychainKeyName = keychainKeyName
        self.estimatedMemoryMB = estimatedMemoryMB
        self.summary = summary
        self.recommended = recommended
    }
}

/// Active Decision model configuration persisted in AppConfig (never stores raw API keys).
public struct DecisionConfig: Sendable, Codable, Equatable, Hashable {
    public var presetID: String
    public var mode: DecisionMode
    public var protocolKind: DecisionProtocolKind
    public var endpoint: String
    public var modelID: String
    public var triggerThreshold: Double
    public var contextWindowSeconds: TimeInterval
    public var waitMoreTimeoutSeconds: TimeInterval
    public var cloudflareAccountID: String?
    public var customSystemPrompt: String?
    public var customHeaders: [String: String]
    public var timeoutSeconds: TimeInterval
    public var keychainAccount: String?
    public var stripWakePrefixes: Bool

    public init(
        presetID: String = "openai-gpt-6-luna",
        mode: DecisionMode = .cloud,
        protocolKind: DecisionProtocolKind = .openAIDecisions,
        endpoint: String = "https://api.openai.com/v1/decisions",
        modelID: String = "gpt-6-luna",
        triggerThreshold: Double = 0.75,
        contextWindowSeconds: TimeInterval = 15.0,
        waitMoreTimeoutSeconds: TimeInterval = 2.5,
        cloudflareAccountID: String? = nil,
        customSystemPrompt: String? = nil,
        customHeaders: [String: String] = [:],
        timeoutSeconds: TimeInterval = 10.0,
        keychainAccount: String? = "OPENAI_API_KEY",
        stripWakePrefixes: Bool = false
    ) {
        self.presetID = presetID
        self.mode = mode
        self.protocolKind = protocolKind
        self.endpoint = endpoint
        self.modelID = modelID
        self.triggerThreshold = triggerThreshold
        self.contextWindowSeconds = contextWindowSeconds
        self.waitMoreTimeoutSeconds = waitMoreTimeoutSeconds
        self.cloudflareAccountID = cloudflareAccountID
        self.customSystemPrompt = customSystemPrompt
        self.customHeaders = customHeaders
        self.timeoutSeconds = timeoutSeconds
        self.keychainAccount = keychainAccount
        self.stripWakePrefixes = stripWakePrefixes
    }

    private enum CodingKeys: String, CodingKey {
        case presetID
        case mode
        case protocolKind
        case endpoint
        case modelID
        case triggerThreshold
        case contextWindowSeconds
        case waitMoreTimeoutSeconds
        case cloudflareAccountID
        case customSystemPrompt
        case customHeaders
        case timeoutSeconds
        case keychainAccount
        case stripWakePrefixes
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DecisionConfig()
        self.presetID = try container.decodeIfPresent(String.self, forKey: .presetID) ?? defaults.presetID
        self.mode = try container.decodeIfPresent(DecisionMode.self, forKey: .mode) ?? defaults.mode
        self.protocolKind = try container.decodeIfPresent(DecisionProtocolKind.self, forKey: .protocolKind) ?? defaults.protocolKind
        self.endpoint = try container.decodeIfPresent(String.self, forKey: .endpoint) ?? defaults.endpoint
        self.modelID = try container.decodeIfPresent(String.self, forKey: .modelID) ?? defaults.modelID
        self.triggerThreshold = try container.decodeIfPresent(Double.self, forKey: .triggerThreshold) ?? defaults.triggerThreshold
        self.contextWindowSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .contextWindowSeconds) ?? defaults.contextWindowSeconds
        self.waitMoreTimeoutSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .waitMoreTimeoutSeconds) ?? defaults.waitMoreTimeoutSeconds
        self.cloudflareAccountID = try container.decodeIfPresent(String.self, forKey: .cloudflareAccountID)
        self.customSystemPrompt = try container.decodeIfPresent(String.self, forKey: .customSystemPrompt)
        self.customHeaders = try container.decodeIfPresent([String: String].self, forKey: .customHeaders) ?? [:]
        self.timeoutSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .timeoutSeconds) ?? defaults.timeoutSeconds
        self.keychainAccount = try container.decodeIfPresent(String.self, forKey: .keychainAccount)
        self.stripWakePrefixes = try container.decodeIfPresent(Bool.self, forKey: .stripWakePrefixes) ?? false
    }
}

/// Input context evaluated by a DecisionProvider.
public struct DecisionContext: Sendable, Codable, Equatable, Hashable {
    public let transcript: String
    public let recentTranscripts: [String]
    public let foregroundAppName: String?
    /// Legacy wire field. Live recognition never samples the target window or includes it in a prompt.
    public let skydiveState: SkydiveState
    public let secondsSinceLastTrigger: TimeInterval?
    public let audioTags: [String]

    public init(
        transcript: String,
        recentTranscripts: [String] = [],
        foregroundAppName: String? = nil,
        skydiveState: SkydiveState = .closed,
        secondsSinceLastTrigger: TimeInterval? = nil,
        audioTags: [String] = []
    ) {
        self.transcript = transcript
        self.recentTranscripts = recentTranscripts
        self.foregroundAppName = foregroundAppName
        self.skydiveState = skydiveState
        self.secondsSinceLastTrigger = secondsSinceLastTrigger
        self.audioTags = audioTags
    }
}

/// Canonical routing outcome emitted by the intent gate.
public enum DecisionRoute: String, Sendable, Codable, CaseIterable, Equatable, Hashable {
    case triggerSkydive = "trigger_skydive"
    case ignore = "ignore"
    case waitMore = "wait_more"
}

/// Structured decision outcome from a Jev / Decision model.
public struct DecisionResult: Sendable, Codable, Equatable, Hashable {
    public let route: DecisionRoute
    public let triggerProbability: Double
    public let confidence: Double
    public let cleanedCommand: String
    public let latencyMs: Double
    public let rawSummary: String
    public let providerName: String

    public init(
        route: DecisionRoute,
        triggerProbability: Double,
        confidence: Double,
        cleanedCommand: String,
        latencyMs: Double,
        rawSummary: String = "",
        providerName: String
    ) {
        self.route = route
        self.triggerProbability = max(0.0, min(1.0, triggerProbability))
        self.confidence = max(0.0, min(1.0, confidence))
        self.cleanedCommand = cleanedCommand
        self.latencyMs = latencyMs
        self.rawSummary = rawSummary
        self.providerName = providerName
    }
}

/// Standardized error surface for Decision providers.
public enum DecisionProviderError: Error, LocalizedError, Sendable, Equatable {
    case missingAPIKey(String)
    case invalidEndpoint(String)
    case httpError(statusCode: Int, message: String)
    case decodingFailed(String)
    case timeout
    case unsupportedProtocol(DecisionProtocolKind)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let key):
            return "Missing API key for \(key)"
        case .invalidEndpoint(let endpoint):
            return "Invalid Decision endpoint: \(endpoint)"
        case .httpError(let statusCode, let message):
            return "Decision HTTP \(statusCode): \(message)"
        case .decodingFailed(let detail):
            return "Failed to decode Decision response: \(detail)"
        case .timeout:
            return "Decision request timed out"
        case .unsupportedProtocol(let kind):
            return "Unsupported Decision protocol: \(kind.rawValue)"
        }
    }
}

/// Unified intent gate provider contract.
public protocol DecisionProvider: Sendable {
    var providerName: String { get }
    var protocolKind: DecisionProtocolKind { get }
    func decide(_ context: DecisionContext) async throws -> DecisionResult
    func healthCheck() async -> Bool
}

public extension DecisionProvider {
    func healthCheck() async -> Bool { true }
}
