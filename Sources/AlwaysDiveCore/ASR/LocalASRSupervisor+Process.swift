import Foundation

/// Environment synchronization, runtime discovery, and child-process spawning for `LocalASRSupervisor`.
extension LocalASRSupervisor {
    func ensurePythonEnvironment(
        in runtimeDir: URL,
        extras: [String],
        syncTimeoutSeconds: TimeInterval = 240.0
    ) async throws -> URL {
        let venvPath = LocalASRProcessEnvironment.defaultVenvPath()
        let pythonURL = URL(fileURLWithPath: "\(venvPath)/bin/python")
        let sanitizedEnv = LocalASRProcessEnvironment.sanitizedEnvironment(venvPath: venvPath)

        if FileManager.default.isExecutableFile(atPath: pythonURL.path),
           await pythonEnvironmentHasExtras(pythonURL: pythonURL, extras: extras, env: sanitizedEnv)
        {
            return pythonURL
        }

        guard let uvExecutable = LocalASRProcessEnvironment.locateUVExecutable(environment: sanitizedEnv) else {
            throw ASRProviderError.localRuntimeUnavailable(
                "Could not locate 'uv' binary to prepare local ASR environment. Install uv from https://docs.astral.sh/uv/."
            )
        }

        var args = ["sync", "--frozen", "--no-dev"]
        for extra in extras {
            args.append("--extra")
            args.append(extra)
        }

        try await runAndWait(
            executable: uvExecutable,
            arguments: args,
            workingDirectory: runtimeDir,
            environment: sanitizedEnv,
            stageName: "Local ASR dependency setup",
            timeoutSeconds: syncTimeoutSeconds
        )

        guard FileManager.default.isExecutableFile(atPath: pythonURL.path) else {
            throw ASRProviderError.localRuntimeUnavailable(
                "Python environment sync completed but \(pythonURL.path) was not created."
            )
        }
        return pythonURL
    }

    func pythonEnvironmentHasExtras(
        pythonURL: URL,
        extras: [String],
        env: [String: String]
    ) async -> Bool {
        var imports = ["fastapi", "uvicorn", "multipart", "numpy"]
        if extras.contains("sherpa") { imports.append("sherpa_onnx") }
        if extras.contains("mlx") { imports.append(contentsOf: ["mlx_audio", "huggingface_hub"]) }
        if extras.contains("whisper") { imports.append(contentsOf: ["faster_whisper", "huggingface_hub"]) }

        let probeScript = imports.map { "import \($0)" }.joined(separator: "; ")
        let proc = Process()
        proc.executableURL = pythonURL
        proc.arguments = ["-c", probeScript]
        proc.environment = env
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return false
        }

