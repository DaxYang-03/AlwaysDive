import Foundation

/// Shared HTTP, multipart, and secret-resolution helpers for ASR providers.
enum ASRHTTPHelpers {
    /// Dedicated URLSession with system proxies explicitly disabled for loopback traffic (`127.0.0.1`, `localhost`, `::1`).
    static let directLoopbackSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config)
    }()

    static func isLoopbackHost(_ host: String?) -> Bool {
        guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty
        else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    /// Returns a proxy-bypass session for loopback URLs unless the caller injected a custom session (e.g. MockHTTPProtocol).
    static func effectiveSession(for url: URL?, preferred: URLSession) -> URLSession {
        if preferred === URLSession.shared, isLoopbackHost(url?.host) {
            return directLoopbackSession
        }
        return preferred
    }

    static func buildURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme, !scheme.isEmpty else {
            throw ASRProviderError.invalidEndpoint(raw)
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
            throw ASRProviderError.missingAPIKey(account)
        }
        return value
    }

    static func optionalSecret(
        account: String?,
        fallbackAccount: String? = nil,
        secrets: any SecretStoreProtocol
    ) -> String? {
        if let account, !account.isEmpty,
           let value = secrets.secret(for: account)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty
        {
            return value
        }
        if let fallbackAccount, !fallbackAccount.isEmpty,
           let value = secrets.secret(for: fallbackAccount)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty
        {
            return value
        }
        return nil
    }

    static func perform(
        _ request: URLRequest,
        session: URLSession
    ) async throws -> (Data, HTTPURLResponse) {
        let resolvedSession = effectiveSession(for: request.url, preferred: session)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await resolvedSession.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw ASRProviderError.timeout
        } catch {
            throw ASRProviderError.httpError(statusCode: -1, message: error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw ASRProviderError.decodingFailed("Non-HTTP response received")
        }

        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            let preview = String(body.prefix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ASRProviderError.httpError(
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

    /// Streams a segmented utterance through any `StreamingASRSession` in 200 ms PCM chunks and returns the final transcript.
    static func transcribeSegmentOverStream(
        _ segment: SpeechSegment,
        session: any StreamingASRSession,
        targetSampleRate: Int,
        providerName: String,
        accumulateDeltas: Bool
    ) async throws -> ASRResult {
        let start = DispatchTime.now()
        let pcmData = segment.sampleRate == targetSampleRate
            ? segment.pcm16Data
            : segment.resampledPCM16Data(to: targetSampleRate)

        let chunkBytes = max(1, (targetSampleRate * 2) / 5) // 200 ms mono 16-bit PCM
        var textBuffer = ""
        do {
            var offset = 0
            while offset < pcmData.count {
                try Task.checkCancellation()
                let end = min(pcmData.count, offset + chunkBytes)
                try await session.sendAudio(pcmData.subdata(in: offset..<end), sampleRate: targetSampleRate)
                offset = end
            }
            try await session.commit()

            for try await event in session.events {
                if event.isFinal {
                    let finalText = event.text.isEmpty ? textBuffer : event.text
                    await session.close()
                    return ASRResult(
                        text: finalText.trimmingCharacters(in: .whitespacesAndNewlines),
                        language: event.language,
                        latencyMs: elapsedMilliseconds(since: start),
                        providerName: providerName,
                        isFinal: true
                    )
                } else if !event.text.isEmpty {
                    if accumulateDeltas {
                        textBuffer += event.text
                    } else {
                        textBuffer = event.text
                    }
                }
            }
        } catch {
            await session.close()
            throw error
        }

        await session.close()
        return ASRResult(
            text: textBuffer.trimmingCharacters(in: .whitespacesAndNewlines),
            latencyMs: elapsedMilliseconds(since: start),
            providerName: providerName,
            isFinal: true
        )
    }
}

/// Lightweight RFC 7578 multipart/form-data request body builder.
struct MultipartFormDataBuilder {
    let boundary: String
    private var body = Data()

    init(boundary: String = "AlwaysDiveBoundary-\(UUID().uuidString)") {
        self.boundary = boundary
    }

    var contentTypeHeader: String {
        "multipart/form-data; boundary=\(boundary)"
    }

    mutating func addField(name: String, value: String) {
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        appendString("\(value)\r\n")
    }

    mutating func addFile(name: String, filename: String, mimeType: String, data: Data) {
        appendString("--\(boundary)\r\n")
        appendString("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n")
        appendString("Content-Type: \(mimeType)\r\n\r\n")
        body.append(data)
        appendString("\r\n")
    }

    mutating func finalize() -> Data {
        var final = body
        if let closing = "--\(boundary)--\r\n".data(using: .utf8) {
            final.append(closing)
        }
        return final
    }

    private mutating func appendString(_ string: String) {
        if let encoded = string.data(using: .utf8) {
            body.append(encoded)
        }
    }
}
