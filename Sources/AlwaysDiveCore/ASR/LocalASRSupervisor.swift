import Foundation

/// Health report returned by the AlwaysDive local Python ASR and VAD runtime.
public struct LocalRuntimeHealth: Sendable, Codable, Equatable, Hashable {
    public let status: String
    public let service: String?
    public let loadedModel: String?
    public let cacheDir: String
    public let backends: [String: Bool]

    public var isHealthy: Bool {
        let statusOK = status.lowercased() == "ok"
        let serviceOK = service == nil || service == "alwaysdive-local-asr"
        return statusOK && serviceOK
    }

    enum CodingKeys: String, CodingKey {
        case status
        case service
        case loadedModel = "loaded_model"
        case cacheDir = "cache_dir"
        case backends
    }

    public init(
        status: String,
        service: String? = "alwaysdive-local-asr",
        loadedModel: String? = nil,
        cacheDir: String = "",
        backends: [String: Bool] = [:]
    ) {
        self.status = status
        self.service = service
        self.loadedModel = loadedModel
        self.cacheDir = cacheDir
        self.backends = backends
    }
}

/// Download and availability state for a single local ASR or VAD preset.
public struct LocalModelStatus: Sendable, Codable, Identifiable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let runtime: String
    public let sizeHintMB: Int
    public let installed: Bool
    public let localPath: String
    public let source: String

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case runtime
        case sizeHintMB = "size_hint_mb"
        case installed
        case localPath = "local_path"
        case source
    }
}

