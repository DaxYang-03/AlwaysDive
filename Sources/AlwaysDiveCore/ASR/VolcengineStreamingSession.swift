import Foundation

/// Bidirectional binary-framed streaming session for Volcengine SAUC BigModel / Seed-ASR v3.
final class VolcengineStreamingASRSession: StreamingASRSession, @unchecked Sendable {
    let events: AsyncThrowingStream<ASRResult, Error>
    private let continuation: AsyncThrowingStream<ASRResult, Error>.Continuation
    private let url: URL
    private let headers: [String: String]
    private let customHeaders: [String: String]
    private let modelName: String
    private let sampleRate: Int
    private let providerName: String
    private let session: URLSession

    private let lock = NSLock()
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var closed = false

    init(
        url: URL,
        headers: [String: String],
        customHeaders: [String: String],
        modelName: String,
        sampleRate: Int,
        providerName: String,
        session: URLSession
    ) {
        self.url = url
        self.headers = headers
        self.customHeaders = customHeaders
        self.modelName = modelName
        self.sampleRate = sampleRate
        self.providerName = providerName
        self.session = session

        let pair = AsyncThrowingStream<ASRResult, Error>.makeStream()
        self.events = pair.stream
        self.continuation = pair.continuation
    }

    func connect() async throws {
        var request = URLRequest(url: url)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        ASRHTTPHelpers.applyCustomHeaders(customHeaders, to: &request)

        let task = session.webSocketTask(with: request)
        lock.withLock { self.webSocketTask = task }
        task.resume()

        do {
            let initObject: [String: Any] = [
                "user": ["uid": "alwaysdive-desktop"],
                "audio": [
                    "format": "pcm",
                    "rate": sampleRate,
                    "bits": 16,
                    "channel": 1,
                    "codec": "raw",
                ],
                "request": [
                    "model_name": modelName,
                    "enable_itn": true,
                    "enable_punc": true,
                    "show_utterances": true,
                ],
            ]
            let jsonData = try JSONSerialization.data(withJSONObject: initObject)
            let fullFrame = try VolcengineBinaryFrame.fullClientRequest(jsonPayload: jsonData).encode()
            try await task.send(.data(fullFrame))
        } catch {
            task.cancel(with: .abnormalClosure, reason: nil)
            lock.withLock { self.webSocketTask = nil }
            throw error
        }

        let reader = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.receiveLoop(task: task)
        }
        lock.withLock { self.receiveTask = reader }
    }

    func sendAudio(_ pcm16Data: Data, sampleRate: Int) async throws {
        guard let task = lock.withLock({ webSocketTask }) else {
            throw ASRProviderError.webSocketError("Volcengine WebSocket is not connected")
        }
        let wirePCM: Data
        if sampleRate != self.sampleRate && sampleRate > 0 {
            let floats = AudioPCMUtilities.decodePCM16LittleEndian(pcm16Data)
            let resampled = AudioPCMUtilities.resampleLinear(floats, from: sampleRate, to: self.sampleRate)
            wirePCM = AudioPCMUtilities.encodePCM16LittleEndian(resampled)
        } else {
            wirePCM = pcm16Data
        }
        let frame = try VolcengineBinaryFrame.audioOnlyRequest(pcmData: wirePCM, isLast: false).encode()
        try await task.send(.data(frame))
    }

    func commit() async throws {
        guard let task = lock.withLock({ webSocketTask }) else {
            throw ASRProviderError.webSocketError("Volcengine WebSocket is not connected")
        }
        let finalFrame = try VolcengineBinaryFrame.audioOnlyRequest(pcmData: Data(), isLast: true).encode()
        try await task.send(.data(finalFrame))
    }

    func close() async {
        let (task, reader) = lock.withLock { () -> (URLSessionWebSocketTask?, Task<Void, Never>?) in
            guard !closed else { return (nil, nil) }
            closed = true
            let t = webSocketTask
            let r = receiveTask
            webSocketTask = nil
            receiveTask = nil
            return (t, r)
        }
        reader?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
        continuation.finish()
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                guard case .data(let rawData) = message else { continue }
                let frame = try VolcengineBinaryFrame.decode(rawData)

                if frame.messageType == .serverError {
                    let detail = String(data: frame.payload, encoding: .utf8) ?? "Server error"
                    continuation.finish(
                        throwing: ASRProviderError.webSocketError(
                            "Volcengine error \(frame.errorCode ?? 0): \(detail)"
                        )
                    )
                    return
                }

                if frame.messageType == .fullServerResponse, !frame.payload.isEmpty {
                    let parsed = try VolcengineASRProvider.parseRecognitionPayload(frame.payload)
                    let isLastPacket = (frame.flags & 0x02) != 0 || (frame.sequence ?? 1) < 0
                    let isFinal = isLastPacket || parsed.hasDefiniteUtterance
                    continuation.yield(
                        ASRResult(
                            text: parsed.text,
                            latencyMs: 0,
                            providerName: providerName,
                            isFinal: isFinal
                        )
                    )
                    if isLastPacket {
                        continuation.finish()
                        return
                    }
                }
            } catch {
                let isClosed = lock.withLock { closed }
                if !isClosed {
                    continuation.finish(throwing: error)
                }
                return
            }
        }
    }
}
