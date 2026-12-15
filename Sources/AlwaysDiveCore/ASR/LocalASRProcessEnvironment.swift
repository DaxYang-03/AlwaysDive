import Darwin
import Foundation

/// Environment sanitization, executable discovery, and failure diagnostics for `LocalASRSupervisor`.
enum LocalASRProcessEnvironment {
    static let proxyEnvKeys: [String] = [
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "ALL_PROXY",
        "http_proxy",
        "https_proxy",
        "all_proxy",
    ]

    static let caBundleEnvKeys: [String] = [
        "SSL_CERT_FILE",
        "REQUESTS_CA_BUNDLE",
        "CURL_CA_BUNDLE",
        "PIP_CERT",
        "GIT_SSL_CAINFO",
        "AWS_CA_BUNDLE",
        "GRPC_DEFAULT_SSL_ROOTS_FILE_PATH",
    ]

    /// Maps a local model ID to the `pyproject.toml` extras required to download and run it.
    static func requiredExtras(for modelID: String?) -> [String] {
        var extras: [String] = ["sherpa"]
        guard let modelID else { return extras }
        switch modelID {
        case "qwen3-asr-0.6b", "fun-asr-nano":
            extras.append("mlx")
        case "whisper-large-v3-turbo":
            #if arch(arm64)
            extras.append("mlx")
            #else
            extras.append("whisper")
            #endif
        default:
            break
        }
        return extras
    }

    /// Maps a local model ID to the Python backend key reported by `GET /health`.
    static func requiredBackendKey(for modelID: String?) -> String? {
        guard let modelID else { return "sherpa_onnx" }
        switch modelID {
        case "sensevoice-small", "silero-vad":
            return "sherpa_onnx"
        case "qwen3-asr-0.6b", "fun-asr-nano":
            return "mlx_audio"
        case "whisper-large-v3-turbo":
            #if arch(arm64)
            return "mlx_audio"
            #else
            return "faster_whisper"
            #endif
        default:
            return nil
        }
    }

