import Foundation

/// Live state machine status of the AlwaysDive voice gate coordinator.
public enum GateStatus: Sendable, Codable, Equatable, Hashable {
    case idle
    case listening
    case speechDetected
    case transcribing
    case deciding
    case injecting
    /// Retained for decoding older snapshots. An open launcher no longer suspends listening.
    case skydiveActive
    case microphoneBusy
    case microphoneUnavailable
    case paused
    case error(String)

    public var displayTitle: String {
        switch self {
        case .idle:
            return "Idle"
        case .listening:
            return "Listening"
        case .speechDetected:
            return "Speech Detected"
        case .transcribing:
            return "Transcribing"
        case .deciding:
            return "Deciding"
        case .injecting:
            return "Injecting"
        case .skydiveActive:
            return "Skydive Active"
        case .microphoneBusy:
            return "Microphone in Use by Another App"
        case .microphoneUnavailable:
            return "Checking Microphone Availability"
        case .paused:
            return "Paused"
        case .error(let message):
            return "Error: \(message)"
        }
    }

    public var isRunning: Bool {
        switch self {
        case .listening, .speechDetected, .transcribing, .deciding, .injecting, .skydiveActive,
             .microphoneBusy, .microphoneUnavailable:
            return true
        case .idle, .paused, .error:
            return false
        }
    }
}

/// Immutable record of a single evaluated utterance in the voice gate pipeline.
public struct PipelineEvent: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let id: UUID
    public let timestamp: Date
    public let transcript: String
    public let asrLatencyMs: Double
    public let decision: DecisionResult?
    public let injected: Bool
    public let injectionResult: SkydiveInjectionResult?
    public let latencyTotalMs: Double
    public let note: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        transcript: String,
        asrLatencyMs: Double = 0,
        decision: DecisionResult? = nil,
        injected: Bool = false,
        injectionResult: SkydiveInjectionResult? = nil,
        latencyTotalMs: Double,
        note: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.transcript = transcript
        self.asrLatencyMs = asrLatencyMs
        self.decision = decision
        self.injected = injected
        self.injectionResult = injectionResult
        self.latencyTotalMs = latencyTotalMs
        self.note = note
    }
}

/// Observable state snapshot published to the menu bar UI and CLI monitors.
public struct PipelineSnapshot: Sendable, Codable, Equatable, Hashable {
    public let status: GateStatus
    public let inputLevel: Float
    public let skydiveState: SkydiveState
    public let lastEvent: PipelineEvent?
    public let recentEvents: [PipelineEvent]
    /// Only the matching error row can offer manual copying. No command text is published.
    public let unsentCommandEventID: UUID?
    public let activeASRLabel: String
    public let activeDecisionLabel: String
    public let pendingWaitMoreTranscript: String?
    public let updatedAt: Date

    public init(
        status: GateStatus = .idle,
        inputLevel: Float = 0,
        skydiveState: SkydiveState = .notInstalled,
        lastEvent: PipelineEvent? = nil,
        recentEvents: [PipelineEvent] = [],
        unsentCommandEventID: UUID? = nil,
        activeASRLabel: String = "",
        activeDecisionLabel: String = "",
        pendingWaitMoreTranscript: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.status = status
        self.inputLevel = max(0, min(1, inputLevel))
        self.skydiveState = skydiveState
        self.lastEvent = lastEvent
        self.recentEvents = recentEvents
        self.unsentCommandEventID = unsentCommandEventID
        self.activeASRLabel = activeASRLabel
        self.activeDecisionLabel = activeDecisionLabel
        self.pendingWaitMoreTranscript = pendingWaitMoreTranscript
        self.updatedAt = updatedAt
    }
}

/// Secret lookup interface shared across ASR, Decision, and Settings modules.
public protocol SecretStoreProtocol: Sendable {
    func secret(for account: String) -> String?
    func setSecret(_ value: String, for account: String) throws
    func deleteSecret(for account: String) throws
    func hasSecret(for account: String) -> Bool
}

/// Factory protocol implemented by ASR module to build concrete ASR providers.
public protocol ASRProviderBuilding: Sendable {
    func makeProvider(config: ASRConfig, secrets: any SecretStoreProtocol) throws -> any ASRProvider
}

/// Factory protocol implemented by Decision module to build concrete Decision providers.
public protocol DecisionProviderBuilding: Sendable {
    func makeProvider(config: DecisionConfig, secrets: any SecretStoreProtocol) throws -> any DecisionProvider
}

/// Factory protocol implemented by Skydive module to build concrete Skydive bridges.
public protocol SkydiveBridgeBuilding: Sendable {
    func makeBridge(config: SkydiveBridgeConfig) -> any SkydiveBridgeProtocol
}
