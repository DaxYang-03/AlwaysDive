import Foundation

/// Live 16 kHz WebSocket session implementing `StreamingASRSession` for DashScope `qwen3-asr-flash-realtime`.
final class DashScopeRealtimeSession: StreamingASRSession, @unchecked Sendable {
    let events: AsyncThrowingStream<ASRResult, Error>
    private let continuation: AsyncThrowingStream<ASRResult, Error>.Continuation
    private let url: URL
    private let apiKey: String
    private let workspaceID: String?
    private let modelID: String
    private let sampleRate: Int
    private let customHeaders: [String: String]
    private let providerName: String
    private let session: URLSession

    private let lock = NSLock()
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var closed = false

    init(
        url: URL,
        apiKey: String,
        workspaceID: String?,
        modelID: String,
        sampleRate: Int,
        customHeaders: [String: String],
        providerName: String,
        session: URLSession
    ) {
        self.url = url
        self.apiKey = apiKey
        self.workspaceID = workspaceID
        self.modelID = modelID
        self.sampleRate = sampleRate
        self.customHeaders = customHeaders
        self.providerName = providerName
        self.session = session

        let pair = AsyncThrowingStream<ASRResult, Error>.makeStream()
        self.events = pair.stream
        self.continuation = pair.continuation
    }

    func connect() async throws {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        if let workspaceID, !workspaceID.isEmpty {
            request.setValue(workspaceID, forHTTPHeaderField: "X-DashScope-WorkSpace")
        }
        ASRHTTPHelpers.applyCustomHeaders(customHeaders, to: &request)

        let task = session.webSocketTask(with: request)
        lock.withLock { self.webSocketTask = task }
        task.resume()

        do {
            let sessionUpdate: [String: Any] = [
                "event_id": "evt_\(UUID().uuidString.prefix(12))",
                "type": "session.update",
                "session": [
                    "modalities": ["text"],
                    "input_audio_transcription": [
                        "model": modelID,
                    ],
                    "audio": [
                        "input": [
                            "format": [
                                "type": "pcm",
                                "sample_rate": sampleRate,
                            ],
                        ],
                    ],
                ],
            ]
            let payloadData = try JSONSerialization.data(withJSONObject: sessionUpdate)
            guard let payloadString = String(data: payloadData, encoding: .utf8) else {
                throw ASRProviderError.decodingFailed("Unable to encode DashScope session.update")
            }
            try await task.send(.string(payloadString))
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
            throw ASRProviderError.webSocketError("DashScope WebSocket is not connected")
        }
        let wirePCM: Data
        if sampleRate != self.sampleRate && sampleRate > 0 {
            let floats = AudioPCMUtilities.decodePCM16LittleEndian(pcm16Data)
            let resampled = AudioPCMUtilities.resampleLinear(floats, from: sampleRate, to: self.sampleRate)
            wirePCM = AudioPCMUtilities.encodePCM16LittleEndian(resampled)
        } else {
            wirePCM = pcm16Data
        }
        let payload: [String: Any] = [
            "event_id": "evt_\(UUID().uuidString.prefix(12))",
            "type": "input_audio_buffer.append",
            "audio": wirePCM.base64EncodedString(),
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ASRProviderError.decodingFailed("Unable to encode DashScope audio append")
        }
        try await task.send(.string(text))
    }

    func commit() async throws {
        guard let task = lock.withLock({ webSocketTask }) else {
            throw ASRProviderError.webSocketError("DashScope WebSocket is not connected")
        }
        try await task.send(.string("{\"type\":\"input_audio_buffer.commit\"}"))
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
                let text: String?
                switch message {
                case .string(let str):
                    text = str
                case .data(let data):
                    text = String(data: data, encoding: .utf8)
                @unknown default:
                    text = nil
                }

                if let text,
                   let parsed = try DashScopeASRProvider.parseRealtimeEvent(text, providerName: providerName)
                {
                    continuation.yield(parsed)
                    if parsed.isFinal {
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