    /// Builds a clean child-process environment safe for signed macOS GUI `.app` launches.
    /// Strips unreachable localhost proxies and vanished CA cert files, preserves live proxies, and prevents `.app` mutation.
    static func sanitizedEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment,
        venvPath: String,
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.path,
        proxyReachabilityCheck: (String, Int) -> Bool = isTCPPortReachable
    ) -> [String: String] {
        var env = base
        let fm = FileManager.default

        for key in proxyEnvKeys {
            guard let raw = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                continue
            }
            if let (host, port) = localProxyHostAndPort(from: raw),
               !proxyReachabilityCheck(host, port)
            {
                env.removeValue(forKey: key)
            }
        }

        for key in caBundleEnvKeys {
            guard let path = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
                continue
            }
            if !fm.fileExists(atPath: path) {
                env.removeValue(forKey: key)
            }
        }

        let requiredNoProxy = ["127.0.0.1", "localhost", "::1"]
        let mergedNoProxy = mergeCSV(existing: env["NO_PROXY"] ?? env["no_proxy"], additions: requiredNoProxy)
        env["NO_PROXY"] = mergedNoProxy
        env["no_proxy"] = mergedNoProxy

        let extraPaths = [
            "\(homePath)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(homePath)/.cargo/bin",
        ]
        let existingPath = env["PATH"] ?? "/usr/bin:/bin"
        let existingComponents = existingPath.split(separator: ":").map(String.init)
        let combinedPaths = extraPaths.filter { !existingComponents.contains($0) } + existingComponents
        env["PATH"] = combinedPaths.joined(separator: ":")

        env["UV_PROJECT_ENVIRONMENT"] = venvPath
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PYTHONUNBUFFERED"] = "1"
        return env
    }

    /// Locates the `uv` executable across common macOS install paths, `PATH`, and login shell fallback.
    static func locateUVExecutable(
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.path,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        let fm = FileManager.default
        let fixedCandidates = [
            "\(homePath)/.local/bin/uv",
            "/opt/homebrew/bin/uv",
            "/usr/local/bin/uv",
            "\(homePath)/.cargo/bin/uv",
            "/usr/bin/uv",
        ]
        for path in fixedCandidates where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }

        if let pathEnv = environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/uv"
                if fm.isExecutableFile(atPath: candidate) {
                    return URL(fileURLWithPath: candidate)
                }
            }
        }

        if let loginResolved = resolveViaLoginShell("uv"), fm.isExecutableFile(atPath: loginResolved) {
            return URL(fileURLWithPath: loginResolved)
        }
        return nil
    }

    static func defaultVenvPath(homePath: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        "\(homePath)/Library/Caches/AlwaysDive/local-asr-venv"
    }

    static func defaultLogFileURL(homePath: String = FileManager.default.homeDirectoryForCurrentUser.path) -> URL {
        let dir = URL(fileURLWithPath: "\(homePath)/Library/Logs/AlwaysDive", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("local-asr.log")
    }

    static func tailLogFile(_ url: URL, maxLines: Int = 20) -> String {
        guard let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .utf8)
        else {
            return ""
        }
        let lines = content
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.suffix(maxLines).joined(separator: "\n")
    }

    /// Converts captured stderr output into a concise, actionable failure summary.
    static func summarizeFailure(stage: String, exitCode: Int32, logTail: String) -> String {
        let lower = logTail.lowercased()
        if lower.contains("connection refused") || lower.contains("tunnel error") || lower.contains("proxy") {
            return "\(stage) failed (exit \(exitCode)): network or proxy connection refused while preparing Python packages. Check proxy settings and retry."
        }
        if lower.contains("address already in use") || lower.contains("errno 48") {
            return "\(stage) failed (exit \(exitCode)): local ASR port is already in use by another process."
        }
        if lower.contains("no space left on device") {
            return "\(stage) failed (exit \(exitCode)): insufficient disk space to install local ASR dependencies."
        }
        if let meaningfulLine = firstMeaningfulErrorLine(in: logTail) {
            return "\(stage) failed (exit \(exitCode)): \(meaningfulLine)"
        }
        return "\(stage) exited early with code \(exitCode)."
    }

    // MARK: - Private Helpers

    static func localProxyHostAndPort(from raw: String) -> (String, Int)? {
        let normalized = raw.contains("://") ? raw : "http://\(raw)"
        guard let components = URLComponents(string: normalized),
              let host = components.host?.lowercased(),
              let port = components.port,
              host == "127.0.0.1" || host == "localhost" || host == "::1"
        else {
            return nil
        }
        return (host == "localhost" ? "127.0.0.1" : host, port)
    }

    static func isTCPPortReachable(host: String, port: Int) -> Bool {
        guard port > 0 && port <= 65535 else { return false }
        let family = host.contains(":") ? AF_INET6 : AF_INET
        let sock = Darwin.socket(family, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { Darwin.close(sock) }

        let flags = Darwin.fcntl(sock, F_GETFL, 0)
        _ = Darwin.fcntl(sock, F_SETFL, flags | O_NONBLOCK)

        let connectResult: Int32
        if family == AF_INET {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(port).bigEndian
            guard Darwin.inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return false }
            connectResult = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.connect(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        } else {
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = UInt16(port).bigEndian
            guard Darwin.inet_pton(AF_INET6, host, &addr.sin6_addr) == 1 else { return false }
            connectResult = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.connect(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        }

        if connectResult == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var pfd = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
        let pollResult = Darwin.poll(&pfd, 1, 150)
        guard pollResult > 0 else { return false }

        var sockErr: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        guard Darwin.getsockopt(sock, SOL_SOCKET, SO_ERROR, &sockErr, &errLen) == 0 else { return false }
        return sockErr == 0
    }

    /// Probes whether `host:port` can be bound exclusively on loopback without disturbing any existing process.
    static func canBindLoopbackPort(_ port: Int, host: String = "127.0.0.1") -> Bool {
        guard port > 0 && port <= 65535 else { return false }
        let normalizedHost = (host.lowercased() == "localhost") ? "127.0.0.1" : host
        if isTCPPortReachable(host: normalizedHost, port: port) {
            return false
        }
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { Darwin.close(sock) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        guard Darwin.inet_pton(AF_INET, normalizedHost, &addr.sin_addr) == 1 else { return false }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return bindResult == 0
    }

    /// Obtains an OS-assigned free ephemeral TCP port on loopback (`host:0`).
    static func bindEphemeralLoopbackPort(host: String = "127.0.0.1") -> Int? {
        let normalizedHost = (host.lowercased() == "localhost") ? "127.0.0.1" : host
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return nil }
        defer { Darwin.close(sock) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        guard Darwin.inet_pton(AF_INET, normalizedHost, &addr.sin_addr) == 1 else { return nil }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return nil }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(sock, sockPtr, &addrLen)
            }
        }
        guard nameResult == 0 else { return nil }
        return Int(UInt16(bigEndian: boundAddr.sin_port))
    }

    /// Selects `preferred` if free, otherwise probes `18765...18865`, falling back to an OS-assigned ephemeral port.
    static func selectAvailableLoopbackPort(
        preferred: Int,
        host: String = "127.0.0.1",
        fallbackRange: ClosedRange<Int> = 18_765...18_865
    ) -> Int? {
        if preferred > 0, canBindLoopbackPort(preferred, host: host) {
            return preferred
        }
        for candidate in fallbackRange where candidate != preferred {
            if canBindLoopbackPort(candidate, host: host) {
                return candidate
            }
        }
        return bindEphemeralLoopbackPort(host: host)
    }

    static func replacePort(in baseURL: String, with port: Int) -> String {
        guard var components = URLComponents(string: baseURL) else {
            return "http://127.0.0.1:\(port)"
        }
        components.port = port
        let resolved = components.string ?? "http://127.0.0.1:\(port)"
        return resolved.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func mergeCSV(existing: String?, additions: [String]) -> String {
        var items = (existing ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for item in additions where !items.contains(item) {
            items.append(item)
        }
        return items.joined(separator: ",")
    }

    private static func resolveViaLoginShell(_ command: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-lc", "command -v \(command)"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (output?.isEmpty == false) ? output : nil
        } catch {
            return nil
        }
    }

    private static func firstMeaningfulErrorLine(in logTail: String) -> String? {
        let lines = logTail.split(whereSeparator: \.isNewline).map(String.init)
        for line in lines.reversed() {
            let lower = line.lowercased()
            if lower.hasPrefix("error:") || lower.contains("cause:") || lower.contains("modulenotfounderror")
                || lower.contains("runtimeerror") || lower.contains("importerror") || lower.contains("failed")
            {
                return String(line.prefix(240))
            }
        }
        return lines.last.map { String($0.prefix(240)) }
    }
}
