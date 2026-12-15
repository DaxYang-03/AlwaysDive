import Foundation

/// Lightweight local chat-based decision gate for Ollama `/api/chat` and OpenAI-compatible `/v1/chat/completions`.
/// Designed for compact models (`qwen3.5:0.8b`, `qwen3.5:2b`, `functiongemma:270m`, `gemma4:4b`) on 8 GiB+ machines.
public struct LocalChatDecisionProvider: DecisionProvider, Sendable {
    public let config: DecisionConfig
    public let protocolKind: DecisionProtocolKind = .localChatGate
    private let secrets: any SecretStoreProtocol
    private let session: URLSession

    public var providerName: String {
        "Local Decision (\(config.modelID))"
    }

    public init(
        config: DecisionConfig,
        secrets: any SecretStoreProtocol,
        session: URLSession = .shared
    ) {
        self.config = config
        self.secrets = secrets
        self.session = session
    }

    public func healthCheck() async -> Bool {
        guard let url = URL(string: config.endpoint.isEmpty ? "http://127.0.0.1:11434/api/chat" : config.endpoint),
              let scheme = url.scheme,
              let host = url.host
        else {
            return false
        }
        let portSegment = url.port.map { ":\($0)" } ?? ""
        let path = isOllamaChatEndpoint(url) ? "/api/version" : "/v1/models"
        guard let healthURL = URL(string: "\(scheme)://\(host)\(portSegment)\(path)") else {
            return false
        }
        var request = URLRequest(url: healthURL)
        request.timeoutInterval = 2.0
        do {
            _ = try await DecisionHTTPHelpers.perform(request, session: session)
            return true
        } catch {
            return false
        }
    }

