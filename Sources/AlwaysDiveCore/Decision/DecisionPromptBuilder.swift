import Foundation

/// Shared prompt resolution, state formatting, threshold gating, and HTTP helpers for Decision providers.
public enum DecisionPromptBuilder {
    /// Default single-confidence prompt sent to Decision models and exposed in Settings for inspection and tuning.
    public static let defaultDecisionPrompt =
        "判断用户最新这句话是不是一个需要让电脑语音助手（Skydive）操作电脑或回答问题的指令。"
        + "如果用户直接以 Skydive 作为唤醒词发号施令（例如“嘿 Skydive……”或“Skydive，帮我……”），直接判定为需要唤醒；"
        + "即使未说出 Skydive，只要是在直接向电脑发出明确操作或提问，也判定为需要唤醒。"
        + "如果只是谈论、测试或吐槽 Skydive 本身，或者是在跟身边人/同事说话、现实里让人帮忙做事、自言自语、朗读屏幕文本或代码、视频媒体背景声、无意义短语气词，则判定为忽略。"

    /// Returns the user's trimmed custom prompt verbatim when non-empty, otherwise `defaultDecisionPrompt`.
    public static func resolvedInstruction(customPrompt: String?) -> String {
        if let custom = customPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty
        {
            return custom
        }
        return defaultDecisionPrompt
    }

    /// Formats `DecisionContext` into a concise, structured state block shared across cloud and local decision models.
    public static func buildStateText(context: DecisionContext) -> String {
        var lines: [String] = []
        if let app = context.foregroundAppName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !app.isEmpty
        {
            lines.append("Active foreground app: \(app)")
        }
        if let elapsed = context.secondsSinceLastTrigger {
            lines.append(String(format: "Seconds since last Skydive trigger: %.1f", elapsed))
        }
        if !context.audioTags.isEmpty {
            lines.append("Audio event tags: \(context.audioTags.joined(separator: ", "))")
        }
        if !context.recentTranscripts.isEmpty {
            let joinedHistory = context.recentTranscripts
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " | ")
            if !joinedHistory.isEmpty {
                lines.append("Recent context transcripts: \(joinedHistory)")
            }
        }
        lines.append("Latest utterance: \(context.transcript.trimmingCharacters(in: .whitespacesAndNewlines))")
        return lines.joined(separator: "\n")
    }

    /// Returns the trimmed transcript verbatim without hardcoded wake-word regex stripping.
    public static func cleanCommand(_ transcript: String) -> String {
        transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Single-confidence threshold gate: triggers Skydive when `probability >= threshold`, otherwise ignores.
    public static func route(for probability: Double, threshold: Double) -> DecisionRoute {
        let clampedProb = max(0.0, min(1.0, probability))
        let clampedThreshold = max(0.0, min(1.0, threshold))
        return clampedProb >= clampedThreshold ? .triggerSkydive : .ignore
    }
}

/// Shared HTTP transport helpers for Decision providers.
enum DecisionHTTPHelpers {
    static func buildURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme, !scheme.isEmpty else {
            throw DecisionProviderError.invalidEndpoint(raw)
        }
        return url
    }

    static func resolveSecret(
        primaryAccount: String?,
        fallbackAccount: String,
        secrets: any SecretStoreProtocol
    ) throws -> String {
        let account = (primaryAccount?.isEmpty == false ? primaryAccount : nil) ?? fallbackAccount
        guard let value = secrets.secret(for: account)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty
        else {
            throw DecisionProviderError.missingAPIKey(account)
        }
        return value
    }

    static func optionalSecret(
        account: String?,
        secrets: any SecretStoreProtocol
    ) -> String? {
        guard let account, !account.isEmpty,
              let value = secrets.secret(for: account)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty
        else {
            return nil
        }
        return value
    }

    static func perform(
        _ request: URLRequest,
        session: URLSession
    ) async throws -> (Data, HTTPURLResponse) {
        let resolvedSession = ASRHTTPHelpers.effectiveSession(for: request.url, preferred: session)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await resolvedSession.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw DecisionProviderError.timeout
        } catch {
            throw DecisionProviderError.httpError(statusCode: -1, message: error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw DecisionProviderError.decodingFailed("Non-HTTP response received")
        }

        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            let preview = String(body.prefix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
            throw DecisionProviderError.httpError(
                statusCode: http.statusCode,
                message: preview.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: http.statusCode) : preview
            )
        }

        return (data, http)
    }

    static func applyCustomHeaders(_ headers: [String: String], to request: inout URLRequest) {
        for (key, value) in headers where !key.isEmpty {
            request.setValue(value, forHTTPHeaderField: key)
        }
    }

    static func elapsedMilliseconds(since start: DispatchTime) -> Double {
        let nanos = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
        return (Double(nanos) / 1_000_000.0 * 100.0).rounded() / 100.0
    }
}