        let deadline = Date().addingTimeInterval(15.0)
        while proc.isRunning {
            if Date() >= deadline || Task.isCancelled {
                proc.terminate()
                return false
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return proc.terminationStatus == 0
    }

    func runAndWait(
        executable: URL,
        arguments: [String],
        workingDirectory: URL,
        environment: [String: String],
        stageName: String,
        timeoutSeconds: TimeInterval
    ) async throws {
        let logHandle = openFreshLogHandle()
        let proc = Process()
        proc.executableURL = executable
        proc.currentDirectoryURL = workingDirectory
        proc.arguments = arguments
        proc.environment = environment
        proc.standardOutput = logHandle
        proc.standardError = logHandle

        do {
            try proc.run()
        } catch {
            try? logHandle.close()
            throw ASRProviderError.localRuntimeUnavailable(
                "Failed to launch \(stageName): \(error.localizedDescription)"
            )
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while proc.isRunning {
            if Task.isCancelled {
                proc.terminate()
                try? logHandle.close()
                throw CancellationError()
            }
            if Date() >= deadline {
                proc.terminate()
                try? logHandle.close()
                let tail = LocalASRProcessEnvironment.tailLogFile(logFileURL)
                throw ASRProviderError.localRuntimeUnavailable(
                    "\(stageName) timed out after \(Int(timeoutSeconds))s. \(tail)"
                )
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }

        try? logHandle.close()
        guard proc.terminationStatus == 0 else {
            let tail = LocalASRProcessEnvironment.tailLogFile(logFileURL)
            throw ASRProviderError.localRuntimeUnavailable(
                LocalASRProcessEnvironment.summarizeFailure(
                    stage: stageName,
                    exitCode: proc.terminationStatus,
                    logTail: tail
                )
            )
        }
    }

    func resolveLaunchBaseURL(useEphemeralFallback: Bool) -> String {
        guard let parsed = URL(string: baseURL),
              ASRHTTPHelpers.isLoopbackHost(parsed.host)
        else {
            return baseURL
        }
        let host = parsed.host ?? "127.0.0.1"
        let preferredPort = parsed.port ?? 8765
        let chosenPort: Int?
        if useEphemeralFallback {
            chosenPort = LocalASRProcessEnvironment.bindEphemeralLoopbackPort(host: host)
        } else {
            chosenPort = LocalASRProcessEnvironment.selectAvailableLoopbackPort(
                preferred: preferredPort,
                host: host
            )
        }
        guard let port = chosenPort else { return baseURL }
        return LocalASRProcessEnvironment.replacePort(in: baseURL, with: port)
    }

    func startServerProcess(pythonExecutable: URL, runtimeDir: URL, targetBaseURL: String) throws {
        let parsed = URL(string: targetBaseURL)
        let host = parsed?.host ?? "127.0.0.1"
        let port = parsed?.port ?? 8765

        let venvPath = LocalASRProcessEnvironment.defaultVenvPath()
        let sanitizedEnv = LocalASRProcessEnvironment.sanitizedEnvironment(venvPath: venvPath)
        let logHandle = openFreshLogHandle()

        let proc = Process()
        proc.executableURL = pythonExecutable
        proc.currentDirectoryURL = runtimeDir
        proc.arguments = [
            "server.py",
            "--host",
            host,
            "--port",
            String(port),
        ]
        proc.environment = sanitizedEnv
        proc.standardOutput = logHandle
        proc.standardError = logHandle

        do {
            try proc.run()
        } catch {
            try? logHandle.close()
            throw ASRProviderError.localRuntimeUnavailable(
                "Failed to launch local ASR server: \(error.localizedDescription)"
            )
        }
        try? logHandle.close()
        self.process = proc
    }

    func openFreshLogHandle() -> FileHandle {
        FileManager.default.createFile(atPath: logFileURL.path, contents: nil)
        if let handle = try? FileHandle(forWritingTo: logFileURL) {
            return handle
        }
        return FileHandle.nullDevice
    }

    func requireRuntimeDirectory() throws -> URL {
        guard let dir = resolveRuntimeDirectory() else {
            throw ASRProviderError.localRuntimeUnavailable(
                "Could not locate runtime/local-asr directory. Set ALWAYSDIVE_LOCAL_ASR_DIR or start an external local ASR server at \(baseURL)."
            )
        }
        return dir
    }

    func resolveRuntimeDirectory() -> URL? {
        let fm = FileManager.default
        if let explicit = runtimeDirectory,
           fm.fileExists(atPath: explicit.appendingPathComponent("server.py").path)
        {
            return explicit
        }

        if let envDir = ProcessInfo.processInfo.environment["ALWAYSDIVE_LOCAL_ASR_DIR"], !envDir.isEmpty {
            let candidate = URL(fileURLWithPath: envDir)
            if fm.fileExists(atPath: candidate.appendingPathComponent("server.py").path) {
                return candidate
            }
        }

        if let resourceURL = Bundle.main.resourceURL {
            let bundled = resourceURL.appendingPathComponent("local-asr")
            if fm.fileExists(atPath: bundled.appendingPathComponent("server.py").path) {
                return bundled
            }
        }

        var cursor = URL(fileURLWithPath: fm.currentDirectoryPath)
        for _ in 0..<5 {
            let candidate = cursor.appendingPathComponent("runtime/local-asr")
            if fm.fileExists(atPath: candidate.appendingPathComponent("server.py").path) {
                return candidate
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        return nil
    }
}
