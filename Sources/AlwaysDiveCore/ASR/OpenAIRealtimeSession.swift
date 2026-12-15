import Foundation

/// Live WebSocket session implementing `StreamingASRSession` for OpenAI Realtime transcription.
final class OpenAIRealtimeTranscriptionSession: StreamingASRSession, @unchecked Sendable {
    let events: AsyncThrowingStream<ASRResult, Error>
    private let continuation: AsyncThrowingStream<ASRResult, Error>.Continuation
    private let url: URL
    private let apiKey: String
    private let modelID: String
    private let sampleRate: Int
    private let languageHint: String?
    private let prompt: String?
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
        modelID: String,
        sampleRate: Int,
        languageHint: String?,
        prompt: String?,
        customHeaders: [String: String],
        providerName: String,
        session: URLSession
    ) {
        self.url = url
        self.apiKey = apiKey
        self.modelID = modelID
        self.sampleRate = sampleRate
        self.languageHint = languageHint
        self.prompt = prompt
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
        ASRHTTPHelpers.applyCustomHeaders(customHeaders, to: &request)

        let task = session.webSocketTask(with: request)
        lock.withLock { self.webSocketTask = task }
        task.resume()

        do {
            let initPayload = try OpenAIASRProvider.makeRealtimeSessionUpdateJSON(
                modelID: modelID,
                sampleRate: sampleRate,
                languageHint: languageHint,
                prompt: prompt
            )
            try await task.send(.string(initPayload))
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
            throw ASRProviderError.webSocketError("Realtime WebSocket is not connected")
        }
        let payloadData: Data
        if sampleRate != self.sampleRate && sampleRate > 0 {
            let floats = AudioPCMUtilities.decodePCM16LittleEndian(pcm16Data)
            let resampled = AudioPCMUtilities.resampleLinear(floats, from: sampleRate, to: self.sampleRate)
            payloadData = AudioPCMUtilities.encodePCM16LittleEndian(resampled)
        } else {
            payloadData = pcm16Data
        }
        let json = try OpenAIASRProvider.makeAudioAppendJSON(pcmData: payloadData)
        try await task.send(.string(json))
    }

    func commit() async throws {
        guard let task = lock.withLock({ webSocketTask }) else {
            throw ASRProviderError.webSocketError("Realtime WebSocket is not connected")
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
                   let parsed = try OpenAIASRProvider.parseRealtimeServerEvent(text, providerName: providerName)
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