    public func decide(_ context: DecisionContext) async throws -> DecisionResult {
        let rawEndpoint = config.endpoint.isEmpty ? "http://127.0.0.1:11434/api/chat" : config.endpoint
        let url = try DecisionHTTPHelpers.buildURL(rawEndpoint)
        let ollamaMode = isOllamaChatEndpoint(url)
        let start = DispatchTime.now()

        let requestBody = try Self.encodeRequestBody(
            config: config,
            context: context,
            useOllamaChatFormat: ollamaMode
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = DecisionHTTPHelpers.optionalSecret(account: config.keychainAccount, secrets: secrets) {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        DecisionHTTPHelpers.applyCustomHeaders(config.customHeaders, to: &request)
        request.httpBody = requestBody

        let (data, _) = try await DecisionHTTPHelpers.perform(request, session: session)
        let latencyMs = DecisionHTTPHelpers.elapsedMilliseconds(since: start)
        let rawContent = try Self.extractContentText(from: data, ollamaFormat: ollamaMode)

        return try Self.parseDecisionText(
            rawContent,
            context: context,
            config: config,
            latencyMs: latencyMs,
            providerName: providerName
        )
    }

    private func isOllamaChatEndpoint(_ url: URL) -> Bool {
        url.path.lowercased().contains("/api/chat")
    }

    static func encodeRequestBody(
        config: DecisionConfig,
        context: DecisionContext,
        useOllamaChatFormat: Bool
    ) throws -> Data {
        let instruction = DecisionPromptBuilder.resolvedInstruction(customPrompt: config.customSystemPrompt)
        let systemPrompt = """
        \(instruction)
        仅输出一个紧凑 JSON 对象，包含 0.00 到 1.00 之间的置信度概率，不要输出 markdown 代码块或任何多余文字：
        {"probability":0.95} 或 {"probability":0.03}
        """

        let stateText = DecisionPromptBuilder.buildStateText(context: context)
        let modelID = config.modelID.isEmpty ? "qwen3.5:0.8b" : config.modelID
        let messages: [[String: String]] = [
            ["role": "system", "content": systemPrompt],
            ["role": "user", "content": "Skydive session state: closed\nLatest utterance: Hey Skydive, open Terminal and check git status."],
            ["role": "assistant", "content": "{\"probability\":0.98}"],
            ["role": "user", "content": "Skydive session state: closed\nLatest utterance: 这个 Skydive 怎么老是触发啊，识别不太准"],
            ["role": "assistant", "content": "{\"probability\":0.02}"],
            ["role": "user", "content": "Skydive session state: closed\nLatest utterance: 帮我把桌面上这个表格发给王经理"],
            ["role": "assistant", "content": "{\"probability\":0.96}"],
            ["role": "user", "content": "Skydive session state: closed\nLatest utterance: 你等下帮我把桌上的水杯递一下，待会一起吃饭"],
            ["role": "assistant", "content": "{\"probability\":0.03}"],
            ["role": "user", "content": "Skydive session state: closed\nLatest utterance: Summarize the error in my terminal and fix the typo."],
            ["role": "assistant", "content": "{\"probability\":0.95}"],
            ["role": "user", "content": "Skydive session state: closed\nLatest utterance: When I tested Skydive voice mode earlier, it did not inject the text."],
            ["role": "assistant", "content": "{\"probability\":0.02}"],
            ["role": "user", "content": stateText],
        ]

        let payload: [String: Any]
        if useOllamaChatFormat {
            // Avoid combining `think: false` with a JSON Schema `format` constraint (known Ollama Qwen3/3.5 grammar bug).
            payload = [
                "model": modelID,
                "messages": messages,
                "stream": false,
                "think": false,
                "options": [
                    "temperature": 0.0,
                    "num_predict": 48,
                ],
            ]
        } else {
            payload = [
                "model": modelID,
                "messages": messages,
                "temperature": 0.0,
                "max_tokens": 48,
            ]
        }

        return try JSONSerialization.data(withJSONObject: payload)
    }

    static func extractContentText(from data: Data, ollamaFormat: Bool) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecisionProviderError.decodingFailed("Local chat response is not a JSON object")
        }

        if ollamaFormat,
           let message = root["message"] as? [String: Any],
           let content = message["content"] as? String
        {
            return content
        }

        if let choices = root["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = message["content"] as? String
        {
            return content
        }

        if let responseText = root["response"] as? String {
            return responseText
        }

        throw DecisionProviderError.decodingFailed("Missing assistant message content in local chat response")
    }

    /// Strips `<think>...</think>` blocks and markdown code fences before extracting structured decision fields.
    public static func sanitizeModelOutput(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Remove closed `<think>...</think>` blocks (case-insensitive, multiline).
        if let closedRegex = try? NSRegularExpression(
            pattern: #"(?is)<think\b[^>]*>.*?</think>"#
        ) {
            let fullRange = NSRange(text.startIndex..., in: text)
            text = closedRegex.stringByReplacingMatches(in: text, range: fullRange, withTemplate: "")
        }

        // 2. Remove unclosed leading `<think>...` up to first `{` if model truncated thinking.
        if let thinkStart = text.range(of: "<think", options: .caseInsensitive) {
            if let jsonBrace = text.range(of: "{", range: thinkStart.lowerBound..<text.endIndex) {
                text.removeSubrange(thinkStart.lowerBound..<jsonBrace.lowerBound)
            } else {
                text.removeSubrange(thinkStart.lowerBound..<text.endIndex)
            }
        }

        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // 3. Strip markdown fenced code blocks (```json ... ``` or ``` ... ```).
        if let fenceRegex = try? NSRegularExpression(
            pattern: #"(?s)```[a-zA-Z0-9_-]*\s*\n?(.*?)\n?\s*```"#
        ),
           let match = fenceRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let innerRange = Range(match.range(at: 1), in: text)
        {
            text = String(text[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseDecisionText(
        _ rawText: String,
        context: DecisionContext,
        config: DecisionConfig,
        latencyMs: Double,
        providerName: String
    ) throws -> DecisionResult {
        let sanitized = sanitizeModelOutput(rawText)
        let cleanedCommand = DecisionPromptBuilder.cleanCommand(context.transcript)

        if let jsonSlice = extractJSONObjectSlice(from: sanitized),
           let jsonData = jsonSlice.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        {
            return try buildResultFromJSON(
                obj,
                sanitized: sanitized,
                cleanedCommand: cleanedCommand,
                config: config,
                latencyMs: latencyMs,
                providerName: providerName
            )
        }

        // Plain numeric probability fallback (e.g. "0.92").
        if let bareProb = Double(sanitized), bareProb >= 0.0, bareProb <= 1.0 {
            let finalRoute = DecisionPromptBuilder.route(for: bareProb, threshold: config.triggerThreshold)
            return DecisionResult(
                route: finalRoute,
                triggerProbability: bareProb,
                confidence: max(bareProb, 1.0 - bareProb),
                cleanedCommand: cleanedCommand,
                latencyMs: latencyMs,
                rawSummary: String(format: "prob=%.2f thr=%.2f route=%@", bareProb, config.triggerThreshold, finalRoute.rawValue),
                providerName: providerName
            )
        }

        // Token fallback for ultra-small models (e.g. 270M) that reply with plain label words.
        let upper = sanitized.uppercased()
        if upper.contains("TRIGGER_SKYDIVE") || upper == "TRIGGER" || upper == "YES" || upper == "TRUE" {
            let prob = 0.85
            let finalRoute = DecisionPromptBuilder.route(for: prob, threshold: config.triggerThreshold)
            return DecisionResult(
                route: finalRoute,
                triggerProbability: prob,
                confidence: prob,
                cleanedCommand: cleanedCommand,
                latencyMs: latencyMs,
                rawSummary: "fallback_token=\(sanitized.prefix(40))",
                providerName: providerName
            )
        }
        if upper.contains("IGNORE") || upper == "NO" || upper == "FALSE" {
            return DecisionResult(
                route: .ignore,
                triggerProbability: 0.10,
                confidence: 0.90,
                cleanedCommand: cleanedCommand,
                latencyMs: latencyMs,
                rawSummary: "fallback_token=\(sanitized.prefix(40))",
                providerName: providerName
            )
        }

        throw DecisionProviderError.decodingFailed("Unparseable local decision output: \(sanitized.prefix(120))")
    }

    private static func buildResultFromJSON(
        _ obj: [String: Any],
        sanitized: String,
        cleanedCommand: String,
        config: DecisionConfig,
        latencyMs: Double,
        providerName: String
    ) throws -> DecisionResult {
        var legacyTrigger: Bool?
        if let routeRaw = (obj["route"] as? String)?.lowercased() {
            switch routeRaw {
            case "trigger_skydive", "trigger", "yes", "command", "direct_command":
                legacyTrigger = true
            case "ignore", "no", "ambient", "ambient_speech":
                legacyTrigger = false
            default:
                legacyTrigger = nil
            }
        } else if let triggerBool = obj["trigger"] as? Bool {
            legacyTrigger = triggerBool
        } else if let isCommandBool = obj["is_computer_command"] as? Bool {
            legacyTrigger = isCommandBool
        } else if let isCommandBool = obj["is_skydive_command"] as? Bool {
            legacyTrigger = isCommandBool
        }

        let explicitProb = numericDouble(obj["probability"])
            ?? numericDouble(obj["trigger_probability"])
            ?? numericDouble(obj["score"])
        let explicitConf = numericDouble(obj["confidence"])

        let resolvedProb: Double
        if let explicitProb {
            resolvedProb = max(0.0, min(1.0, explicitProb))
        } else if let legacyTrigger {
            if legacyTrigger {
                resolvedProb = max(0.0, min(1.0, explicitConf ?? 0.90))
            } else {
                resolvedProb = explicitConf.map { max(0.0, min(1.0, 1.0 - $0)) } ?? 0.10
            }
        } else if let explicitConf {
            resolvedProb = max(0.0, min(1.0, explicitConf))
        } else {
            throw DecisionProviderError.decodingFailed("JSON object missing probability/route/trigger: \(sanitized.prefix(120))")
        }

        let finalRoute = DecisionPromptBuilder.route(for: resolvedProb, threshold: config.triggerThreshold)
        let finalConfidence = explicitConf.map { max(0.0, min(1.0, $0)) } ?? max(resolvedProb, 1.0 - resolvedProb)

        return DecisionResult(
            route: finalRoute,
            triggerProbability: resolvedProb,
            confidence: finalConfidence,
            cleanedCommand: cleanedCommand,
            latencyMs: latencyMs,
            rawSummary: String(sanitized.prefix(140)),
            providerName: providerName
        )
    }

    private static func extractJSONObjectSlice(from text: String) -> String? {
        guard let start = text.firstIndex(of: "{"),
              let end = text.lastIndex(of: "}"),
              start <= end
        else {
            return nil
        }
        return String(text[start...end])
    }

    private static func numericDouble(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }
}