/// Manages the lifecycle of the optional local `runtime/local-asr` HTTP sidecar process.
public actor LocalASRSupervisor {
    public let baseURL: String
    var currentBaseURL: String
    let runtimeDirectory: URL?
    private let session: URLSession
    var process: Process?
    private var activeExtras: Set<String> = []
    private var ensuredModels: Set<String> = []
    let logFileURL: URL

    public init(
        baseURL: String = "http://127.0.0.1:8765",
        runtimeDirectory: URL? = nil,
        session: URLSession = .shared
    ) {
        let normalized = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.baseURL = normalized
        self.currentBaseURL = normalized
        self.runtimeDirectory = runtimeDirectory
        self.session = session
        self.logFileURL = LocalASRProcessEnvironment.defaultLogFileURL()
    }

    public var isManagedProcessRunning: Bool {
        process?.isRunning ?? false
    }

    /// Returns the currently bound runtime base URL (falling back to preferred `baseURL` if not yet launched).
    public func activeBaseURL() -> URL {
        if let url = URL(string: currentBaseURL) {
            return url
        }
        if let preferred = URL(string: baseURL) {
            return preferred
        }
        return URL(fileURLWithPath: "/")
    }

    /// Checks whether the local ASR HTTP server is reachable and reports healthy AlwaysDive status.
    public func health() async -> LocalRuntimeHealth? {
        if let primary = await probeHealth(at: currentBaseURL) {
            return primary
        }
        if currentBaseURL != baseURL, process == nil {
            if let preferred = await probeHealth(at: baseURL) {
                currentBaseURL = baseURL
                return preferred
            }
        }
        return nil
    }

    public func isHealthy() async -> Bool {
        await health()?.isHealthy ?? false
    }

    /// Ensures the local sidecar is running with all Python backends needed for `requiredModelID`.
    /// Automatically selects a free loopback port if the preferred port is held by an unrelated process.
    public func ensureRunning(
        requiredModelID: String? = nil,
        timeoutSeconds: TimeInterval = 30.0
    ) async throws {
        let requiredBackend = LocalASRProcessEnvironment.requiredBackendKey(for: requiredModelID)
        let neededExtras = Set(LocalASRProcessEnvironment.requiredExtras(for: requiredModelID))

        if let currentHealth = await health(), currentHealth.isHealthy {
            let backendReady = requiredBackend.map { currentHealth.backends[$0] == true } ?? true
            if backendReady {
                return
            }
            if process?.isRunning == true {
                await stop()
            } else {
                throw ASRProviderError.localRuntimeUnavailable(
                    "External local ASR server at \(currentBaseURL) is missing required backend '\(requiredBackend ?? "unknown")'. Restart it with: uv sync --extra \(neededExtras.sorted().joined(separator: " --extra "))"
                )
            }
        }

        let dir = try requireRuntimeDirectory()
        let mergedExtras = activeExtras.union(neededExtras).sorted()
        let pythonExecutable = try await ensurePythonEnvironment(in: dir, extras: mergedExtras)

        let maxAttempts = 3
        var lastError: Error?

        for attempt in 0..<maxAttempts {
            let launchBaseURL = resolveLaunchBaseURL(useEphemeralFallback: attempt > 0)
            currentBaseURL = launchBaseURL

            do {
                try startServerProcess(
                    pythonExecutable: pythonExecutable,
                    runtimeDir: dir,
                    targetBaseURL: launchBaseURL
                )
                try await waitUntilHealthy(timeoutSeconds: timeoutSeconds)
                activeExtras.formUnion(mergedExtras)
                return
            } catch {
                lastError = error
                await stop(resetBaseURL: false)
                let tail = LocalASRProcessEnvironment.tailLogFile(logFileURL).lowercased()
                let isBindCollision = tail.contains("address already in use") || tail.contains("errno 48")
                if isBindCollision && attempt + 1 < maxAttempts {
                    continue
                }
                throw error
            }
        }

        throw lastError ?? ASRProviderError.localRuntimeUnavailable(
            "Unable to start local ASR server on an available loopback port."
        )
    }

    /// Queries installed and available local models from the sidecar.
    public func listModels() async throws -> [LocalModelStatus] {
        guard let url = URL(string: "\(currentBaseURL)/models") else {
            throw ASRProviderError.invalidEndpoint("\(currentBaseURL)/models")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5.0
        let (data, _) = try await ASRHTTPHelpers.perform(request, session: session)

        struct ModelsEnvelope: Decodable {
            let models: [LocalModelStatus]
        }

        do {
            return try JSONDecoder().decode(ModelsEnvelope.self, from: data).models
        } catch {
            throw ASRProviderError.decodingFailed("Local /models response: \(error.localizedDescription)")
        }
    }

    /// Ensures the required backend extra is synced, starts the server, and downloads/verifies the model.
    public func ensureModel(modelID: String, timeoutSeconds: TimeInterval = 600.0) async throws -> String {
        try await ensureRunning(requiredModelID: modelID)
        guard let url = URL(string: "\(currentBaseURL)/models/ensure") else {
            throw ASRProviderError.invalidEndpoint("\(currentBaseURL)/models/ensure")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": modelID])

        let (data, _) = try await ASRHTTPHelpers.perform(request, session: session)

        struct EnsureResponse: Decodable {
            let localPath: String
            enum CodingKeys: String, CodingKey {
                case localPath = "local_path"
            }
        }

        do {
            let path = try JSONDecoder().decode(EnsureResponse.self, from: data).localPath
            ensuredModels.insert(modelID)
            return path
        } catch {
            throw ASRProviderError.decodingFailed("Local /models/ensure response: \(error.localizedDescription)")
        }
    }

    /// Fast path used before transcription: guarantees runtime + model weights once per model ID.
    public func ensureReadyForTranscription(modelID: String) async throws {
        try await ensureRunning(requiredModelID: modelID)
        if !ensuredModels.contains(modelID) {
            _ = try await ensureModel(modelID: modelID)
        }
    }

    /// Terminates the managed sidecar process cleanly if this supervisor started it.
    public func stop() async {
        await stop(resetBaseURL: true)
    }

    func stop(resetBaseURL: Bool) async {
        if let proc = process {
            if proc.isRunning {
                proc.terminate()
                let deadline = Date().addingTimeInterval(2.0)
                while proc.isRunning && Date() < deadline {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
            process = nil
        }
        if resetBaseURL {
            currentBaseURL = baseURL
        }
    }

    private func probeHealth(at targetBase: String) async -> LocalRuntimeHealth? {
        guard let url = URL(string: "\(targetBase)/health") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2.0
        do {
            let (data, _) = try await ASRHTTPHelpers.perform(request, session: session)
            let decoded = try JSONDecoder().decode(LocalRuntimeHealth.self, from: data)
            return decoded.isHealthy ? decoded : nil
        } catch {
            return nil
        }
    }

    private func waitUntilHealthy(timeoutSeconds: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if let proc = process, !proc.isRunning {
                let tail = LocalASRProcessEnvironment.tailLogFile(logFileURL)
                throw ASRProviderError.localRuntimeUnavailable(
                    LocalASRProcessEnvironment.summarizeFailure(
                        stage: "Local ASR server",
                        exitCode: proc.terminationStatus,
                        logTail: tail
                    )
                )
            }
            if let currentHealth = await probeHealth(at: currentBaseURL), currentHealth.isHealthy {
                return
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }

        let tail = LocalASRProcessEnvironment.tailLogFile(logFileURL)
        let hint = tail.isEmpty ? "" : " Log: \(tail)"
        throw ASRProviderError.localRuntimeUnavailable(
            "Timed out waiting for local ASR server at \(currentBaseURL).\(hint)"
        )
    }
}
